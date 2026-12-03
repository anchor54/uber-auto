package offers

// D4, a driver's time off (leave.preview, leave.add, leave.list,
// leave.change). Leave covers whole local dates. Taking it hands each of
// the driver's assigned rides on those dates (more than 15 minutes away) to
// a one-ride offer that excludes the driver; dates not generated yet are
// created needs_driver with an offer when generation reaches them.
// Cancelling or shortening returns rides still needs_driver to the driver
// when they fit; covered rides stay with their cover. Every write locks the
// driver row first, then each ride in id order.

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

// leaveRow is a driver_leave row.
type leaveRow struct {
	ID          uuid.UUID
	DriverID    uuid.UUID
	From, To    time.Time
	CreatedAt   time.Time
	ChangedAt   *time.Time
	CancelledAt *time.Time
}

const leaveCols = "id, driver_id, from_date, to_date, created_at, changed_at, cancelled_at"

func scanLeave(row pgx.Row) (leaveRow, error) {
	var l leaveRow
	err := row.Scan(&l.ID, &l.DriverID, &l.From, &l.To, &l.CreatedAt, &l.ChangedAt, &l.CancelledAt)
	return l, err
}

// onLeave tells whether the driver has active leave on [date].
func onLeave(ctx context.Context, q querier, driverID uuid.UUID, date time.Time) (bool, error) {
	var n int
	err := q.QueryRow(ctx, `select count(*) from driver_leave where driver_id = $1 and cancelled_at is null
		and from_date <= $2 and to_date >= $2`, driverID, date).Scan(&n)
	return n > 0, err
}

// leaveDays lists the driver's leave dates between [from] and [to].
func leaveDays(ctx context.Context, q querier, driverID uuid.UUID, from, to time.Time) ([]time.Time, error) {
	rows, err := q.Query(ctx, `select from_date, to_date from driver_leave where driver_id = $1 and cancelled_at is null
		and from_date <= $3 and to_date >= $2`, driverID, from, to)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []time.Time
	for rows.Next() {
		var a, b time.Time
		if err := rows.Scan(&a, &b); err != nil {
			return nil, err
		}
		for d := a; !d.After(b); d = scheduling.AddDays(d, 1) {
			if !d.Before(from) && !d.After(to) {
				out = append(out, d)
			}
		}
	}
	return out, rows.Err()
}

// ---------------------------------------------------------------- views

// LeaveCover is who drives one affected ride.
type LeaveCover struct {
	ID            uuid.UUID `json:"id"`
	Name          string    `json:"name"`
	FirstName     string    `json:"first_name"`
	VehicleType   string    `json:"vehicle_type"`
	VehicleNumber string    `json:"vehicle_number"`
}

// LeaveRide is one ride leave touches, with its cover status:
// finding_cover, covered, no_cover, skipped, or (preview) needs_cover.
type LeaveRide struct {
	RideID          uuid.UUID   `json:"ride_id"`
	ID              uuid.UUID   `json:"id"`
	SeriesID        *uuid.UUID  `json:"series_id"`
	LocalDate       string      `json:"local_date"`
	Day             string      `json:"day"`
	Direction       string      `json:"direction"`
	PickupAt        time.Time   `json:"pickup_at"`
	LocalPickupTime string      `json:"local_pickup_time"`
	RiderID         uuid.UUID   `json:"rider_id"`
	RiderName       string      `json:"rider_name"`
	RiderFirstName  string      `json:"rider_first_name"`
	Status          string      `json:"status"`
	CoverStatus     string      `json:"cover_status"`
	CoverLabel      string      `json:"cover_label"`
	Cover           *LeaveCover `json:"cover"`
	OfferID         *uuid.UUID  `json:"offer_id"`
}

// LeaveRider groups the affected rides by rider (D4.1's rows).
type LeaveRider struct {
	RiderID   uuid.UUID   `json:"rider_id"`
	Name      string      `json:"name"`
	FirstName string      `json:"first_name"`
	RideCount int         `json:"ride_count"`
	Times     []string    `json:"times"`
	Rides     []LeaveRide `json:"rides"`
}

