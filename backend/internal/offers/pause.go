package offers

// R3, pausing a series between two dates: rides from the start to the day
// before back-on are skipped (skip_reason pause), rows not generated yet
// are created early, already skipped; the drivers keep every slot. The
// series shows paused while today is inside the pause (the sweeper's
// pause_status). Ending early or cancelling brings the rides back with
// their slot's driver when they still fit, else to a one-ride offer.

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

type pauseRow struct {
	ID           uuid.UUID
	SeriesID     uuid.UUID
	From, BackOn time.Time
	CreatedAt    time.Time
	EndedEarlyAt *time.Time
	CancelledAt  *time.Time
	ClosedAt     *time.Time
}

const pauseCols = "id, series_id, from_date, back_on, created_at, ended_early_at, cancelled_at, closed_at"

func scanPause(row pgx.CollectableRow) (pauseRow, error) {
	var p pauseRow
	err := row.Scan(&p.ID, &p.SeriesID, &p.From, &p.BackOn, &p.CreatedAt, &p.EndedEarlyAt, &p.CancelledAt, &p.ClosedAt)
	return p, err
}

// readPauses is a series' pauses that weren't cancelled, oldest first.
func readPauses(ctx context.Context, q querier, seriesID uuid.UUID) ([]pauseRow, error) {
	rows, err := q.Query(ctx, "select "+pauseCols+" from series_pauses where series_id = $1 and cancelled_at is null order by from_date", seriesID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanPause)
}

// openPause is the series' running or future pause, if any.
func openPause(ctx context.Context, q querier, seriesID uuid.UUID, lock bool) (*pauseRow, error) {
	sql := "select " + pauseCols + " from series_pauses where series_id = $1 and closed_at is null"
	if lock {
		sql += " for update"
	}
	rows, err := q.Query(ctx, sql, seriesID)
	if err != nil {
		return nil, err
	}
	list, err := pgx.CollectRows(rows, scanPause)
	if err != nil || len(list) == 0 {
		return nil, err
	}
	return &list[0], nil
}

func inAnyPause(pauses []pauseRow, date time.Time) bool {
	for _, p := range pauses {
		if scheduling.InPause(date, p.From, p.BackOn) {
			return true
		}
	}
	return false
}

// insertSkippedRide creates a ride inside a pause, already skipped.
func insertSkippedRide(ctx context.Context, tx pgx.Tx, se seriesRow, sl slotRow, date, pickup, drop time.Time, now time.Time) (uuid.UUID, error) {
	var id uuid.UUID
	err := tx.QueryRow(ctx, `insert into rides (series_id, slot_id, rider_id, driver_id, local_date, pickup_at, drop_at, busy_until,
			status, skip_reason, fare_snapshot, created_at, updated_at)
		values ($1, $2, $3, null, $4, $5, $6, $7, 'skipped', 'pause', $8, $9, $9)
		on conflict (slot_id, local_date) do nothing returning id`,
		se.ID, sl.ID, se.RiderID, date, pickup, drop, drop.Add(scheduling.Buffer), se.SuggestedFare, now).Scan(&id)
	if noRows(err) {
		return uuid.Nil, nil
	}
	if err != nil {
		return uuid.Nil, err
	}
	return id, event(ctx, tx, now, nil, "ride", id, "ride.created", map[string]any{"status": "skipped", "skip_reason": "pause", "series_id": se.ID})
}

// PauseView is a pause as the apps see it. last_day is the day before back_on.
type PauseView struct {
	ID           uuid.UUID  `json:"id"`
	SeriesID     uuid.UUID  `json:"series_id"`
	FromDate     string     `json:"from_date"`
	From         string     `json:"from"`
	BackOn       string     `json:"back_on"`
	LastDay      string     `json:"last_day"`
	Status       string     `json:"status"` // scheduled, running, ended, cancelled
	CreatedAt    time.Time  `json:"created_at"`
	EndedEarlyAt *time.Time `json:"ended_early_at"`
	CancelledAt  *time.Time `json:"cancelled_at"`
}

