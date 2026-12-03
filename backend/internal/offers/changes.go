package offers

// R3, the rider's changes to one ride: skip (and undo), and a new time for
// one date. Each is one transaction: the driver row(s) first, then the
// ride; the cutoff (1 hour before the earlier of the old and the new
// pickup) and the fit check run under the locks; the update is conditional
// on the status and version. A change that no longer fits the driver needs
// the rider's confirmation, and then the ride goes to a one-ride offer;
// later dates stay with the regular driver.

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
	"commute-backend/internal/travel"
)

// errRetry restarts a transaction whose driver changed between the read and
// the lock (read it, lock it, check it hasn't changed).
var errRetry = errors.New("the driver changed; start again")

const maxRetries = 5

// retryTx runs [f] in a transaction, again when it returns errRetry.
func (s *Service) retryTx(ctx context.Context, f func(tx pgx.Tx) error) error {
	var err error
	for i := 0; i < maxRetries; i++ {
		err = pgx.BeginFunc(ctx, s.DB, f)
		if !errors.Is(err, errRetry) {
			return err
		}
	}
	return errf(409, "wrong_status", "This ride just changed. Try again.")
}

// lockDrivers locks driver rows in id order (nil and repeated ids skipped).
func lockDrivers(ctx context.Context, tx pgx.Tx, ids []uuid.UUID) (map[uuid.UUID]driverRow, error) {
	ids = sortedIDs(ids)
	out := map[uuid.UUID]driverRow{}
	for _, id := range ids {
		d, err := lockDriver(ctx, tx, id)
		if err != nil {
			return nil, err
		}
		out[id] = d
	}
	return out, nil
}

func sortedIDs(ids []uuid.UUID) []uuid.UUID {
	var out []uuid.UUID
	for _, id := range ids {
		if id != uuid.Nil && !slices.Contains(out, id) {
			out = append(out, id)
		}
	}
	slices.SortFunc(out, func(a, b uuid.UUID) int { return strings.Compare(a.String(), b.String()) })
	return out
}

func subset(ids []uuid.UUID, locked map[uuid.UUID]driverRow) bool {
	for _, id := range ids {
		if id == uuid.Nil {
			continue
		}
		if _, ok := locked[id]; !ok {
			return false
		}
	}
	return true
}

func idOrNil(p *uuid.UUID) uuid.UUID {
	if p == nil {
		return uuid.Nil
	}
	return *p
}

// ---------------------------------------------------------------- wording

// dayDate is "Wed 18 Nov".
func dayDate(d time.Time) string { return d.Format("Mon 2 Jan") }

// weekdayWord is "Wednesday" for ISO weekday 3.
func weekdayWord(w int) string {
	if w == 7 {
		return time.Sunday.String()
	}
	return time.Weekday(w).String()
}

func (s *Service) seriesRiderFirst(ctx context.Context, q querier, riderID uuid.UUID) string {
	var name string
	if err := q.QueryRow(ctx, "select coalesce(name, '') from riders where user_id = $1", riderID).Scan(&name); err != nil {
		return "Your rider"
	}
	return label(FirstName(name), "Your rider")
}

// ---------------------------------------------------------------- fit

// FitView is the fit check's answer as the apps see it.
type FitView struct {
	Fits   bool     `json:"fits"`
	Reason *string  `json:"reason"`
	Driver *FitWho  `json:"driver"`
	Detail string   `json:"message"`
	Clash  *FitWhat `json:"clash,omitempty"`
}

// FitWho is the driver the fit check was run for.
type FitWho struct {
	ID        uuid.UUID `json:"id"`
	Name      string    `json:"name"`
	FirstName string    `json:"first_name"`
}

// FitWhat is the trip in the way.
type FitWhat struct {
	Label    string    `json:"label"`
	PickupAt time.Time `json:"pickup_at"`
	DropAt   time.Time `json:"drop_at"`
}

// zeroSafe is the travel time between two points, 0 when either is unknown
// (a ride without a series, e.g. a cover ride entered by hand).
func zeroSafe(speed float64) scheduling.TravelFunc {
	return func(a, b travel.Point) int {
		if (a.Lat == 0 && a.Lng == 0) || (b.Lat == 0 && b.Lng == 0) {
			return 0
		}
		return travel.MinutesBetween(a, b, speed)
	}
}