// LeavePreview is leave.preview's answer.
type LeavePreview struct {
	FromDate  string       `json:"from_date"`
	ToDate    string       `json:"to_date"`
	From      string       `json:"from"`
	To        string       `json:"to"`
	Days      int          `json:"days"`
	RideCount int          `json:"ride_count"`
	Rides     []LeaveRide  `json:"rides"`
	Riders    []LeaveRider `json:"riders"`
	Message   string       `json:"message"`
}

// LeaveView is a leave with its rides' cover status.
type LeaveView struct {
	ID          uuid.UUID    `json:"id"`
	DriverID    uuid.UUID    `json:"driver_id"`
	FromDate    string       `json:"from_date"`
	ToDate      string       `json:"to_date"`
	From        string       `json:"from"`
	To          string       `json:"to"`
	Days        int          `json:"days"`
	BackOn      string       `json:"back_on"`
	Status      string       `json:"status"` // scheduled, running, ended, cancelled
	CreatedAt   time.Time    `json:"created_at"`
	ChangedAt   *time.Time   `json:"changed_at"`
	CancelledAt *time.Time   `json:"cancelled_at"`
	RideCount   int          `json:"ride_count"`
	Rides       []LeaveRide  `json:"rides"`
	Riders      []LeaveRider `json:"riders"`
}

// LeaveResult is leave.add's and leave.change's answer: the leave, the
// rides handed to covers (leave.add) with their offers, and (leave.change)
// rides given back to the driver, left with covers, or still offered.
type LeaveResult struct {
	Leave          LeaveView        `json:"leave"`
	Rides          []RideView       `json:"rides"`
	Offers         []RideOfferBrief `json:"offers"`
	RidesReturned  []uuid.UUID      `json:"rides_returned"`
	RidesCovered   []uuid.UUID      `json:"rides_covered"`
	RidesStillOpen []uuid.UUID      `json:"rides_still_open"`
}

// RideOfferBrief is an offer as listed in a driver's change result.
type RideOfferBrief struct {
	ID        uuid.UUID  `json:"id"`
	Kind      string     `json:"kind"`
	RideID    *uuid.UUID `json:"ride_id,omitempty"`
	SlotID    *uuid.UUID `json:"slot_id,omitempty"`
	SeriesID  *uuid.UUID `json:"series_id,omitempty"`
	Round     int        `json:"round"`
	Status    string     `json:"status"`
	Reason    *string    `json:"reason"`
	OpenedAt  time.Time  `json:"opened_at"`
	ExpiresAt time.Time  `json:"expires_at"`
}

// liveOffersFor lists the live offers of some rides or slots.
func liveOffersFor(ctx context.Context, q querier, rideIDs, slotIDs []uuid.UUID) ([]RideOfferBrief, error) {
	out := []RideOfferBrief{}
	rows, err := q.Query(ctx, `select id, kind, ride_id, slot_id, series_id, round, status, reason, opened_at, expires_at from offers
		where status in ('open', 'closing') and ((kind = 'ride' and ride_id = any($1)) or (kind = 'slot' and slot_id = any($2)))
		order by opened_at, id`, rideIDs, slotIDs)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	for rows.Next() {
		var o RideOfferBrief
		if err := rows.Scan(&o.ID, &o.Kind, &o.RideID, &o.SlotID, &o.SeriesID, &o.Round, &o.Status, &o.Reason, &o.OpenedAt, &o.ExpiresAt); err != nil {
			return out, err
		}
		out = append(out, o)
	}
	return out, rows.Err()
}

func (s *Service) rideViews(ctx context.Context, q querier, ids []uuid.UUID) ([]RideView, error) {
	out := []RideView{}
	for _, id := range ids {
		r, err := readRide(ctx, q, id)
		if err != nil {
			return out, err
		}
		v, err := s.rideView(ctx, q, r, false)
		if err != nil {
			return out, err
		}
		out = append(out, v)
	}
	return out, nil
}