func pauseView(p pauseRow, today time.Time) PauseView {
	v := PauseView{ID: p.ID, SeriesID: p.SeriesID, FromDate: scheduling.FormatDate(p.From), From: scheduling.FormatDate(p.From),
		BackOn: scheduling.FormatDate(p.BackOn), LastDay: scheduling.FormatDate(scheduling.AddDays(p.BackOn, -1)),
		CreatedAt: p.CreatedAt, EndedEarlyAt: p.EndedEarlyAt, CancelledAt: p.CancelledAt}
	switch {
	case p.CancelledAt != nil:
		v.Status = "cancelled"
	case !today.Before(p.BackOn) || p.ClosedAt != nil:
		v.Status = "ended"
	case !today.Before(p.From):
		v.Status = "running"
	default:
		v.Status = "scheduled"
	}
	return v
}

// PauseResult is series.pause / series.end_pause's answer.
type PauseResult struct {
	Pause         PauseView   `json:"pause"`
	RidesSkipped  []uuid.UUID `json:"rides_skipped"`
	RidesRestored []uuid.UUID `json:"rides_restored"`
	RidesOffered  []uuid.UUID `json:"rides_offered"`
	CommuteDays   *int        `json:"commute_days,omitempty"`
	Series        SeriesView  `json:"series"`
}

func badRange(msg string) *Error { return errf(422, "bad_range", "%s", msg) }

// lockForPause locks the drivers of the series' slots and of its rides in
// [from, to) (in id order), then the series; errRetry when a driver
// changed in between.
func (s *Service) lockForPause(ctx context.Context, tx pgx.Tx, seriesID uuid.UUID, from, to time.Time) (map[uuid.UUID]driverRow, seriesRow, error) {
	ids := func() ([]uuid.UUID, error) {
		rows, err := tx.Query(ctx, `select driver_id from series_slots where series_id = $1 and driver_id is not null
			union select driver_id from rides where series_id = $1 and driver_id is not null and local_date >= $2 and local_date < $3
			  and status in ('assigned', 'needs_driver')`, seriesID, from, to)
		if err != nil {
			return nil, err
		}
		return pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	}
	before, err := ids()
	if err != nil {
		return nil, seriesRow{}, err
	}
	locked, err := lockDrivers(ctx, tx, before)
	if err != nil {
		return nil, seriesRow{}, err
	}
	se, err := lockSeries(ctx, tx, seriesID)
	if err != nil {
		return nil, se, err
	}
	after, err := ids()
	if err != nil {
		return nil, se, err
	}
	if !subset(after, locked) {
		return nil, se, errRetry
	}
	return locked, se, nil
}

func (s *Service) seriesError(ctx context.Context, err error, seriesID uuid.UUID) error {
	e, ok := err.(*Error)
	if !ok || e.State != nil || e.Status == 403 || e.Status == 404 || e.Status == 400 {
		return err
	}
	if v, verr := s.seriesView(ctx, s.DB, seriesID); verr == nil {
		e.State = v
	}
	return e
}

// closeFinishedPauses marks pauses whose back-on date has come as over.
func closeFinishedPauses(ctx context.Context, q querier, seriesID *uuid.UUID, today, now time.Time) error {
	_, err := q.Exec(ctx, `update series_pauses set closed_at = $2
		where closed_at is null and back_on <= $1 and ($3::uuid is null or series_id = $3)`, today, now, seriesID)
	return err
}