// fitRide is the fit check for one ride of [d]'s at [pickup]: day off,
// and the rides and regular slots before and after it (the ride itself
// left out).
func (s *Service) fitRide(ctx context.Context, tx pgx.Tx, d driverRow, r rideRow, c rideCtx, pickup time.Time) (scheduling.FitResult, error) {
	drop := pickup.Add(time.Duration(c.Series.TravelMinutes) * time.Minute)
	cand := scheduling.Trip{Pickup: pickup, Drop: drop, From: c.From.point(), To: c.To.point(), Label: "ride " + r.ID.String()}
	others, err := s.driverTripsExcept(ctx, tx, d.ID, tripExcept{Rides: []uuid.UUID{r.ID}}, pickup.Add(-24*time.Hour), pickup.Add(24*time.Hour))
	if err != nil {
		return scheduling.FitResult{}, err
	}
	speed, err := s.speed(ctx, tx, d.VehicleType)
	if err != nil {
		return scheduling.FitResult{}, err
	}
	date := scheduling.DateOf(pickup, s.loc(c.Series.TimeZone))
	leave, err := leaveDays(ctx, tx, d.ID, date, date)
	if err != nil {
		return scheduling.FitResult{}, err
	}
	return scheduling.Fit(scheduling.FitInput{Ride: cand, Date: date, DayOff: d.DayOff, Leave: leave, Others: others, Travel: zeroSafe(speed)}), nil
}

func fitView(res scheduling.FitResult, d *driverRow, what, when string) FitView {
	v := FitView{Fits: res.Fits}
	if d != nil {
		v.Driver = &FitWho{ID: d.ID, Name: d.Name, FirstName: FirstName(d.Name)}
	}
	name := "Your driver"
	if d != nil {
		name = label(FirstName(d.Name), name)
	}
	if res.Fits {
		v.Detail = fmt.Sprintf("%s can still drive you. We'll let him know.", name)
		return v
	}
	reason := res.Reason
	if reason == "" {
		reason = scheduling.FitNoDriver
	}
	v.Reason = &reason
	if d == nil {
		v.Detail = fmt.Sprintf("We'll find a driver for %s.", what)
	} else {
		v.Detail = fmt.Sprintf("%s can't make %s on %s. We'll find another driver for that ride. %s stays your driver on other days.",
			name, when, what, name)
	}
	if res.Clash != nil {
		v.Clash = &FitWhat{Label: res.Clash.Label, PickupAt: res.Clash.Pickup, DropAt: res.Clash.Drop}
	}
	return v
}

// ---------------------------------------------------------------- offers

// liveSlotOffer tells whether a slot offer is open or closing for the slot.
func liveSlotOffer(ctx context.Context, q querier, slotID uuid.UUID) (bool, error) {
	var n int
	err := q.QueryRow(ctx, `select count(*) from offers where kind = 'slot' and slot_id = $1 and status in ('open', 'closing')`, slotID).Scan(&n)
	return n > 0, err
}

func liveRideOffer(ctx context.Context, q querier, rideID uuid.UUID) (bool, error) {
	var n int
	err := q.QueryRow(ctx, `select count(*) from offers where kind = 'ride' and ride_id = $1 and status in ('open', 'closing')`, rideID).Scan(&n)
	return n > 0, err
}

// cancelRideOffers closes a ride's live one-ride offers as cancelled and
// tells the drivers who were interested.
func (s *Service) cancelRideOffers(ctx context.Context, tx pgx.Tx, r rideRow, now time.Time) error {
	rows, err := tx.Query(ctx, `update offers set status = 'closed', outcome = 'cancelled', closed_at = $2
		where ride_id = $1 and kind = 'ride' and status in ('open', 'closing') returning id`, r.ID, now)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := event(ctx, tx, now, nil, "offer", id, "offer.closed", map[string]any{"outcome": "cancelled", "ride_id": r.ID}); err != nil {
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
			if err := s.push(ctx, tx, now, d, "offer_withdrawn", "Request withdrawn", "The rider no longer needs this ride.", data); err != nil {
				return err
			}
		}
	}
	return nil
}