func (s *Service) leaveRideOf(ctx context.Context, q querier, r rideRow) (LeaveRide, error) {
	c, err := s.rideContext(ctx, q, r)
	if err != nil {
		return LeaveRide{}, err
	}
	lr := LeaveRide{RideID: r.ID, ID: r.ID, SeriesID: r.SeriesID, LocalDate: scheduling.FormatDate(r.LocalDate),
		Day: scheduling.WeekdayName(scheduling.ISOWeekday(r.LocalDate)), Direction: c.Direction, PickupAt: r.PickupAt,
		LocalPickupTime: s.localClock(r.PickupAt, c.Series.TimeZone), RiderID: r.RiderID, RiderName: c.RiderName,
		RiderFirstName: FirstName(c.RiderName), Status: r.Status}
	switch r.Status {
	case lifecycle.NeedsDriver:
		lr.CoverStatus, lr.CoverLabel = "finding", "Finding cover"
	case lifecycle.Failed:
		lr.CoverStatus, lr.CoverLabel = "no_cover", "No cover found"
	case lifecycle.Skipped, lifecycle.Cancelled:
		lr.CoverStatus, lr.CoverLabel = "skipped", "Skipped"
	default:
		lr.CoverStatus = "covered"
		if c.Driver != nil {
			lr.Cover = &LeaveCover{ID: c.Driver.ID, Name: c.Driver.Name, FirstName: FirstName(c.Driver.Name),
				VehicleType: c.Driver.VehicleType, VehicleNumber: c.Driver.VehicleNumber}
			lr.CoverLabel = nameAndInitial(c.Driver.Name) + " · " + c.Driver.VehicleType
		}
	}
	var offer uuid.UUID
	err = q.QueryRow(ctx, `select id from offers where kind = 'ride' and ride_id = $1 order by opened_at desc, round desc limit 1`, r.ID).Scan(&offer)
	if err == nil {
		lr.OfferID = &offer
	} else if !noRows(err) {
		return lr, err
	}
	return lr, nil
}

func groupByRider(rides []LeaveRide) []LeaveRider {
	out := []LeaveRider{}
	idx := map[uuid.UUID]int{}
	for _, r := range rides {
		i, ok := idx[r.RiderID]
		if !ok {
			i = len(out)
			idx[r.RiderID] = i
			out = append(out, LeaveRider{RiderID: r.RiderID, Name: r.RiderName, FirstName: r.RiderFirstName, Times: []string{}, Rides: []LeaveRide{}})
		}
		g := &out[i]
		g.RideCount++
		g.Rides = append(g.Rides, r)
		if !slices.Contains(g.Times, r.LocalPickupTime) {
			g.Times = append(g.Times, r.LocalPickupTime)
		}
	}
	return out
}

func leaveStatus(l leaveRow, today time.Time) string {
	switch {
	case l.CancelledAt != nil:
		return "cancelled"
	case l.To.Before(today):
		return "ended"
	case l.From.After(today):
		return "scheduled"
	}
	return "running"
}

// leaveView builds a leave with every ride of the driver's that it took
// away (previous driver = this driver, on the leave's dates).
func (s *Service) leaveView(ctx context.Context, q querier, l leaveRow, now time.Time) (LeaveView, error) {
	today := s.today(now)
	v := LeaveView{ID: l.ID, DriverID: l.DriverID, FromDate: scheduling.FormatDate(l.From), ToDate: scheduling.FormatDate(l.To),
		Days: scheduling.LeaveDays(l.From, l.To), BackOn: scheduling.FormatDate(scheduling.AddDays(l.To, 1)),
		Status: leaveStatus(l, today), CreatedAt: l.CreatedAt, ChangedAt: l.ChangedAt, CancelledAt: l.CancelledAt,
		Rides: []LeaveRide{}}
	v.From, v.To = v.FromDate, v.ToDate
	rows, err := q.Query(ctx, "select "+rideCols+` from rides where previous_driver_id = $1 and local_date between $2 and $3
		and (driver_id is null or driver_id <> $1) order by pickup_at, id`, l.DriverID, l.From, l.To)
	if err != nil {
		return v, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return v, err
	}
	for _, r := range rides {
		lr, err := s.leaveRideOf(ctx, q, r)
		if err != nil {
			return v, err
		}
		v.Rides = append(v.Rides, lr)
	}
	v.RideCount = len(v.Rides)
	v.Riders = groupByRider(v.Rides)
	return v, nil
}