// Pause is series.pause.
func (s *Service) Pause(ctx context.Context, riderID, seriesID uuid.UUID, from, backOn time.Time) (PauseResult, error) {
	now := s.Clock.Now()
	out := PauseResult{RidesSkipped: []uuid.UUID{}, RidesRestored: []uuid.UUID{}, RidesOffered: []uuid.UUID{}}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		today := s.today(now)
		if msg := scheduling.CheckPauseRange(today, from, backOn); msg != "" {
			return badRange(msg)
		}
		locked, se, err := s.lockForPause(ctx, tx, seriesID, from, backOn)
		if err != nil {
			return err
		}
		if err := closeFinishedPauses(ctx, tx, &se.ID, today, now); err != nil {
			return err
		}
		if p, err := openPause(ctx, tx, se.ID, true); err != nil {
			return err
		} else if p != nil {
			return &Error{Status: 409, Code: "pause_exists", Message: "There's already a pause. Change or end it instead.",
				Extra: map[string]any{"pause": pauseView(*p, today)}}
		}
		if se.Status != "active" && se.Status != "paused" {
			return errf(409, "wrong_status", "Only an active series can be paused.")
		}
		var p pauseRow
		if err := tx.QueryRow(ctx, `insert into series_pauses (series_id, from_date, back_on, created_by, created_at)
			values ($1, $2, $3, $4, $5) returning `+pauseCols, se.ID, from, backOn, riderID, now).
			Scan(&p.ID, &p.SeriesID, &p.From, &p.BackOn, &p.CreatedAt, &p.EndedEarlyAt, &p.CancelledAt, &p.ClosedAt); err != nil {
			return err
		}
		// Rides in the range → skipped (pause), except those already past the cutoff.
		rows, err := tx.Query(ctx, "select "+rideCols+` from rides where series_id = $1 and local_date >= $2 and local_date < $3
			and status in ('assigned', 'needs_driver') order by pickup_at for update`, se.ID, from, backOn)
		if err != nil {
			return err
		}
		rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
		if err != nil {
			return err
		}
		out.RidesSkipped = out.RidesSkipped[:0]
		for _, r := range rides {
			if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
				continue // stays booked
			}
			if _, err := tx.Exec(ctx, `update rides set status = 'skipped', skip_reason = 'pause', driver_id = null,
					previous_driver_id = coalesce($2, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $3
				where id = $1`, r.ID, r.DriverID, now); err != nil {
				return err
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.skipped", lifecycle.Skipped,
				map[string]any{"skip_reason": "pause", "pause_id": p.ID, "driver_id": r.DriverID}); err != nil {
				return err
			}
			if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
				return err
			}
			out.RidesSkipped = append(out.RidesSkipped, r.ID)
		}
		// Rows not generated yet are created early, already skipped.
		slots, err := readSlots(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		loc := s.loc(se.TimeZone)
		start := from
		if se.StartDate.After(start) {
			start = se.StartDate
		}
		days := map[string]bool{}
		for _, sl := range slots {
			if !sl.Active {
				continue
			}
			for _, date := range scheduling.RideDates(sl.Weekday, start, scheduling.AddDays(backOn, -1)) {
				days[scheduling.FormatDate(date)] = true
				pickup := scheduling.LocalInstant(date, sl.Pickup, loc)
				if !pickup.After(now) {
					continue
				}
				id, err := insertSkippedRide(ctx, tx, se, sl, date, pickup, pickup.Add(time.Duration(se.TravelMinutes)*time.Minute), now)
				if err != nil {
					return err
				}
				if id != uuid.Nil {
					out.RidesSkipped = append(out.RidesSkipped, id)
				}
			}
		}
		n := len(days)
		out.CommuteDays = &n
		if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.pause_created", map[string]any{
			"pause_id": p.ID, "from_date": scheduling.FormatDate(from), "back_on": scheduling.FormatDate(backOn),
			"rides_skipped": len(out.RidesSkipped)}); err != nil {
			return err
		}
		if !today.Before(from) && se.Status == "active" {
			if err := s.setSeriesStatus(ctx, tx, se, "paused", &riderID, now); err != nil {
				return err
			}
		}
		rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
		msg := fmt.Sprintf("%s is paused from %s to %s. You keep their days.", rider, dayDate(from), dayDate(scheduling.AddDays(backOn, -1)))
		for _, id := range sortedIDs(mapKeys(locked)) {
			if err := s.push(ctx, tx, now, id, "series_paused", "Rider paused", msg,
				map[string]string{"series_id": se.ID.String(), "pause_id": p.ID.String()}); err != nil {
				return err
			}
		}
		out.Pause = pauseView(p, today)
		out.Series, err = s.seriesView(ctx, tx, se.ID)
		return err
	})
	return out, s.seriesError(ctx, err, seriesID)
}

func mapKeys(m map[uuid.UUID]driverRow) []uuid.UUID {
	var out []uuid.UUID
	for k := range m {
		out = append(out, k)
	}
	return out
}

func (s *Service) setSeriesStatus(ctx context.Context, tx pgx.Tx, se seriesRow, status string, actor *uuid.UUID, now time.Time) error {
	if _, err := tx.Exec(ctx, "update series set status = $2, version = version + 1, updated_at = $3 where id = $1", se.ID, status, now); err != nil {
		return err
	}
	return event(ctx, tx, now, actor, "series", se.ID, "series."+status, map[string]any{"old_status": se.Status, "new_status": status})
}