// reoffer puts a needs_driver ride (locked) up for a one-ride offer, unless
// a slot offer is looking for its slot's regular driver (its pick takes it)
// or the ride already has a live offer. The rider is told.
func (s *Service) reoffer(ctx context.Context, tx pgx.Tx, r rideRow, c rideCtx, now time.Time, tellRider bool) error {
	if tellRider {
		if err := s.push(ctx, tx, now, r.RiderID, "ride_finding_driver", "Finding a driver",
			fmt.Sprintf("We're finding a driver for %s at %s.", dayDate(r.LocalDate), s.localClock(r.PickupAt, c.Series.TimeZone)),
			rideData(r)); err != nil {
			return err
		}
	}
	if r.SlotID != nil {
		live, err := liveSlotOffer(ctx, tx, *r.SlotID)
		if err != nil || live {
			return err
		}
	}
	live, err := liveRideOffer(ctx, tx, r.ID)
	if err != nil || live {
		return err
	}
	return s.openRideOffer(ctx, tx, r, c, 1, now)
}

// slotOf reads a ride's slot (nil for a ride without one).
func slotOf(ctx context.Context, q querier, r rideRow) (*slotRow, error) {
	if r.SlotID == nil {
		return nil, nil
	}
	rows, err := q.Query(ctx, "select "+slotCols+" from series_slots where id = $1", *r.SlotID)
	if err != nil {
		return nil, err
	}
	list, err := pgx.CollectRows(rows, scanSlot)
	if err != nil || len(list) == 0 {
		return nil, err
	}
	return &list[0], nil
}

// ---------------------------------------------------------------- times

// TimeSpec is a new time as the rider gave it: "HH:MM" (or an RFC 3339
// instant), a pickup time or (Timing arrive_by) an arrival time. With no
// Timing, the slot's own timing decides.
type TimeSpec struct {
	Time   string
	Timing string
}

// resolvePickup turns a TimeSpec into the local pickup minute for a slot
// with [slotTiming]: arrive-by is arrival − trip − 10 minutes, rounded down
// to 5. arrive is the arrival minute when the time was an arrival.
func (s *Service) resolvePickup(spec TimeSpec, slotTiming string, travelMinutes int, tz string) (pickup int, arrive *int, err error) {
	raw := strings.TrimSpace(spec.Time)
	if raw == "" {
		return 0, nil, errf(422, "bad_time", "Choose a new time.")
	}
	var m int
	if t, perr := time.Parse(time.RFC3339, raw); perr == nil {
		l := t.In(s.loc(tz))
		m = l.Hour()*60 + l.Minute()
	} else if m, err = scheduling.ParseClock(raw); err != nil {
		return 0, nil, errf(422, "bad_time", "%q is not a time (HH:MM).", raw)
	}
	timing := strings.ToLower(strings.TrimSpace(spec.Timing))
	switch timing {
	case "", "pickup_at", "arrive_by":
	case "pickup", "pick_up":
		timing = "pickup_at"
	case "arrival", "arrive":
		timing = "arrive_by"
	default:
		return 0, nil, errf(422, "bad_time", "timing is pickup_at or arrive_by.")
	}
	if timing == "" {
		timing = slotTiming
	}
	if timing == "arrive_by" {
		p, ok := scheduling.PickupForArrival(m, travelMinutes)
		if !ok {
			return 0, nil, errf(422, "bad_time", "That arrival is too early for a %d-minute trip.", travelMinutes)
		}
		return p, &m, nil
	}
	return m, nil, nil
}

// tooClose is 409 too_close_to_pickup listing the rides.
func tooClose(ids []uuid.UUID, cutoff time.Time) *Error {
	list := make([]string, len(ids))
	for i, id := range ids {
		list[i] = id.String()
	}
	return &Error{Status: 409, Code: "too_close_to_pickup", Message: "Too close to pickup. Changes are allowed until 1 hour before pickup.",
		Extra: map[string]any{"ride_ids": list, "cutoff_at": cutoff}}
}