// ---------------------------------------------------------------- reads

// takenRides are the driver's rides on [from]..[to] that leave would hand
// to covers: assigned and more than 15 minutes away, in id order.
func (s *Service) takenRides(ctx context.Context, q querier, driverID uuid.UUID, from, to, now time.Time, lock bool) ([]rideRow, error) {
	sql := "select " + rideCols + ` from rides where driver_id = $1 and local_date between $2 and $3
		and status = 'assigned' and pickup_at > $4 order by id`
	if lock {
		sql += " for update"
	}
	rows, err := q.Query(ctx, sql, driverID, from, to, now.Add(scheduling.LeaveKeepsBefore))
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
}

func parseLeaveRange(today time.Time, from, to time.Time) error {
	if msg := scheduling.CheckLeaveRange(today, from, to); msg != "" {
		return badRange(msg)
	}
	return nil
}

// LeavePreviewFor is leave.preview: the rides that would go to cover, by
// rider. Nothing is saved.
func (s *Service) LeavePreviewFor(ctx context.Context, driverID uuid.UUID, from, to time.Time) (LeavePreview, error) {
	now := s.Clock.Now()
	out := LeavePreview{From: scheduling.FormatDate(from), To: scheduling.FormatDate(to), Rides: []LeaveRide{}, Riders: []LeaveRider{}}
	out.FromDate, out.ToDate = out.From, out.To
	if _, err := readDriver(ctx, s.DB, driverID); err != nil {
		if noRows(err) {
			return out, errf(403, "not_a_driver", "This needs a driver account.")
		}
		return out, err
	}
	if err := parseLeaveRange(s.today(now), from, to); err != nil {
		return out, err
	}
	out.Days = scheduling.LeaveDays(from, to)
	rides, err := s.takenRides(ctx, s.DB, driverID, from, to, now, false)
	if err != nil {
		return out, err
	}
	slices.SortFunc(rides, func(a, b rideRow) int { return a.PickupAt.Compare(b.PickupAt) })
	for _, r := range rides {
		lr, err := s.leaveRideOf(ctx, s.DB, r)
		if err != nil {
			return out, err
		}
		lr.CoverStatus, lr.CoverLabel = "needs_cover", "Needs a cover"
		out.Rides = append(out.Rides, lr)
	}
	out.RideCount = len(out.Rides)
	out.Riders = groupByRider(out.Rides)
	word := "rides need"
	if out.RideCount == 1 {
		word = "ride needs"
	}
	out.Message = fmt.Sprintf("%d %s a cover", out.RideCount, word)
	return out, nil
}