// restorePaused brings back the rides a pause skipped, from [lo] to before
// [hi]: each with its slot's driver when it still fits their day, else
// needs_driver with a one-ride offer (no warning: the rider can't choose
// another driver anyway). Rides past the cutoff stay skipped.
func (s *Service) restorePaused(ctx context.Context, tx pgx.Tx, riderID uuid.UUID, se seriesRow, locked map[uuid.UUID]driverRow,
	lo, hi time.Time, now time.Time) (restored, offered []uuid.UUID, err error) {
	rows, err := tx.Query(ctx, "select "+rideCols+` from rides where series_id = $1 and status = 'skipped' and skip_reason = 'pause'
		and local_date >= $2 and local_date < $3 order by pickup_at for update`, se.ID, lo, hi)
	if err != nil {
		return nil, nil, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return nil, nil, err
	}
	for _, r := range rides {
		if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
			continue
		}
		sl, err := slotOf(ctx, tx, r)
		if err != nil {
			return nil, nil, err
		}
		c, err := s.rideContext(ctx, tx, r)
		if err != nil {
			return nil, nil, err
		}
		var d *driverRow
		if sl != nil && sl.DriverID != nil {
			if dr, ok := locked[*sl.DriverID]; ok {
				d = &dr
			}
		}
		if d != nil {
			fit, err := s.fitRide(ctx, tx, *d, r, c, r.PickupAt)
			if err != nil {
				return nil, nil, err
			}
			if fit.Fits {
				ok, err := s.tryUpdate(ctx, tx, `update rides set status = 'assigned', driver_id = $2, skip_reason = null,
					reminder_sent_at = null, version = version + 1, updated_at = $3 where id = $1 and status = 'skipped'`, r.ID, d.ID, now)
				if err != nil {
					return nil, nil, err
				}
				if ok {
					if err := rideEvent(ctx, tx, now, &riderID, r, "ride.unpaused", lifecycle.Assigned, map[string]any{"driver_id": d.ID}); err != nil {
						return nil, nil, err
					}
					restored = append(restored, r.ID)
					continue
				}
			}
		}
		var prev *uuid.UUID
		if d != nil {
			prev = &d.ID
		}
		if _, err := tx.Exec(ctx, `update rides set status = 'needs_driver', driver_id = null, skip_reason = null,
				previous_driver_id = coalesce($2, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $3
			where id = $1`, r.ID, prev, now); err != nil {
			return nil, nil, err
		}
		if err := rideEvent(ctx, tx, now, &riderID, r, "ride.unpaused", lifecycle.NeedsDriver, map[string]any{"fits": false, "slot_driver_id": prev}); err != nil {
			return nil, nil, err
		}
		r, err = lockRide(ctx, tx, r.ID)
		if err != nil {
			return nil, nil, err
		}
		if err := s.reoffer(ctx, tx, r, c, now, true); err != nil {
			return nil, nil, err
		}
		offered = append(offered, r.ID)
	}
	return restored, offered, nil
}