func needsConfirmation(msg string, preview any) *Error {
	return &Error{Status: 409, Code: "needs_confirmation", Message: msg, Extra: map[string]any{"preview": preview}}
}

func changeable(status string) bool {
	return status == lifecycle.Assigned || status == lifecycle.NeedsDriver
}

// ---------------------------------------------------------------- skip

// Skip is rides.skip: the rider's rides (one date) → skipped, skip_reason
// rider, rider_changed, the driver let go and told. Each ride must be
// assigned or needs_driver (409 wrong_status) and more than 1 hour away
// (409 too_close_to_pickup, listing which); nothing changes then. Optional
// [version] (one ride) makes the update conditional on it.
func (s *Service) Skip(ctx context.Context, riderID uuid.UUID, rideIDs []uuid.UUID, version *int) ([]RideView, error) {
	rideIDs = sortedIDs(rideIDs)
	if len(rideIDs) == 0 {
		return nil, errf(400, "invalid_request", "ride_ids is required")
	}
	now := s.Clock.Now()
	var views []RideView
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		var drivers []uuid.UUID
		for _, id := range rideIDs {
			r, err := s.riderRide(ctx, tx, riderID, id, false)
			if err != nil {
				return err
			}
			drivers = append(drivers, idOrNil(r.DriverID))
		}
		locked, err := lockDrivers(ctx, tx, drivers)
		if err != nil {
			return err
		}
		var rides []rideRow
		var close []uuid.UUID
		var cutoff time.Time
		for _, id := range rideIDs {
			r, err := lockRide(ctx, tx, id)
			if err != nil {
				return err
			}
			if !subset([]uuid.UUID{idOrNil(r.DriverID)}, locked) {
				return errRetry
			}
			if !changeable(r.Status) {
				return wrongStatus(r)
			}
			if version != nil && len(rideIDs) == 1 && *version != r.Version {
				return errf(409, "wrong_status", "This ride just changed. Try again.")
			}
			if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
				close = append(close, r.ID)
				cutoff = scheduling.ChangeCutoffAt(r.PickupAt, r.PickupAt)
			}
			rides = append(rides, r)
		}
		if len(close) > 0 {
			return tooClose(close, cutoff)
		}
		for _, r := range rides {
			tag, err := tx.Exec(ctx, `update rides set status = 'skipped', skip_reason = 'rider', rider_changed = true, driver_id = null,
					previous_driver_id = coalesce($3, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $4
				where id = $1 and status in ('assigned', 'needs_driver') and version = $2`, r.ID, r.Version, r.DriverID, now)
			if err != nil {
				return err
			}
			if tag.RowsAffected() == 0 {
				return wrongStatus(r)
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.skipped", lifecycle.Skipped,
				map[string]any{"skip_reason": "rider", "driver_id": r.DriverID}); err != nil {
				return err
			}
			if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
				return err
			}
			c, err := s.rideContext(ctx, tx, r)
			if err != nil {
				return err
			}
			if r.DriverID != nil {
				if err := s.push(ctx, tx, now, *r.DriverID, "ride_skipped", "Ride skipped",
					fmt.Sprintf("%s skipped %s, %s.", c.riderFirst(), dayDate(r.LocalDate), s.localClock(r.PickupAt, c.Series.TimeZone)),
					rideData(r)); err != nil {
					return err
				}
			}
		}
		views = views[:0]
		for _, r := range rides {
			r, err := readRide(ctx, tx, r.ID)
			if err != nil {
				return err
			}
			v, err := s.rideView(ctx, tx, r, true)
			if err != nil {
				return err
			}
			views = append(views, v)
		}
		return nil
	})
	if err != nil {
		if len(rideIDs) == 1 {
			return nil, s.withRideState(ctx, err, rideIDs[0], true)
		}
		return nil, s.withRidesState(ctx, err, rideIDs)
	}
	return views, nil
}