// ListLeave is leave.list: current and future leave, each with its rides'
// cover status.
func (s *Service) ListLeave(ctx context.Context, driverID uuid.UUID) ([]LeaveView, error) {
	now := s.Clock.Now()
	rows, err := s.DB.Query(ctx, "select "+leaveCols+` from driver_leave where driver_id = $1 and cancelled_at is null
		and to_date >= $2 order by from_date`, driverID, s.today(now))
	if err != nil {
		return nil, err
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (leaveRow, error) { return scanLeave(r) })
	if err != nil {
		return nil, err
	}
	out := []LeaveView{}
	for _, l := range list {
		v, err := s.leaveView(ctx, s.DB, l, now)
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, nil
}

// ---------------------------------------------------------------- writes

func isExclusion(err error, constraint string) bool {
	var pe *pgconn.PgError
	return errors.As(err, &pe) && pe.Code == "23P01" && (constraint == "" || pe.ConstraintName == constraint)
}

// overlapError is 409 leave_overlaps with the leave in the way.
func (s *Service) overlapError(ctx context.Context, q querier, driverID uuid.UUID, from, to time.Time, except uuid.UUID, now time.Time) error {
	l, err := scanLeave(q.QueryRow(ctx, "select "+leaveCols+` from driver_leave where driver_id = $1 and cancelled_at is null
		and from_date <= $3 and to_date >= $2 and id <> $4 order by from_date limit 1`, driverID, from, to, except))
	if noRows(err) {
		return nil
	}
	if err != nil {
		return err
	}
	first := l.From
	if from.After(first) {
		first = from
	}
	e := errf(409, "leave_overlaps", "You already have time off on %s", first.Format("Mon 2 Jan"))
	if v, verr := s.leaveView(ctx, q, l, now); verr == nil {
		e.State = v
	}
	return e
}

// handToCover moves one of the driver's rides (locked) to a cover: no
// driver, needs_driver (reason leave), the rider told, a one-ride offer
// that excludes the driver.
func (s *Service) handToCover(ctx context.Context, tx pgx.Tx, d driverRow, r rideRow, now time.Time) error {
	if err := changeStatus(ctx, tx, r, lifecycle.NeedsDriver, now,
		"driver_id = null, previous_driver_id = $5, needs_driver_reason = 'leave', reminder_sent_at = null", d.ID); err != nil {
		return err
	}
	if err := rideEvent(ctx, tx, now, &d.ID, r, "ride.leave", lifecycle.NeedsDriver, map[string]any{"driver_id": d.ID, "reason": "leave"}); err != nil {
		return err
	}
	r, err := lockRide(ctx, tx, r.ID)
	if err != nil {
		return err
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return err
	}
	if err := s.push(ctx, tx, now, r.RiderID, "ride_needs_driver", "Finding another driver",
		fmt.Sprintf("%s is off on %s. We're finding you another driver.", label(FirstName(d.Name), "Your driver"), dayWord(r.LocalDate)),
		rideData(r)); err != nil {
		return err
	}
	if live, err := liveRideOffer(ctx, tx, r.ID); err != nil || live {
		return err
	}
	return s.openRideOffer(ctx, tx, r, c, 1, now)
}

// AddLeave is leave.add.
func (s *Service) AddLeave(ctx context.Context, driverID uuid.UUID, from, to time.Time) (LeaveResult, error) {
	now := s.Clock.Now()
	var out LeaveResult
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, driverID)
		if noRows(err) {
			return errf(403, "not_a_driver", "This needs a driver account.")
		}
		if err != nil {
			return err
		}
		if err := parseLeaveRange(s.today(now), from, to); err != nil {
			return err
		}
		if err := s.overlapError(ctx, tx, driverID, from, to, uuid.Nil, now); err != nil {
			return err
		}
		l, err := scanLeave(tx.QueryRow(ctx, `insert into driver_leave (driver_id, from_date, to_date, created_at) values ($1, $2, $3, $4)
			returning `+leaveCols, driverID, from, to, now))
		if isExclusion(err, "") {
			return errf(409, "leave_overlaps", "You already have time off on %s", from.Format("Mon 2 Jan"))
		}
		if err != nil {
			return err
		}
		if err := event(ctx, tx, now, &driverID, "driver_leave", l.ID, "leave.added", map[string]any{
			"driver_id": driverID, "from_date": scheduling.FormatDate(from), "to_date": scheduling.FormatDate(to)}); err != nil {
			return err
		}
		rides, err := s.takenRides(ctx, tx, driverID, from, to, now, true)
		if err != nil {
			return err
		}
		var ids []uuid.UUID
		for _, r := range rides {
			if err := s.handToCover(ctx, tx, d, r, now); err != nil {
				return err
			}
			ids = append(ids, r.ID)
		}
		v, err := s.leaveView(ctx, tx, l, now)
		if err != nil {
			return err
		}
		out = LeaveResult{Leave: v, RidesReturned: []uuid.UUID{}, RidesCovered: []uuid.UUID{}, RidesStillOpen: []uuid.UUID{}}
		if out.Rides, err = s.rideViews(ctx, tx, ids); err != nil {
			return err
		}
		out.Offers, err = liveOffersFor(ctx, tx, ids, nil)
		return err
	})
	return out, err
}