// EndPause is series.end_pause: a new, earlier back-on date (tomorrow or
// later; default tomorrow).
func (s *Service) EndPause(ctx context.Context, riderID, seriesID uuid.UUID, backOn *time.Time) (PauseResult, error) {
	now := s.Clock.Now()
	out := PauseResult{RidesSkipped: []uuid.UUID{}, RidesRestored: []uuid.UUID{}, RidesOffered: []uuid.UUID{}}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		today := s.today(now)
		if err := closeFinishedPauses(ctx, tx, &seriesID, today, now); err != nil {
			return err
		}
		p, err := openPause(ctx, s.DB, seriesID, false)
		if err != nil {
			return err
		}
		if p == nil {
			return errf(409, "no_pause", "There's no pause to end.")
		}
		newBack := scheduling.AddDays(today, 1)
		if backOn != nil {
			newBack = *backOn
		}
		if msg := scheduling.CheckEndPause(today, p.From, p.BackOn, newBack); msg != "" {
			return badRange(msg)
		}
		locked, se, err := s.lockForPause(ctx, tx, seriesID, newBack, p.BackOn)
		if err != nil {
			return err
		}
		if p, err = openPause(ctx, tx, seriesID, true); err != nil || p == nil {
			if err == nil {
				err = errRetry
			}
			return err
		}
		oldBack := p.BackOn
		if _, err := tx.Exec(ctx, "update series_pauses set back_on = $2, ended_early_at = $3 where id = $1", p.ID, newBack, now); err != nil {
			return err
		}
		p.BackOn, p.EndedEarlyAt = newBack, &now
		if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.pause_ended_early", map[string]any{
			"pause_id": p.ID, "old_back_on": scheduling.FormatDate(oldBack), "new_back_on": scheduling.FormatDate(newBack)}); err != nil {
			return err
		}
		restored, offered, err := s.restorePaused(ctx, tx, riderID, se, locked, newBack, oldBack, now)
		if err != nil {
			return err
		}
		out.RidesRestored, out.RidesOffered = append([]uuid.UUID{}, restored...), append([]uuid.UUID{}, offered...)
		if err := s.tellBack(ctx, tx, se, locked, newBack, now); err != nil {
			return err
		}
		out.Pause = pauseView(*p, today)
		out.Series, err = s.seriesView(ctx, tx, se.ID)
		return err
	})
	return out, s.seriesError(ctx, err, seriesID)
}

func (s *Service) tellBack(ctx context.Context, tx pgx.Tx, se seriesRow, locked map[uuid.UUID]driverRow, from time.Time, now time.Time) error {
	rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
	for _, id := range sortedIDs(mapKeys(locked)) {
		if err := s.push(ctx, tx, now, id, "series_unpaused", "Rider back", fmt.Sprintf("%s is back from %s.", rider, dayDate(from)),
			map[string]string{"series_id": se.ID.String()}); err != nil {
			return err
		}
	}
	return nil
}

// CancelPause is series.cancel_pause: before the pause starts only (409
// already_started); every paused ride comes back.
func (s *Service) CancelPause(ctx context.Context, riderID, seriesID uuid.UUID) error {
	now := s.Clock.Now()
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		today := s.today(now)
		if err := closeFinishedPauses(ctx, tx, &seriesID, today, now); err != nil {
			return err
		}
		p, err := openPause(ctx, s.DB, seriesID, false)
		if err != nil {
			return err
		}
		if p == nil {
			return errf(409, "no_pause", "There's no pause to cancel.")
		}
		if !today.Before(p.From) {
			return &Error{Status: 409, Code: "already_started", Message: "The pause has started. End it early instead.",
				Extra: map[string]any{"pause": pauseView(*p, today)}}
		}
		locked, se, err := s.lockForPause(ctx, tx, seriesID, p.From, p.BackOn)
		if err != nil {
			return err
		}
		if p, err = openPause(ctx, tx, seriesID, true); err != nil || p == nil {
			if err == nil {
				err = errRetry
			}
			return err
		}
		if _, err := tx.Exec(ctx, "update series_pauses set cancelled_at = $2, closed_at = $2 where id = $1", p.ID, now); err != nil {
			return err
		}
		if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.pause_cancelled", map[string]any{"pause_id": p.ID}); err != nil {
			return err
		}
		if _, _, err := s.restorePaused(ctx, tx, riderID, se, locked, p.From, p.BackOn, now); err != nil {
			return err
		}
		return s.tellBack(ctx, tx, se, locked, p.From, now)
	})
	return s.seriesError(ctx, err, seriesID)
}