// withRidesState fills a 4xx's state with the rides as they are now.
func (s *Service) withRidesState(ctx context.Context, err error, ids []uuid.UUID) error {
	e, ok := err.(*Error)
	if !ok || e.State != nil || e.Status == 404 || e.Status == 403 {
		return err
	}
	var list []RideView
	for _, id := range ids {
		if r, rerr := readRide(ctx, s.DB, id); rerr == nil {
			if v, verr := s.rideView(ctx, s.DB, r, true); verr == nil {
				list = append(list, v)
			}
		}
	}
	e.State = map[string]any{"rides": list}
	return e
}

// ---------------------------------------------------------------- undo skip

// UnskipPreview is rides.unskip.preview.
type UnskipPreview struct {
	RideID          uuid.UUID `json:"ride_id"`
	LocalDate       string    `json:"local_date"`
	PickupAt        time.Time `json:"pickup_at"`
	LocalPickupTime string    `json:"local_pickup_time"`
	CutoffAt        time.Time `json:"cutoff_at"`
	FitView
	NeedsConfirmation bool `json:"needs_confirmation"`
}

// unskipPlan works out an undo under the locks.
type unskipPlan struct {
	ride   rideRow
	c      rideCtx
	driver *driverRow
	fit    scheduling.FitResult
	view   UnskipPreview
}

func (s *Service) planUnskip(ctx context.Context, tx pgx.Tx, riderID, rideID uuid.UUID, now time.Time) (unskipPlan, error) {
	var p unskipPlan
	r, err := s.riderRide(ctx, tx, riderID, rideID, false)
	if err != nil {
		return p, err
	}
	sl, err := slotOf(ctx, tx, r)
	if err != nil {
		return p, err
	}
	var want uuid.UUID
	if sl != nil {
		want = idOrNil(sl.DriverID)
	}
	locked, err := lockDrivers(ctx, tx, []uuid.UUID{want, idOrNil(r.DriverID)})
	if err != nil {
		return p, err
	}
	r, err = lockRide(ctx, tx, rideID)
	if err != nil {
		return p, err
	}
	if sl, err = slotOf(ctx, tx, r); err != nil {
		return p, err
	}
	if sl != nil && idOrNil(sl.DriverID) != want || !subset([]uuid.UUID{idOrNil(r.DriverID)}, locked) {
		return p, errRetry
	}
	if r.Status != lifecycle.Skipped || deref(r.SkipReason) != "rider" {
		return p, errf(409, "not_rider_skipped", "Only a ride you skipped can be undone. Paused rides come back when the pause ends.")
	}
	if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
		return p, tooClose([]uuid.UUID{r.ID}, scheduling.ChangeCutoffAt(r.PickupAt, r.PickupAt))
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return p, err
	}
	p.ride, p.c = r, c
	p.fit = scheduling.FitResult{Reason: scheduling.FitNoDriver}
	if want != uuid.Nil {
		d := locked[want]
		p.driver = &d
		if p.fit, err = s.fitRide(ctx, tx, d, r, c, r.PickupAt); err != nil {
			return p, err
		}
	}
	at := s.localClock(r.PickupAt, c.Series.TimeZone)
	p.view = UnskipPreview{RideID: r.ID, LocalDate: scheduling.FormatDate(r.LocalDate), PickupAt: r.PickupAt, LocalPickupTime: at,
		CutoffAt: scheduling.ChangeCutoffAt(r.PickupAt, r.PickupAt), FitView: fitView(p.fit, p.driver, dayDate(r.LocalDate), at)}
	p.view.NeedsConfirmation = !p.fit.Fits && p.driver != nil
	return p, nil
}

// UnskipPreviewFor is rides.unskip.preview: does the regular driver still fit?
func (s *Service) UnskipPreviewFor(ctx context.Context, riderID, rideID uuid.UUID) (UnskipPreview, error) {
	now := s.Clock.Now()
	var v UnskipPreview
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		p, err := s.planUnskip(ctx, tx, riderID, rideID, now)
		v = p.view
		return err
	})
	return v, s.withRideState(ctx, err, rideID, true)
}