// LeaveChange is a leave.change request: a new To date, or cancel.
type LeaveChange struct {
	To     *time.Time
	Cancel bool
}

// ChangeLeave is leave.change: shorten (or lengthen) or cancel. Each ride
// on a date given back that is still needs_driver returns to the driver if
// it fits (its offer closes, cancelled); otherwise its offer keeps running.
// Covered rides stay with their cover.
func (s *Service) ChangeLeave(ctx context.Context, driverID, leaveID uuid.UUID, ch LeaveChange) (LeaveResult, error) {
	now := s.Clock.Now()
	today := s.today(now)
	var out LeaveResult
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, driverID)
		if noRows(err) {
			return errf(403, "not_a_driver", "This needs a driver account.")
		}
		if err != nil {
			return err
		}
		l, err := scanLeave(tx.QueryRow(ctx, "select "+leaveCols+" from driver_leave where id = $1 for update", leaveID))
		if noRows(err) || (err == nil && l.DriverID != driverID) {
			return errNotFound("leave")
		}
		if err != nil {
			return err
		}
		if l.CancelledAt != nil || l.To.Before(today) {
			e := errf(409, "already_ended", "%s", scheduling.LeaveEndedText)
			if v, verr := s.leaveView(ctx, tx, l, now); verr == nil {
				e.State = v
			}
			return e
		}
		if !ch.Cancel && ch.To == nil {
			return badRange(scheduling.LeaveNoChange)
		}
		newTo := scheduling.AddDays(l.From, -1)
		if !ch.Cancel {
			newTo = *ch.To
			if msg := scheduling.CheckLeaveChange(today, l.From, l.To, newTo); msg != "" {
				return badRange(msg)
			}
		}
		var lo, hi time.Time
		var giveBack bool
		if ch.Cancel {
			if _, err := tx.Exec(ctx, "update driver_leave set cancelled_at = $2, changed_at = $2 where id = $1", l.ID, now); err != nil {
				return err
			}
			l.CancelledAt, l.ChangedAt = &now, &now
		} else {
			if newTo.After(l.To) {
				if err := s.overlapError(ctx, tx, driverID, scheduling.AddDays(l.To, 1), newTo, l.ID, now); err != nil {
					return err
				}
			}
			if _, err := tx.Exec(ctx, "update driver_leave set to_date = $2, changed_at = $3 where id = $1", l.ID, newTo, now); err != nil {
				if isExclusion(err, "") {
					return errf(409, "leave_overlaps", "You already have time off on %s", scheduling.AddDays(l.To, 1).Format("Mon 2 Jan"))
				}
				return err
			}
		}
		if err := event(ctx, tx, now, &driverID, "driver_leave", l.ID, "leave.changed", map[string]any{
			"driver_id": driverID, "cancelled": ch.Cancel, "old_to_date": scheduling.FormatDate(l.To), "new_to_date": scheduling.FormatDate(newTo)}); err != nil {
			return err
		}
		out = LeaveResult{Rides: []RideView{}, Offers: []RideOfferBrief{}, RidesReturned: []uuid.UUID{}, RidesCovered: []uuid.UUID{}, RidesStillOpen: []uuid.UUID{}}
		if !ch.Cancel && newTo.After(l.To) {
			// Lengthened: the new dates' rides go to covers.
			rides, err := s.takenRides(ctx, tx, driverID, scheduling.AddDays(l.To, 1), newTo, now, true)
			if err != nil {
				return err
			}
			for _, r := range rides {
				if err := s.handToCover(ctx, tx, d, r, now); err != nil {
					return err
				}
			}
		} else {
			lo, hi, giveBack = scheduling.RemovedLeaveDates(today, l.From, l.To, newTo)
		}
		if giveBack {
			rows, err := tx.Query(ctx, `select id from rides where previous_driver_id = $1 and local_date between $2 and $3
				and (driver_id is null or driver_id <> $1) order by id`, driverID, lo, hi)
			if err != nil {
				return err
			}
			ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
			if err != nil {
				return err
			}
			for _, id := range ids {
				r, err := lockRide(ctx, tx, id)
				if err != nil {
					return err
				}
				switch r.Status {
				case lifecycle.NeedsDriver:
				case lifecycle.Assigned, lifecycle.OnTheWay, lifecycle.Completed, lifecycle.RiderNoShow:
					out.RidesCovered = append(out.RidesCovered, r.ID)
					continue
				default:
					continue
				}
				back, err := s.giveBack(ctx, tx, d, r, now)
				if err != nil {
					return err
				}
				if back {
					out.RidesReturned = append(out.RidesReturned, r.ID)
				} else {
					out.RidesStillOpen = append(out.RidesStillOpen, r.ID)
				}
			}
		}
		if !ch.Cancel {
			l.To = newTo
			l.ChangedAt = &now
		}
		v, err := s.leaveView(ctx, tx, l, now)
		if err != nil {
			return err
		}
		out.Leave = v
		return nil
	})
	return out, err
}