// PauseStatuses is the sweeper's pause_status step: a series with a pause
// covering today → paused; a paused series whose pause has ended → active.
// Conditional on the current status, so repeats change nothing. Pauses
// whose back-on date has come are marked over.
func (s *Service) PauseStatuses(ctx context.Context) (int, error) {
	now := s.Clock.Now()
	today := s.today(now)
	if err := closeFinishedPauses(ctx, s.DB, nil, today, now); err != nil {
		return 0, err
	}
	rows, err := s.DB.Query(ctx, `select s.id, case when s.status = 'active' then 'paused' else 'active' end from series s
		where (s.status = 'active' and exists (select 1 from series_pauses p where p.series_id = s.id and p.cancelled_at is null
		                                        and p.from_date <= $1 and p.back_on > $1))
		   or (s.status = 'paused' and not exists (select 1 from series_pauses p where p.series_id = s.id and p.cancelled_at is null
		                                        and p.from_date <= $1 and p.back_on > $1))
		order by s.id`, today)
	if err != nil {
		return 0, err
	}
	type due struct {
		id uuid.UUID
		to string
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (due, error) {
		var d due
		err := r.Scan(&d.id, &d.to)
		return d, err
	})
	if err != nil {
		return 0, err
	}
	n := 0
	for _, d := range list {
		err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
			se, err := lockSeries(ctx, tx, d.id)
			if err != nil {
				return err
			}
			want := map[string]string{"paused": "active", "active": "paused"}[d.to]
			if se.Status != want {
				return nil
			}
			var covered bool
			if err := tx.QueryRow(ctx, `select exists (select 1 from series_pauses where series_id = $1 and cancelled_at is null
				and from_date <= $2 and back_on > $2)`, se.ID, today).Scan(&covered); err != nil {
				return err
			}
			if covered != (d.to == "paused") {
				return nil
			}
			n++
			return s.setSeriesStatus(ctx, tx, se, d.to, nil, now)
		})
		if err != nil {
			return n, err
		}
	}
	return n, nil
}

// ---------------------------------------------------------------- early rows