// Unskip is rides.unskip: the skipped ride comes back with its slot's
// driver when it fits; otherwise (with confirm) it needs a driver and a
// one-ride offer starts.
func (s *Service) Unskip(ctx context.Context, riderID, rideID uuid.UUID, confirm bool) (RideView, error) {
	now := s.Clock.Now()
	var v RideView
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		p, err := s.planUnskip(ctx, tx, riderID, rideID, now)
		if err != nil {
			return err
		}
		r, c := p.ride, p.c
		slotTime, err := s.slotInstant(ctx, tx, r, c)
		if err != nil {
			return err
		}
		changed := !slotTime.Equal(r.PickupAt)
		at := s.localClock(r.PickupAt, c.Series.TimeZone)
		if p.fit.Fits && p.driver != nil {
			ok, err := s.tryUpdate(ctx, tx, `update rides set status = 'assigned', driver_id = $2, skip_reason = null, rider_changed = $3,
					reminder_sent_at = null, version = version + 1, updated_at = $4
				where id = $1 and status = 'skipped'`, r.ID, p.driver.ID, changed, now)
			if err != nil {
				return err
			}
			if ok {
				if err := rideEvent(ctx, tx, now, &riderID, r, "ride.unskipped", lifecycle.Assigned, map[string]any{"driver_id": p.driver.ID}); err != nil {
					return err
				}
				if err := s.push(ctx, tx, now, p.driver.ID, "ride_unskipped", "Ride back on",
					fmt.Sprintf("%s is riding again on %s, %s.", c.riderFirst(), dayDate(r.LocalDate), at), rideData(r)); err != nil {
					return err
				}
				return s.readRiderView(ctx, tx, r.ID, &v)
			}
			p.fit = scheduling.FitResult{Reason: scheduling.FitNext}
			p.view.FitView = fitView(p.fit, p.driver, dayDate(r.LocalDate), at)
			p.view.NeedsConfirmation = true
		}
		if p.driver != nil && !confirm {
			return needsConfirmation(p.view.Detail, p.view)
		}
		var prev *uuid.UUID
		if p.driver != nil {
			prev = &p.driver.ID
		}
		if _, err := tx.Exec(ctx, `update rides set status = 'needs_driver', driver_id = null, skip_reason = null, rider_changed = $2,
				previous_driver_id = coalesce($3, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $4
			where id = $1 and status = 'skipped'`, r.ID, changed, prev, now); err != nil {
			return err
		}
		if err := rideEvent(ctx, tx, now, &riderID, r, "ride.unskipped", lifecycle.NeedsDriver,
			map[string]any{"fits": false, "reason": p.fit.Reason, "slot_driver_id": prev}); err != nil {
			return err
		}
		r, err = lockRide(ctx, tx, r.ID)
		if err != nil {
			return err
		}
		if err := s.reoffer(ctx, tx, r, c, now, true); err != nil {
			return err
		}
		return s.readRiderView(ctx, tx, r.ID, &v)
	})
	return v, s.withRideState(ctx, err, rideID, true)
}

func (s *Service) readRiderView(ctx context.Context, q querier, id uuid.UUID, v *RideView) error {
	r, err := readRide(ctx, q, id)
	if err != nil {
		return err
	}
	*v, err = s.rideView(ctx, q, r, true)
	return err
}

// slotInstant is the ride's date at its slot's time (the ride's own time
// when it has no slot).
func (s *Service) slotInstant(ctx context.Context, q querier, r rideRow, c rideCtx) (time.Time, error) {
	sl, err := slotOf(ctx, q, r)
	if err != nil || sl == nil {
		return r.PickupAt, err
	}
	return scheduling.LocalInstant(r.LocalDate, sl.Pickup, s.loc(c.Series.TimeZone)), nil
}

// tryUpdate runs an update in a savepoint: false when the overlap
// constraint refuses it (the clash check's backstop).
func (s *Service) tryUpdate(ctx context.Context, tx pgx.Tx, sql string, args ...any) (bool, error) {
	sp, err := tx.Begin(ctx)
	if err != nil {
		return false, err
	}
	_, err = sp.Exec(ctx, sql, args...)
	if isExclusionViolation(err) {
		sp.Rollback(ctx)
		s.log().Warn("overlap constraint refused a change", "sql", strings.Fields(sql)[0:3])
		return false, nil
	}
	if err != nil {
		sp.Rollback(ctx)
		return false, err
	}
	return true, sp.Commit(ctx)
}