// giveBack returns a needs_driver ride (locked) to the driver whose leave
// was cut, when it fits their day and pickup is still ahead: its offer
// closes (cancelled) and the rider is told. False when it stays offered.
func (s *Service) giveBack(ctx context.Context, tx pgx.Tx, d driverRow, r rideRow, now time.Time) (bool, error) {
	if !now.Before(r.PickupAt) {
		return false, nil
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return false, err
	}
	fit, err := s.fitRide(ctx, tx, d, r, c, r.PickupAt)
	if err != nil || !fit.Fits {
		return false, err
	}
	ok, err := s.tryUpdate(ctx, tx, `update rides set status = 'assigned', driver_id = $2, reminder_sent_at = null,
		version = version + 1, updated_at = $3 where id = $1 and status = 'needs_driver'`, r.ID, d.ID, now)
	if err != nil || !ok {
		return false, err
	}
	if err := rideEvent(ctx, tx, now, &d.ID, r, "ride.returned", lifecycle.Assigned, map[string]any{"driver_id": d.ID, "reason": "leave_changed"}); err != nil {
		return false, err
	}
	if err := s.closeRideOffersTelling(ctx, tx, r, "cancelled", "This ride is no longer needed.", now); err != nil {
		return false, err
	}
	return true, s.push(ctx, tx, now, r.RiderID, "ride_driver_back", "Driver back",
		fmt.Sprintf("%s is driving you after all on %s at %s.", label(FirstName(d.Name), "Your driver"), dayWord(r.LocalDate),
			s.localClock(r.PickupAt, c.Series.TimeZone)), rideData(r))
}

// closeRideOffersTelling closes a ride's live offers with [outcome] and
// tells the drivers who were interested [msg].
func (s *Service) closeRideOffersTelling(ctx context.Context, tx pgx.Tx, r rideRow, outcome, msg string, now time.Time) error {
	rows, err := tx.Query(ctx, `update offers set status = 'closed', outcome = $2, closed_at = $3
		where ride_id = $1 and kind = 'ride' and status in ('open', 'closing') returning id`, r.ID, outcome, now)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := event(ctx, tx, now, nil, "offer", id, "offer.closed", map[string]any{"outcome": outcome, "ride_id": r.ID}); err != nil {
			return err
		}
		rows, err := tx.Query(ctx, `select driver_id from offer_recipients where offer_id = $1 and interested_at is not null and result is null`, id)
		if err != nil {
			return err
		}
		drivers, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
		if err != nil {
			return err
		}
		data := rideData(r)
		data["offer_id"] = id.String()
		for _, d := range drivers {
			if err := s.push(ctx, tx, now, d, "offer_withdrawn", "Request withdrawn", msg, data); err != nil {
				return err
			}
		}
	}
	return nil
}