// EnsureRide is the ride row of a series' [direction] on [date], created
// early (as generation would make it) when it doesn't exist yet: a change
// to a date not generated yet starts from it.
func (s *Service) EnsureRide(ctx context.Context, riderID, seriesID uuid.UUID, date time.Time, direction string) (uuid.UUID, error) {
	dir, err := normDirection(direction)
	if err != nil {
		return uuid.Nil, err
	}
	now := s.Clock.Now()
	var id uuid.UUID
	err = s.retryTx(ctx, func(tx pgx.Tx) error {
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		slots, err := readSlots(ctx, tx, seriesID)
		if err != nil {
			return err
		}
		var sl *slotRow
		for _, x := range slots {
			if x.Weekday == scheduling.ISOWeekday(date) && x.Direction == dir && x.Active {
				x := x
				sl = &x
			}
		}
		if sl == nil {
			return errf(422, "bad_date", "There's no %s ride on %s.", dir, scheduling.FormatDate(date))
		}
		if err := tx.QueryRow(ctx, "select id from rides where slot_id = $1 and local_date = $2", sl.ID, date).Scan(&id); err == nil {
			return nil
		} else if !noRows(err) {
			return err
		}
		locked, err := lockDrivers(ctx, tx, []uuid.UUID{idOrNil(sl.DriverID)})
		if err != nil {
			return err
		}
		se, err := lockSeries(ctx, tx, seriesID)
		if err != nil {
			return err
		}
		if x, err := readSlot(ctx, tx, sl.ID); err != nil {
			return err
		} else if idOrNil(x.DriverID) != idOrNil(sl.DriverID) {
			return errRetry
		}
		if se.Status != "active" && se.Status != "paused" {
			return errf(409, "wrong_status", "Only an active series can change.")
		}
		today := s.today(now)
		if date.Before(today) || date.Before(se.StartDate) || (se.EndsOn != nil && date.After(*se.EndsOn)) {
			return errf(422, "bad_date", "%s has no ride to change.", scheduling.FormatDate(date))
		}
		loc := s.loc(se.TimeZone)
		pickup := scheduling.LocalInstant(date, sl.Pickup, loc)
		drop := pickup.Add(time.Duration(se.TravelMinutes) * time.Minute)
		pauses, err := readPauses(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		if inAnyPause(pauses, date) {
			id, err = insertSkippedRide(ctx, tx, se, *sl, date, pickup, drop, now)
			return err
		}
		status := "needs_driver"
		var driver *uuid.UUID
		if sl.DriverID != nil {
			if _, ok := locked[*sl.DriverID]; ok {
				status, driver = "assigned", sl.DriverID
			}
		}
		id, err = insertRide(ctx, tx, se, *sl, date, pickup, drop, status, driver, now)
		if isExclusionViolation(err) {
			status = "needs_driver"
			id, err = insertRide(ctx, tx, se, *sl, date, pickup, drop, status, nil, now)
		}
		if err != nil {
			return err
		}
		if status == "needs_driver" && id != uuid.Nil {
			r, err := lockRide(ctx, tx, id)
			if err != nil {
				return err
			}
			c, err := s.rideContext(ctx, tx, r)
			if err != nil {
				return err
			}
			return s.reoffer(ctx, tx, r, c, now, false)
		}
		return nil
	})
	return id, err
}

// ---------------------------------------------------------------- schedule

// ScheduleRide is one ride of a day in schedule.month. id is null for a
// date not generated yet.
type ScheduleRide struct {
	ID              *uuid.UUID  `json:"id"`
	Direction       string      `json:"direction"`
	PickupAt        time.Time   `json:"pickup_at"`
	LocalPickupTime string      `json:"local_pickup_time"`
	Status          string      `json:"status"`
	StateLabel      string      `json:"state_label"`
	SkipReason      *string     `json:"skip_reason"`
	RiderChanged    bool        `json:"rider_changed"`
	Driver          *DriverView `json:"driver"`
	PaidMark        *string     `json:"paid_mark"`
	PaymentStatus   string      `json:"payment_status"`
	Fare            int         `json:"fare"`
	CanChange       bool        `json:"can_change"`
	CutoffAt        time.Time   `json:"cutoff_at"`
}

// ScheduleDay is one date.
type ScheduleDay struct {
	Date   string         `json:"date"`
	Day    string         `json:"day"`
	Paused bool           `json:"paused"`
	Rides  []ScheduleRide `json:"rides"`
}

// Schedule is schedule.month.
type Schedule struct {
	SeriesID uuid.UUID     `json:"series_id"`
	Month    string        `json:"month"`
	Days     []ScheduleDay `json:"days"`
	Pauses   []PauseView   `json:"pauses"`
	Summary  struct {
		RidesTaken   int `json:"rides_taken"`
		RidesTotal   int `json:"rides_total"`
		RidesSkipped int `json:"rides_skipped"`
		PaidAmount   int `json:"paid_amount"`
	} `json:"summary"`
}

// ScheduleMonth is schedule.month: each date's rides with time, driver,
// state and paid mark (dates not generated yet from the slots), and the
// pauses.
func (s *Service) ScheduleMonth(ctx context.Context, riderID, seriesID uuid.UUID, month time.Time) (Schedule, error) {
	now := s.Clock.Now()
	out := Schedule{SeriesID: seriesID, Month: month.Format("2006-01"), Days: []ScheduleDay{}, Pauses: []PauseView{}}
	if err := s.checkOwner(ctx, s.DB, riderID, seriesID); err != nil {
		return out, err
	}
	se, err := readSeries(ctx, s.DB, seriesID)
	if err != nil {
		return out, err
	}
	today := s.today(now)
	loc := s.loc(se.TimeZone)
	first := time.Date(month.Year(), month.Month(), 1, 0, 0, 0, 0, time.UTC)
	last := first.AddDate(0, 1, -1)
	pauses, err := readPauses(ctx, s.DB, seriesID)
	if err != nil {
		return out, err
	}
	rows, err := s.DB.Query(ctx, "select "+pauseCols+" from series_pauses where series_id = $1 order by created_at", seriesID)
	if err != nil {
		return out, err
	}
	all, err := pgx.CollectRows(rows, scanPause)
	if err != nil {
		return out, err
	}
	for _, p := range all {
		out.Pauses = append(out.Pauses, pauseView(p, today))
	}
	slots, err := readSlots(ctx, s.DB, seriesID)
	if err != nil {
		return out, err
	}
	dirOf := map[uuid.UUID]string{}
	for _, sl := range slots {
		dirOf[sl.ID] = sl.Direction
	}
	rows, err = s.DB.Query(ctx, "select "+rideCols+" from rides where series_id = $1 and local_date between $2 and $3 order by pickup_at", seriesID, first, last)
	if err != nil {
		return out, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return out, err
	}
	drivers := map[uuid.UUID]*DriverView{}
	driver := func(id *uuid.UUID) *DriverView {
		if id == nil {
			return nil
		}
		if d, ok := drivers[*id]; ok {
			return d
		}
		d := &DriverView{}
		if err := s.DB.QueryRow(ctx, `select user_id, name, vehicle_type, vehicle_number, vehicle_desc, rating::float8 from drivers where user_id = $1`,
			*id).Scan(&d.ID, &d.Name, &d.VehicleType, &d.VehicleNumber, &d.VehicleDesc, &d.Rating); err != nil {
			d = nil
		}
		drivers[*id] = d
		return d
	}
	byDate := map[string][]ScheduleRide{}
	have := map[string]bool{}
	for _, r := range rides {
		c := rideCtx{Series: se, Direction: "outbound"}
		if r.SlotID != nil {
			c.Direction = dirOf[*r.SlotID]
			have[r.SlotID.String()+scheduling.FormatDate(r.LocalDate)] = true
		}
		mark := r.RiderPaidMark
		if mark == nil {
			mark = r.DriverPaidMark
		}
		id := r.ID
		sr := ScheduleRide{ID: &id, Direction: c.Direction, PickupAt: r.PickupAt, LocalPickupTime: s.localClock(r.PickupAt, se.TimeZone),
			Status: r.Status, StateLabel: stateLabel(r, c), SkipReason: r.SkipReason, RiderChanged: r.RiderChanged, Driver: driver(r.DriverID),
			PaidMark: mark, PaymentStatus: lifecycle.PaymentStatus(deref(r.RiderPaidMark), deref(r.DriverPaidMark)), Fare: r.Fare,
			CutoffAt: scheduling.ChangeCutoffAt(r.PickupAt, r.PickupAt)}
		sr.CanChange = (changeable(r.Status) || r.Status == lifecycle.Skipped) && scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt)
		k := scheduling.FormatDate(r.LocalDate)
		byDate[k] = append(byDate[k], sr)
		switch r.Status {
		case lifecycle.Completed:
			out.Summary.RidesTaken++
		case lifecycle.Skipped:
			out.Summary.RidesSkipped++
		}
		if r.Status != lifecycle.Cancelled && !(r.Status == lifecycle.Skipped) {
			out.Summary.RidesTotal++
		}
		if r.RiderPaidMark != nil || (r.DriverPaidMark != nil && *r.DriverPaidMark != "not_paid") {
			out.Summary.PaidAmount += r.Fare
		}
	}
	// Dates not generated yet, from the slots.
	if se.Status == "active" || se.Status == "paused" {
		from := first
		if today.After(from) {
			from = today
		}
		if se.StartDate.After(from) {
			from = se.StartDate
		}
		for _, sl := range slots {
			if !sl.Active {
				continue
			}
			for _, date := range scheduling.RideDates(sl.Weekday, from, last) {
				k := scheduling.FormatDate(date)
				if have[sl.ID.String()+k] {
					continue
				}
				p := scheduling.LocalInstant(date, sl.Pickup, loc)
				if !p.After(now) {
					continue
				}
				status, lbl := "scheduled", "Booked"
				var reason *string
				if inAnyPause(pauses, date) {
					status, lbl, reason = lifecycle.Skipped, "Paused", ptr("pause")
				}
				byDate[k] = append(byDate[k], ScheduleRide{Direction: sl.Direction, PickupAt: p, LocalPickupTime: scheduling.FormatClock(sl.Pickup),
					Status: status, StateLabel: lbl, SkipReason: reason, Driver: driver(sl.DriverID), PaymentStatus: "unmarked",
					Fare: se.SuggestedFare, CanChange: scheduling.ChangeAllowed(now, p, p), CutoffAt: scheduling.ChangeCutoffAt(p, p)})
			}
		}
	}
	for d := first; !d.After(last); d = scheduling.AddDays(d, 1) {
		k := scheduling.FormatDate(d)
		list, ok := byDate[k]
		if !ok {
			continue
		}
		slicesSortRides(list)
		out.Days = append(out.Days, ScheduleDay{Date: k, Day: scheduling.WeekdayName(scheduling.ISOWeekday(d)), Paused: inAnyPause(pauses, d), Rides: list})
	}
	return out, nil
}

func slicesSortRides(list []ScheduleRide) {
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && list[j].PickupAt.Before(list[j-1].PickupAt); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
}