// ---------------------------------------------------------------- one date, new time

// ChangePreview is ride.change_time.preview.
type ChangePreview struct {
	RideID          uuid.UUID `json:"ride_id"`
	LocalDate       string    `json:"local_date"`
	OldPickupAt     time.Time `json:"old_pickup_at"`
	NewPickupAt     time.Time `json:"new_pickup_at"`
	PickupAt        time.Time `json:"pickup_at"`
	LocalPickupTime string    `json:"local_pickup_time"`
	NewPickupTime   string    `json:"new_pickup_time"`
	ArriveByTime    *string   `json:"arrive_by_time"`
	CutoffAt        time.Time `json:"cutoff_at"`
	FitView
	NeedsConfirmation bool `json:"needs_confirmation"`
}

type changePlan struct {
	ride   rideRow
	c      rideCtx
	driver *driverRow
	pickup time.Time
	fit    scheduling.FitResult
	view   ChangePreview
}

func (s *Service) planChange(ctx context.Context, tx pgx.Tx, riderID, rideID uuid.UUID, spec TimeSpec, now time.Time) (changePlan, error) {
	var p changePlan
	r, err := s.riderRide(ctx, tx, riderID, rideID, false)
	if err != nil {
		return p, err
	}
	locked, err := lockDrivers(ctx, tx, []uuid.UUID{idOrNil(r.DriverID)})
	if err != nil {
		return p, err
	}
	r, err = lockRide(ctx, tx, rideID)
	if err != nil {
		return p, err
	}
	if !subset([]uuid.UUID{idOrNil(r.DriverID)}, locked) {
		return p, errRetry
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return p, err
	}
	timing := "pickup_at"
	if sl, err := slotOf(ctx, tx, r); err != nil {
		return p, err
	} else if sl != nil {
		timing = sl.Timing
	}
	minute, arrive, err := s.resolvePickup(spec, timing, c.Series.TravelMinutes, c.Series.TimeZone)
	if err != nil {
		return p, err
	}
	if !changeable(r.Status) {
		return p, wrongStatus(r)
	}
	pickup := scheduling.LocalInstant(r.LocalDate, minute, s.loc(c.Series.TimeZone))
	if !scheduling.ChangeAllowed(now, r.PickupAt, pickup) {
		return p, tooClose([]uuid.UUID{r.ID}, scheduling.ChangeCutoffAt(r.PickupAt, pickup))
	}
	p.ride, p.c, p.pickup = r, c, pickup
	p.fit = scheduling.FitResult{Reason: scheduling.FitNoDriver}
	if r.DriverID != nil {
		d := locked[*r.DriverID]
		p.driver = &d
		if p.fit, err = s.fitRide(ctx, tx, d, r, c, pickup); err != nil {
			return p, err
		}
	}
	at := scheduling.FormatClock(minute)
	p.view = ChangePreview{RideID: r.ID, LocalDate: scheduling.FormatDate(r.LocalDate), OldPickupAt: r.PickupAt, NewPickupAt: pickup,
		PickupAt: pickup, LocalPickupTime: at, NewPickupTime: at, CutoffAt: scheduling.ChangeCutoffAt(r.PickupAt, pickup),
		FitView: fitView(p.fit, p.driver, dayDate(r.LocalDate), at)}
	if arrive != nil {
		p.view.ArriveByTime = ptr(scheduling.FormatClock(*arrive))
	}
	p.view.NeedsConfirmation = !p.fit.Fits && p.driver != nil
	return p, nil
}

// ChangeTimePreview is ride.change_time.preview: the new pickup and whether
// the ride's driver can still do it. Nothing is saved.
func (s *Service) ChangeTimePreview(ctx context.Context, riderID, rideID uuid.UUID, spec TimeSpec) (ChangePreview, error) {
	now := s.Clock.Now()
	var v ChangePreview
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		p, err := s.planChange(ctx, tx, riderID, rideID, spec, now)
		v = p.view
		return err
	})
	return v, s.withRideState(ctx, err, rideID, true)
}

// ChangeTime is ride.change_time: one date moves to a new time and is
// marked rider_changed (slot rebuilds leave it alone). Fits: the driver is
// told. Doesn't fit (confirmed): the ride loses its driver, needs a driver
// and a one-ride offer starts; the driver keeps their other rides.
func (s *Service) ChangeTime(ctx context.Context, riderID, rideID uuid.UUID, spec TimeSpec, confirm bool) (RideView, error) {
	now := s.Clock.Now()
	var v RideView
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		p, err := s.planChange(ctx, tx, riderID, rideID, spec, now)
		if err != nil {
			return err
		}
		r, c := p.ride, p.c
		drop := p.pickup.Add(time.Duration(c.Series.TravelMinutes) * time.Minute)
		at := s.localClock(p.pickup, c.Series.TimeZone)
		data := map[string]any{"old_pickup_at": r.PickupAt, "new_pickup_at": p.pickup}
		if r.PickupAt.Equal(p.pickup) {
			return s.readRiderView(ctx, tx, r.ID, &v)
		}
		if p.fit.Fits && p.driver != nil {
			ok, err := s.tryUpdate(ctx, tx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, rider_changed = true,
					reminder_sent_at = null, version = version + 1, updated_at = $5
				where id = $1 and status in ('assigned', 'needs_driver') and version = $6`,
				r.ID, p.pickup, drop, drop.Add(scheduling.Buffer), now, r.Version)
			if err != nil {
				return err
			}
			if ok {
				data["driver_id"] = p.driver.ID
				if err := rideEvent(ctx, tx, now, &riderID, r, "ride.time_changed", r.Status, data); err != nil {
					return err
				}
				if err := s.push(ctx, tx, now, p.driver.ID, "ride_time_changed", "Ride time changed",
					fmt.Sprintf("%s moved %s to %s.", c.riderFirst(), dayDate(r.LocalDate), at), rideData(r)); err != nil {
					return err
				}
				return s.readRiderView(ctx, tx, r.ID, &v)
			}
			p.fit = scheduling.FitResult{Reason: scheduling.FitNext}
			p.view.FitView = fitView(p.fit, p.driver, dayDate(r.LocalDate), at)
			p.view.NeedsConfirmation = true
		}
		if p.driver != nil && !confirm {
			return needsConfirmation(p.view.Detail, p.view)
		}
		tag, err := tx.Exec(ctx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, rider_changed = true,
				status = 'needs_driver', driver_id = null, previous_driver_id = coalesce($5, previous_driver_id),
				reminder_sent_at = null, version = version + 1, updated_at = $6
			where id = $1 and status in ('assigned', 'needs_driver') and version = $7`,
			r.ID, p.pickup, drop, drop.Add(scheduling.Buffer), r.DriverID, now, r.Version)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return wrongStatus(r)
		}
		data["driver_id"], data["fits"], data["reason"] = r.DriverID, false, p.fit.Reason
		if err := rideEvent(ctx, tx, now, &riderID, r, "ride.time_changed", lifecycle.NeedsDriver, data); err != nil {
			return err
		}
		if p.driver != nil {
			if err := s.push(ctx, tx, now, p.driver.ID, "ride_taken_away", "Ride moved",
				fmt.Sprintf("%s's %s ride moved to %s, which doesn't fit your day, so it goes to another driver. Your other rides with %s stay.",
					c.riderFirst(), dayDate(r.LocalDate), at, c.riderFirst()), rideData(r)); err != nil {
				return err
			}
		}
		// The old round (at the old time) closes; a fresh one opens at the new time.
		if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
			return err
		}
		r, err = lockRide(ctx, tx, r.ID)
		if err != nil {
			return err
		}
		if err := s.reoffer(ctx, tx, r, c, now, true); err != nil {
			return err
		}
		return s.readRiderView(ctx, tx, r.ID, &v)
	})
	return v, s.withRideState(ctx, err, rideID, true)
}
