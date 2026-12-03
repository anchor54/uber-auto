package offers

// R3, a weekday's new time for good (slots.change_time) and the slot offer
// that finds a weekday its own regular driver when the old one can't make
// the new time. Only that weekday's series_slots row (one direction)
// changes; its future rides that aren't rider_changed and are still before
// the cutoff move with it. Other weekdays keep their driver.

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

// SlotsChange is a slots.change_time request.
type SlotsChange struct {
	Weekdays  []int
	Direction string
	Time      TimeSpec
	Confirm   bool
}

// WeekdayResult is one weekday's line in slots.change_time(.preview).
type WeekdayResult struct {
	Weekday         int       `json:"weekday"`
	Day             string    `json:"day"`
	Direction       string    `json:"direction"`
	SlotID          uuid.UUID `json:"slot_id"`
	OldPickupTime   string    `json:"old_pickup_time"`
	LocalPickupTime string    `json:"local_pickup_time"`
	NewPickupTime   string    `json:"new_pickup_time"`
	ArriveByTime    *string   `json:"arrive_by_time"`
	FirstDate       *string   `json:"first_date"`
	FitView
	NeedsConfirmation bool `json:"needs_confirmation"`
	// After the change: what happened ("moved", "offered", "unchanged"),
	// the rides moved and those now waiting for a driver, and the slot.
	Outcome      string    `json:"outcome,omitempty"`
	RidesMoved   int       `json:"rides_moved"`
	RidesWaiting int       `json:"rides_waiting"`
	Slot         *SlotView `json:"slot,omitempty"`
}

// SlotsResult is slots.change_time(.preview)'s answer.
type SlotsResult struct {
	SeriesID uuid.UUID       `json:"series_id"`
	Weekdays []WeekdayResult `json:"weekdays"`
	Series   *SeriesView     `json:"series,omitempty"`
}

// slotPlan is one weekday worked out under the locks.
type slotPlan struct {
	slot   slotRow
	driver *driverRow
	minute int
	arrive *int
	movers []rideRow // rides that move to the new time
	fit    scheduling.FitResult
	result WeekdayResult
}

func normDirection(d string) (string, error) {
	switch d {
	case "", "outbound", "morning":
		return "outbound", nil
	case "return", "evening":
		return "return", nil
	}
	return "", errf(422, "bad_direction", "direction is outbound or return")
}

// planSlots locks the slots' drivers (in id order), then the series, and
// works out every weekday. Returns errRetry when a slot's driver changed
// in between.
func (s *Service) planSlots(ctx context.Context, tx pgx.Tx, riderID, seriesID uuid.UUID, req SlotsChange, now time.Time) (seriesRow, []slotPlan, error) {
	if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
		return seriesRow{}, nil, err
	}
	dir, err := normDirection(req.Direction)
	if err != nil {
		return seriesRow{}, nil, err
	}
	if len(req.Weekdays) == 0 {
		return seriesRow{}, nil, errf(422, "bad_weekday", "Choose at least one weekday.")
	}
	weekdays := slices.Clone(req.Weekdays)
	slices.Sort(weekdays)
	weekdays = slices.Compact(weekdays)
	pick := func(q querier) (map[int]slotRow, error) {
		slots, err := readSlots(ctx, q, seriesID)
		if err != nil {
			return nil, err
		}
		out := map[int]slotRow{}
		for _, w := range weekdays {
			found := false
			for _, sl := range slots {
				if sl.Weekday == w && sl.Direction == dir && sl.Active {
					out[w], found = sl, true
				}
			}
			if !found {
				return nil, errf(422, "bad_weekday", "This series has no %s %s ride.", scheduling.WeekdayName(w), dir)
			}
		}
		return out, nil
	}
	before, err := pick(tx)
	if err != nil {
		return seriesRow{}, nil, err
	}
	var ids []uuid.UUID
	for _, sl := range before {
		ids = append(ids, idOrNil(sl.DriverID))
	}
	locked, err := lockDrivers(ctx, tx, ids)
	if err != nil {
		return seriesRow{}, nil, err
	}
	se, err := lockSeries(ctx, tx, seriesID)
	if err != nil {
		return se, nil, err
	}
	slots, err := pick(tx)
	if err != nil {
		return se, nil, err
	}
	for w, sl := range slots {
		if idOrNil(sl.DriverID) != idOrNil(before[w].DriverID) {
			return se, nil, errRetry
		}
	}
	if se.Status != "active" && se.Status != "paused" {
		v, _ := s.seriesView(ctx, tx, seriesID)
		return se, nil, &Error{Status: 409, Code: "wrong_status", Message: "Only an active series can change its times.", State: v}
	}
	loc := s.loc(se.TimeZone)
	today := scheduling.DateOf(now, loc)
	var plans []slotPlan
	for _, w := range weekdays {
		sl := slots[w]
		minute, arrive, err := s.resolvePickup(req.Time, sl.Timing, se.TravelMinutes, se.TimeZone)
		if err != nil {
			return se, nil, err
		}
		p := slotPlan{slot: sl, minute: minute, arrive: arrive}
		if sl.DriverID != nil {
			d := locked[*sl.DriverID]
			p.driver = &d
		}
		// The slot's rides from today: those that move with it.
		rows, err := tx.Query(ctx, "select "+rideCols+" from rides where slot_id = $1 and local_date >= $2 order by local_date for update",
			sl.ID, today)
		if err != nil {
			return se, nil, err
		}
		rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
		if err != nil {
			return se, nil, err
		}
		var first *time.Time
		for _, r := range rides {
			newAt := scheduling.LocalInstant(r.LocalDate, minute, loc)
			if r.RiderChanged || !scheduling.ChangeAllowed(now, r.PickupAt, newAt) {
				continue
			}
			if !changeable(r.Status) && !(r.Status == lifecycle.Skipped && deref(r.SkipReason) == "pause") {
				continue
			}
			p.movers = append(p.movers, r)
			if first == nil || r.LocalDate.Before(*first) {
				d := r.LocalDate
				first = &d
			}
		}
		// The first date affected: the first moving ride, or the first date
		// on that weekday whose cutoff hasn't passed (no ride yet).
		if first == nil {
			for _, d := range scheduling.RideDates(w, today, scheduling.AddDays(today, 7)) {
				oldAt, newAt := scheduling.LocalInstant(d, sl.Pickup, loc), scheduling.LocalInstant(d, minute, loc)
				if scheduling.ChangeAllowed(now, oldAt, newAt) && !d.Before(se.StartDate) {
					d := d
					first = &d
					break
				}
			}
		}
		p.fit = scheduling.FitResult{Reason: scheduling.FitNoDriver}
		if p.driver != nil {
			if p.fit, err = s.fitSlot(ctx, tx, *p.driver, se, sl, minute, p.movers, today); err != nil {
				return se, nil, err
			}
		}
		at := scheduling.FormatClock(minute)
		res := WeekdayResult{Weekday: w, Day: scheduling.WeekdayName(w), Direction: dir, SlotID: sl.ID,
			OldPickupTime: scheduling.FormatClock(sl.Pickup), LocalPickupTime: at, NewPickupTime: at,
			FitView: fitView(p.fit, p.driver, weekdayWord(w)+"s", at)}
		if p.driver != nil && !p.fit.Fits {
			name := label(FirstName(p.driver.Name), "Your driver")
			res.Detail = fmt.Sprintf("%s can't make %s on %ss. We'll find a new regular driver for %ss.", name, at, weekdayWord(w), weekdayWord(w))
		}
		if arrive != nil {
			res.ArriveByTime = ptr(scheduling.FormatClock(*arrive))
		}
		if first != nil {
			res.FirstDate = ptr(scheduling.FormatDate(*first))
		}
		res.NeedsConfirmation = p.driver != nil && !p.fit.Fits
		p.result = res
		plans = append(plans, p)
	}
	return se, plans, nil
}

// fitSlot is the weekday fit check: the driver's day off, and the slot at
// its new time on each date of that weekday in the next 14 days (dates
// whose ride keeps its own time left out) against the driver's other slots
// and rides.
func (s *Service) fitSlot(ctx context.Context, tx pgx.Tx, d driverRow, se seriesRow, sl slotRow, minute int, movers []rideRow, today time.Time) (scheduling.FitResult, error) {
	if d.DayOff != nil && *d.DayOff == sl.Weekday {
		return scheduling.FitResult{Reason: scheduling.FitDayOff}, nil
	}
	loc := s.loc(se.TimeZone)
	// Dates with a ride row that doesn't move keep their time.
	rows, err := tx.Query(ctx, "select local_date from rides where slot_id = $1 and local_date >= $2", sl.ID, today)
	if err != nil {
		return scheduling.FitResult{}, err
	}
	dates, err := pgx.CollectRows(rows, pgx.RowTo[time.Time])
	if err != nil {
		return scheduling.FitResult{}, err
	}
	moving := map[string]bool{}
	var exceptRides []uuid.UUID
	for _, r := range movers {
		moving[scheduling.FormatDate(r.LocalDate)] = true
		exceptRides = append(exceptRides, r.ID)
	}
	hasRow := map[string]bool{}
	for _, d := range dates {
		hasRow[scheduling.FormatDate(d)] = true
	}
	from := today
	if se.StartDate.After(from) {
		from = se.StartDate
	}
	a, b := se.ends(sl.Direction)
	var cands []scheduling.Trip
	for _, date := range scheduling.RideDates(sl.Weekday, from, scheduling.AddDays(today, scheduling.HorizonDays)) {
		key := scheduling.FormatDate(date)
		if hasRow[key] && !moving[key] {
			continue
		}
		p := scheduling.LocalInstant(date, minute, loc)
		if !p.After(s.Clock.Now()) {
			continue
		}
		cands = append(cands, scheduling.Trip{Pickup: p, Drop: p.Add(time.Duration(se.TravelMinutes) * time.Minute), From: a, To: b,
			Label: fmt.Sprintf("%s %s %s", scheduling.WeekdayName(sl.Weekday), key, sl.Direction)})
	}
	if len(cands) == 0 {
		return scheduling.FitResult{Fits: true}, nil
	}
	lo, hi := cands[0].Pickup, cands[len(cands)-1].Pickup
	others, err := s.driverTripsExcept(ctx, tx, d.ID, tripExcept{Slots: []uuid.UUID{sl.ID}, Rides: exceptRides}, lo.Add(-24*time.Hour), hi.Add(24*time.Hour))
	if err != nil {
		return scheduling.FitResult{}, err
	}
	speed, err := s.speed(ctx, tx, d.VehicleType)
	if err != nil {
		return scheduling.FitResult{}, err
	}
	tf := zeroSafe(speed)
	leave, err := leaveDays(ctx, tx, d.ID, scheduling.DateOf(lo, loc), scheduling.DateOf(hi, loc))
	if err != nil {
		return scheduling.FitResult{}, err
	}
	for _, c := range cands {
		res := scheduling.Fit(scheduling.FitInput{Ride: c, Date: scheduling.DateOf(c.Pickup, loc), Leave: leave, Others: others, Travel: tf})
		if !res.Fits {
			return res, nil
		}
	}
	return scheduling.FitResult{Fits: true}, nil
}

// SlotsChangePreview is slots.change_time.preview. Nothing is saved.
func (s *Service) SlotsChangePreview(ctx context.Context, riderID, seriesID uuid.UUID, req SlotsChange) (SlotsResult, error) {
	now := s.Clock.Now()
	out := SlotsResult{SeriesID: seriesID, Weekdays: []WeekdayResult{}}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		_, plans, err := s.planSlots(ctx, tx, riderID, seriesID, req, now)
		if err != nil {
			return err
		}
		out.Weekdays = out.Weekdays[:0]
		for _, p := range plans {
			out.Weekdays = append(out.Weekdays, p.result)
		}
		// A preview changes nothing: roll the locks back.
		return errPreviewDone
	})
	if errors.Is(err, errPreviewDone) {
		err = nil
	}
	return out, err
}

var errPreviewDone = errors.New("preview done")

// ChangeSlots is slots.change_time: each weekday in turn, in one
// transaction (drivers locked in id order first, then the series). When a
// weekday doesn't fit its driver and the rider hasn't confirmed: 409
// needs_confirmation and nothing changes.
func (s *Service) ChangeSlots(ctx context.Context, riderID, seriesID uuid.UUID, req SlotsChange) (SlotsResult, error) {
	now := s.Clock.Now()
	out := SlotsResult{SeriesID: seriesID, Weekdays: []WeekdayResult{}}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		se, plans, err := s.planSlots(ctx, tx, riderID, seriesID, req, now)
		if err != nil {
			return err
		}
		out.Weekdays = out.Weekdays[:0]
		if !req.Confirm {
			var lines []WeekdayResult
			for _, p := range plans {
				lines = append(lines, p.result)
			}
			for _, p := range plans {
				if p.result.NeedsConfirmation {
					return needsConfirmation(p.result.Detail, SlotsResult{SeriesID: seriesID, Weekdays: lines})
				}
			}
		}
		rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
		for _, p := range plans {
			res, err := s.applySlot(ctx, tx, riderID, se, p, rider, now)
			if err != nil {
				return err
			}
			out.Weekdays = append(out.Weekdays, res)
		}
		v, err := s.seriesView(ctx, tx, seriesID)
		if err != nil {
			return err
		}
		for i := range out.Weekdays {
			for _, sv := range v.Slots {
				if sv.ID == out.Weekdays[i].SlotID {
					sv := sv
					out.Weekdays[i].Slot = &sv
				}
			}
		}
		out.Series = &v
		return nil
	})
	if e, ok := err.(*Error); ok && e.State == nil && e.Status != 403 && e.Status != 404 {
		if v, verr := s.seriesView(ctx, s.DB, seriesID); verr == nil {
			e.State = v
		}
	}
	return out, err
}

// applySlot changes one weekday.
func (s *Service) applySlot(ctx context.Context, tx pgx.Tx, riderID uuid.UUID, se seriesRow, p slotPlan, rider string, now time.Time) (WeekdayResult, error) {
	res := p.result
	sl := p.slot
	loc := s.loc(se.TimeZone)
	at := scheduling.FormatClock(p.minute)
	if p.minute == sl.Pickup && p.driver != nil {
		res.Outcome = "unchanged"
		return res, nil
	}
	timing := sl.Timing
	var arrive *string
	if p.arrive != nil {
		timing, arrive = "arrive_by", ptr(scheduling.FormatClock(*p.arrive))
	} else if timing == "arrive_by" && p.arrive == nil {
		timing = "pickup_at"
	}
	keep := p.driver != nil && p.fit.Fits
	var newDriver *uuid.UUID
	if keep {
		newDriver = &p.driver.ID
	}
	if _, err := tx.Exec(ctx, `update series_slots set local_pickup_time = $2::time, timing = $3, arrive_by_time = $4::time, driver_id = $5
		where id = $1`, sl.ID, at, timing, arrive, newDriver); err != nil {
		return res, err
	}
	if _, err := tx.Exec(ctx, "update series set version = version + 1, updated_at = $2 where id = $1", se.ID, now); err != nil {
		return res, err
	}
	if err := event(ctx, tx, now, &riderID, "series_slot", sl.ID, "slot.time_changed", map[string]any{
		"series_id": se.ID, "weekday": sl.Weekday, "direction": sl.Direction,
		"old_pickup_time": scheduling.FormatClock(sl.Pickup), "new_pickup_time": at,
		"old_driver_id": sl.DriverID, "new_driver_id": newDriver, "fits": p.fit.Fits,
	}); err != nil {
		return res, err
	}
	first := ""
	if res.FirstDate != nil {
		d, _ := scheduling.ParseDate(*res.FirstDate)
		first = d.Format("2 Jan")
	}
	if keep {
		// Move the rides; one that the overlap constraint refuses (the
		// check's backstop) goes to an offer instead.
		for _, r := range p.movers {
			pickup := scheduling.LocalInstant(r.LocalDate, p.minute, loc)
			drop := pickup.Add(time.Duration(se.TravelMinutes) * time.Minute)
			if r.DriverID != nil && *r.DriverID != p.driver.ID {
				// A ride another driver covers: it stays theirs if it still fits.
				if err := s.moveCoveredRide(ctx, tx, riderID, r, pickup, now); err != nil {
					return res, err
				}
				res.RidesMoved++
				continue
			}
			ok, err := s.tryUpdate(ctx, tx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, reminder_sent_at = null,
					version = version + 1, updated_at = $5 where id = $1`, r.ID, pickup, drop, drop.Add(scheduling.Buffer), now)
			if err != nil {
				return res, err
			}
			if !ok {
				if err := s.rideToOffer(ctx, tx, riderID, r, pickup, now); err != nil {
					return res, err
				}
				res.RidesWaiting++
				continue
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.time_changed", r.Status,
				map[string]any{"old_pickup_at": r.PickupAt, "new_pickup_at": pickup, "by": "slot"}); err != nil {
				return res, err
			}
			res.RidesMoved++
		}
		res.Outcome = "moved"
		from := ""
		if first != "" {
			from = " from " + first
		}
		if err := s.push(ctx, tx, now, p.driver.ID, "slot_time_changed", "Regular time changed",
			fmt.Sprintf("%s now goes at %s every %s%s.", rider, at, weekdayWord(sl.Weekday), from),
			map[string]string{"series_id": se.ID.String(), "slot_id": sl.ID.String()}); err != nil {
			return res, err
		}
		return res, nil
	}

	// Doesn't fit (or no driver): the slot is driverless; its future rides
	// (not skipped, not started, before the cutoff) need a driver and wait
	// for the slot offer.
	rows, err := tx.Query(ctx, "select "+rideCols+" from rides where slot_id = $1 and status in ('assigned', 'needs_driver') and pickup_at > $2 order by pickup_at for update",
		sl.ID, now)
	if err != nil {
		return res, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return res, err
	}
	moving := map[uuid.UUID]bool{}
	for _, r := range p.movers {
		moving[r.ID] = true
	}
	// Pause-skipped rides move too, so they come back at the new time.
	for _, r := range p.movers {
		if r.Status != lifecycle.Skipped {
			continue
		}
		pickup := scheduling.LocalInstant(r.LocalDate, p.minute, loc)
		drop := pickup.Add(time.Duration(se.TravelMinutes) * time.Minute)
		if _, err := tx.Exec(ctx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, version = version + 1, updated_at = $5
			where id = $1`, r.ID, pickup, drop, drop.Add(scheduling.Buffer), now); err != nil {
			return res, err
		}
	}
	for _, r := range rides {
		pickup := r.PickupAt
		if moving[r.ID] {
			pickup = scheduling.LocalInstant(r.LocalDate, p.minute, loc)
		}
		if !scheduling.ChangeAllowed(now, r.PickupAt, pickup) {
			continue // too close: stays as it is
		}
		drop := pickup.Add(time.Duration(se.TravelMinutes) * time.Minute)
		if _, err := tx.Exec(ctx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, status = 'needs_driver', driver_id = null,
				previous_driver_id = coalesce($5, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $6
			where id = $1`, r.ID, pickup, drop, drop.Add(scheduling.Buffer), r.DriverID, now); err != nil {
			return res, err
		}
		if err := rideEvent(ctx, tx, now, &riderID, r, "ride.slot_reoffered", lifecycle.NeedsDriver,
			map[string]any{"old_pickup_at": r.PickupAt, "new_pickup_at": pickup, "driver_id": r.DriverID}); err != nil {
			return res, err
		}
		// The slot offer's pick takes these rides; their own offers close.
		if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
			return res, err
		}
		res.RidesWaiting++
		if moving[r.ID] {
			res.RidesMoved++
		}
		if r.DriverID != nil && (p.driver == nil || *r.DriverID != p.driver.ID) {
			// A cover driver loses this ride too.
			c, err := s.rideContext(ctx, tx, r)
			if err != nil {
				return res, err
			}
			if err := s.push(ctx, tx, now, *r.DriverID, "ride_taken_away", "Ride moved",
				fmt.Sprintf("%s's %s ride moved to %s, which doesn't fit your day, so it goes to another driver. Your other rides with %s stay.",
					c.riderFirst(), dayDate(r.LocalDate), s.localClock(pickup, se.TimeZone), c.riderFirst()), rideData(r)); err != nil {
				return res, err
			}
		}
	}
	// A slot offer already running (an earlier change) is replaced.
	if err := s.cancelSlotOffers(ctx, tx, sl.ID, now); err != nil {
		return res, err
	}
	var exclude *uuid.UUID
	if p.driver != nil {
		exclude = &p.driver.ID
	}
	sl.Pickup, sl.DriverID = p.minute, nil
	if err := s.openSlotRound(ctx, tx, se, sl, 0, 1, exclude, now); err != nil {
		return res, err
	}
	res.Outcome = "offered"
	data := map[string]string{"series_id": se.ID.String(), "slot_id": sl.ID.String()}
	if p.driver != nil {
		if err := s.push(ctx, tx, now, p.driver.ID, "slot_taken_away", "Regular ride moved",
			fmt.Sprintf("%s's %s ride moved to %s, which doesn't fit your day, so it goes to another driver. Your other rides with %s stay.",
				rider, weekdayWord(sl.Weekday), at, rider), data); err != nil {
			return res, err
		}
	}
	return res, s.push(ctx, tx, now, se.RiderID, "slot_finding_driver", "Finding a driver",
		fmt.Sprintf("We're finding a driver for %ss at %s.", weekdayWord(sl.Weekday), at), data)
}

// moveCoveredRide moves a ride another driver covers to the slot's new
// time; it stays theirs when it still fits, else goes to an offer.
func (s *Service) moveCoveredRide(ctx context.Context, tx pgx.Tx, riderID uuid.UUID, r rideRow, pickup, now time.Time) error {
	d, err := lockDriver(ctx, tx, *r.DriverID)
	if err != nil {
		return err
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return err
	}
	fit, err := s.fitRide(ctx, tx, d, r, c, pickup)
	if err != nil {
		return err
	}
	if fit.Fits {
		drop := pickup.Add(time.Duration(c.Series.TravelMinutes) * time.Minute)
		ok, err := s.tryUpdate(ctx, tx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, reminder_sent_at = null,
			version = version + 1, updated_at = $5 where id = $1`, r.ID, pickup, drop, drop.Add(scheduling.Buffer), now)
		if err != nil || ok {
			if ok {
				err = s.push(ctx, tx, now, d.ID, "ride_time_changed", "Ride time changed",
					fmt.Sprintf("%s moved %s to %s.", c.riderFirst(), dayDate(r.LocalDate), s.localClock(pickup, c.Series.TimeZone)), rideData(r))
			}
			return err
		}
	}
	return s.rideToOffer(ctx, tx, riderID, r, pickup, now)
}

// rideToOffer moves a ride to [pickup] without a driver and offers it.
func (s *Service) rideToOffer(ctx context.Context, tx pgx.Tx, riderID uuid.UUID, r rideRow, pickup, now time.Time) error {
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return err
	}
	drop := pickup.Add(time.Duration(c.Series.TravelMinutes) * time.Minute)
	if _, err := tx.Exec(ctx, `update rides set pickup_at = $2, drop_at = $3, busy_until = $4, status = 'needs_driver', driver_id = null,
			previous_driver_id = coalesce($5, previous_driver_id), reminder_sent_at = null, version = version + 1, updated_at = $6
		where id = $1`, r.ID, pickup, drop, drop.Add(scheduling.Buffer), r.DriverID, now); err != nil {
		return err
	}
	if err := rideEvent(ctx, tx, now, &riderID, r, "ride.time_changed", lifecycle.NeedsDriver,
		map[string]any{"old_pickup_at": r.PickupAt, "new_pickup_at": pickup, "driver_id": r.DriverID, "fits": false}); err != nil {
		return err
	}
	if r.DriverID != nil {
		if err := s.push(ctx, tx, now, *r.DriverID, "ride_taken_away", "Ride moved",
			fmt.Sprintf("%s's %s ride moved to %s, which doesn't fit your day, so it goes to another driver. Your other rides with %s stay.",
				c.riderFirst(), dayDate(r.LocalDate), s.localClock(pickup, c.Series.TimeZone), c.riderFirst()), rideData(r)); err != nil {
			return err
		}
	}
	if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
		return err
	}
	r, err = lockRide(ctx, tx, r.ID)
	if err != nil {
		return err
	}
	return s.reoffer(ctx, tx, r, c, now, true)
}

// ---------------------------------------------------------------- slot offers

// cancelSlotOffers closes a slot's live slot offers as cancelled.
func (s *Service) cancelSlotOffers(ctx context.Context, tx pgx.Tx, slotID uuid.UUID, now time.Time) error {
	rows, err := tx.Query(ctx, `update offers set status = 'closed', outcome = 'cancelled', closed_at = $2
		where slot_id = $1 and kind = 'slot' and status in ('open', 'closing') returning id`, slotID, now)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := event(ctx, tx, now, nil, "offer", id, "offer.closed", map[string]any{"outcome": "cancelled", "slot_id": slotID}); err != nil {
			return err
		}
	}
	return nil
}

// openSlotRound opens round [round] of a slot offer: every live, paid
// driver of the series' vehicle type and city, except the driver who had
// the slot and those who said "Not for me" (or, in later rounds, clashed or
// withdrew) in this attempt; 15-minute window. attempt 0 starts a new one.
// With nobody to offer it to, the slot offer ends with no driver.
func (s *Service) openSlotRound(ctx context.Context, tx pgx.Tx, se seriesRow, sl slotRow, attempt, round int, exclude *uuid.UUID, now time.Time) error {
	if attempt == 0 {
		if err := tx.QueryRow(ctx, "select coalesce(max(attempt), 0) + 1 from offers where kind = 'slot' and slot_id = $1", sl.ID).Scan(&attempt); err != nil {
			return err
		}
	}
	rows, err := tx.Query(ctx, `select d.user_id from drivers d
		where d.status = 'live' and d.subscription_until >= $1 and d.vehicle_type = $2 and d.city = $3
		  and d.user_id <> coalesce($4, '00000000-0000-0000-0000-000000000000'::uuid)
		  and not exists (select 1 from offer_recipients r join offers o on o.id = r.offer_id
		                  where o.slot_id = $5 and o.kind = 'slot' and o.attempt = $6 and r.driver_id = d.user_id
		                    and (r.dismissed_at is not null or r.result in ('clashed', 'withdrew')))
		order by d.name, d.user_id`, s.today(now), se.VehicleType, se.City, exclude, sl.ID, attempt)
	if err != nil {
		return err
	}
	recipients, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	if len(recipients) == 0 {
		return s.slotNoDriver(ctx, tx, se, sl, now)
	}
	expires := now.Add(s.cfg().SeriesWindow)
	var offerID uuid.UUID
	if err := tx.QueryRow(ctx, `insert into offers (kind, series_id, slot_id, attempt, round, status, opened_at, expires_at, exclude_driver_id, created_at)
		values ('slot', $1, $2, $3, $4, 'open', $5, $6, $7, $5) returning id`, se.ID, sl.ID, attempt, round, now, expires, exclude).Scan(&offerID); err != nil {
		return err
	}
	carried := map[uuid.UUID]time.Time{}
	if round > 1 {
		rows, err := tx.Query(ctx, `select r.driver_id, r.interested_at from offer_recipients r join offers o on o.id = r.offer_id
			where o.slot_id = $1 and o.kind = 'slot' and o.attempt = $2 and o.round = $3 and r.interested_at is not null and r.result is null`,
			sl.ID, attempt, round-1)
		if err != nil {
			return err
		}
		for rows.Next() {
			var d uuid.UUID
			var at time.Time
			if err := rows.Scan(&d, &at); err != nil {
				rows.Close()
				return err
			}
			carried[d] = at
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
	}
	line := fmt.Sprintf("%s → %s, every %s at %s, ₹%d a ride", label(sideLabel(se, sl.Direction, true), "Pickup"),
		label(sideLabel(se, sl.Direction, false), "Drop-off"), shortDays[sl.Weekday], scheduling.FormatClock(sl.Pickup), se.SuggestedFare)
	data := map[string]string{"offer_id": offerID.String(), "series_id": se.ID.String(), "slot_id": sl.ID.String()}
	for _, d := range recipients {
		var interested *time.Time
		if at, ok := carried[d]; ok {
			interested = &at
		}
		if _, err := tx.Exec(ctx, `insert into offer_recipients (offer_id, driver_id, notified_at, interested_at, created_at)
			values ($1, $2, $3, $4, $3)`, offerID, d, now, interested); err != nil {
			return err
		}
		switch {
		case round == 1:
			err = s.push(ctx, tx, now, d, "offer_slot", "New regular ride", line, data)
		case interested == nil:
			err = s.push(ctx, tx, now, d, "offer_still_open", "Still open", line, data)
		}
		if err != nil {
			return err
		}
	}
	return event(ctx, tx, now, nil, "offer", offerID, "offer.opened", map[string]any{
		"kind": "slot", "series_id": se.ID, "slot_id": sl.ID, "round": round, "attempt": attempt,
		"recipients": len(recipients), "expires_at": expires,
	})
}

func sideLabel(se seriesRow, direction string, from bool) string {
	if (direction == "return") == from {
		return se.Drop.Label
	}
	return se.Pickup.Label
}

// slotNoDriver ends a slot offer that found nobody: the slot keeps no
// driver, each of its waiting rides gets its own one-ride offer, and the
// rider is told.
func (s *Service) slotNoDriver(ctx context.Context, tx pgx.Tx, se seriesRow, sl slotRow, now time.Time) error {
	if err := event(ctx, tx, now, nil, "series_slot", sl.ID, "slot.no_driver_found", map[string]any{"series_id": se.ID}); err != nil {
		return err
	}
	rows, err := tx.Query(ctx, "select id from rides where slot_id = $1 and status = 'needs_driver' and pickup_at > $2 order by pickup_at", sl.ID, now)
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
		if live, err := liveRideOffer(ctx, tx, r.ID); err != nil || live {
			if err != nil {
				return err
			}
			continue
		}
		c, err := s.rideContext(ctx, tx, r)
		if err != nil {
			return err
		}
		if err := s.openRideOffer(ctx, tx, r, c, 1, now); err != nil {
			return err
		}
	}
	return s.push(ctx, tx, now, se.RiderID, "slot_no_driver", "No regular driver yet",
		fmt.Sprintf("No regular driver for %ss yet. We'll try for each ride.", weekdayWord(sl.Weekday)),
		map[string]string{"series_id": se.ID.String(), "slot_id": sl.ID.String()})
}

func readSlot(ctx context.Context, q querier, id uuid.UUID) (slotRow, error) {
	rows, err := q.Query(ctx, "select "+slotCols+" from series_slots where id = $1", id)
	if err != nil {
		return slotRow{}, err
	}
	return pgx.CollectExactlyOneRow(rows, scanSlot)
}

// pickSlot is the pick on a closing slot offer: interested drivers in
// shuffled order, each tried under a lock (driver → series → offer), first
// one whose day the slot fits wins; else the next round or no driver.
func (s *Service) pickSlot(ctx context.Context, o offerRow) (bool, error) {
	rows, err := s.DB.Query(ctx, `select r.driver_id, d.name from offer_recipients r join drivers d on d.user_id = r.driver_id
		where r.offer_id = $1 and r.interested_at is not null and r.withdrawn_at is null and r.result is null
		order by d.name, r.driver_id`, o.ID)
	if err != nil {
		return false, err
	}
	cands, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Candidate, error) {
		var c Candidate
		err := r.Scan(&c.DriverID, &c.Name)
		return c, err
	})
	if err != nil {
		return false, err
	}
	s.shuffler().Shuffle(cands)
	for _, c := range cands {
		res, err := s.trySlotDriver(ctx, o, c)
		if err != nil {
			return false, err
		}
		switch res {
		case assigned:
			return true, nil
		case stop:
			return false, nil
		}
	}
	return false, s.finishSlotNoFit(ctx, o)
}

// closeStaleSlot closes a slot offer whose slot no longer needs a driver.
func (s *Service) closeStaleSlot(ctx context.Context, tx pgx.Tx, off offerRow, se seriesRow, sl slotRow, now time.Time) error {
	if off.Status != "closing" {
		return nil
	}
	outcome := "cancelled"
	if sl.DriverID != nil && se.Status != "ended" {
		outcome = "assigned"
	}
	if _, err := tx.Exec(ctx, "update offers set status = 'closed', outcome = $2, closed_at = $3 where id = $1", off.ID, outcome, now); err != nil {
		return err
	}
	return event(ctx, tx, now, nil, "offer", off.ID, "offer.closed", map[string]any{"outcome": outcome, "slot_id": sl.ID})
}

func (s *Service) trySlotDriver(ctx context.Context, o offerRow, cand Candidate) (attempt, error) {
	now := s.Clock.Now()
	var res attempt
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, cand.DriverID)
		if err != nil {
			return err
		}
		se, err := lockSeries(ctx, tx, *o.SeriesID)
		if err != nil {
			return err
		}
		off, err := lockOffer(ctx, tx, o.ID)
		if err != nil {
			return err
		}
		sl, err := readSlot(ctx, tx, *o.SlotID)
		if err != nil {
			return err
		}
		if off.Status != "closing" {
			res = stop
			return nil
		}
		if sl.DriverID != nil || (se.Status != "active" && se.Status != "paused") || !sl.Active {
			res = stop
			return s.closeStaleSlot(ctx, tx, off, se, sl, now)
		}
		if !d.eligibleFor(se.VehicleType, se.City, s.today(now)) {
			res = tryNext
			return s.recordResult(ctx, tx, o.ID, d.ID, "ineligible", now)
		}
		waiting, err := waitingRides(ctx, tx, sl.ID, now)
		if err != nil {
			return err
		}
		fit, err := s.fitSlot(ctx, tx, d, se, sl, sl.Pickup, waiting, s.today(now))
		if err != nil {
			return err
		}
		if !fit.Fits {
			res = tryNext
			s.log().Info("slot pick: clash", "offer", o.ID, "driver", d.Name, "why", fit.Reason)
			return s.recordResult(ctx, tx, o.ID, d.ID, "clashed", now)
		}
		if err := s.assignSlot(ctx, tx, off, se, sl, d, now); err != nil {
			return err
		}
		res = assigned
		return nil
	})
	if errors.Is(err, errRideOverlap) {
		return tryNext, pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
			return s.recordResult(ctx, tx, o.ID, cand.DriverID, "clashed", now)
		})
	}
	return res, err
}

// assignSlot gives the slot to the driver: they become that weekday's
// regular driver and take each of its waiting rides that fits their day;
// a ride that doesn't gets its own one-ride offer.
func (s *Service) assignSlot(ctx context.Context, tx pgx.Tx, off offerRow, se seriesRow, sl slotRow, d driverRow, now time.Time) error {
	if _, err := tx.Exec(ctx, "update series_slots set driver_id = $2 where id = $1", sl.ID, d.ID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, "update series set version = version + 1, updated_at = $2 where id = $1", se.ID, now); err != nil {
		return err
	}
	if err := event(ctx, tx, now, nil, "series_slot", sl.ID, "slot.assigned", map[string]any{
		"series_id": se.ID, "driver_id": d.ID, "offer_id": off.ID, "old_driver_id": nil}); err != nil {
		return err
	}
	rows, err := tx.Query(ctx, "select id from rides where slot_id = $1 and status = 'needs_driver' and pickup_at > $2 order by pickup_at", sl.ID, now)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	var first *time.Time
	for _, id := range ids {
		r, err := lockRide(ctx, tx, id)
		if err != nil {
			return err
		}
		c, err := s.rideContext(ctx, tx, r)
		if err != nil {
			return err
		}
		fit, err := s.fitRide(ctx, tx, d, r, c, r.PickupAt)
		if err != nil {
			return err
		}
		ok := false
		if fit.Fits {
			ok, err = s.tryUpdate(ctx, tx, `update rides set status = 'assigned', driver_id = $2, reminder_sent_at = null,
				version = version + 1, updated_at = $3 where id = $1 and status = 'needs_driver'`, r.ID, d.ID, now)
			if err != nil {
				return err
			}
		}
		if ok {
			if err := rideEvent(ctx, tx, now, nil, r, "ride.assigned", lifecycle.Assigned, map[string]any{"driver_id": d.ID, "offer_id": off.ID}); err != nil {
				return err
			}
			if err := s.closeRideOffers(ctx, tx, r.ID, "assigned", now); err != nil {
				return err
			}
			if first == nil {
				first = &r.LocalDate
			}
			continue
		}
		if live, err := liveRideOffer(ctx, tx, r.ID); err != nil || live {
			if err != nil {
				return err
			}
			continue
		}
		if err := s.openRideOffer(ctx, tx, r, c, 1, now); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(ctx, "update offer_recipients set result = 'picked' where offer_id = $1 and driver_id = $2", off.ID, d.ID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `update offer_recipients set result = 'not_picked'
		where offer_id = $1 and driver_id <> $2 and interested_at is not null and result is null`, off.ID, d.ID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, "update offers set status = 'closed', outcome = 'assigned', closed_at = $2 where id = $1", off.ID, now); err != nil {
		return err
	}
	if err := event(ctx, tx, now, nil, "offer", off.ID, "offer.closed", map[string]any{"outcome": "assigned", "driver_id": d.ID, "slot_id": sl.ID}); err != nil {
		return err
	}
	rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
	at := scheduling.FormatClock(sl.Pickup)
	from := ""
	if first != nil {
		from = " from " + first.Format("2 Jan")
	}
	data := map[string]string{"series_id": se.ID.String(), "offer_id": off.ID.String(), "slot_id": sl.ID.String()}
	if err := s.push(ctx, tx, now, se.RiderID, "slot_driver_found", "New regular driver",
		fmt.Sprintf("%s will drive you on %ss at %s.%s", label(FirstName(d.Name), "A driver"), weekdayWord(sl.Weekday), at, newDriverFrom(d, sl, first)), data); err != nil {
		return err
	}
	if err := s.push(ctx, tx, now, d.ID, "offer_won", "You got it",
		fmt.Sprintf("You're %s's regular driver on %ss at %s%s.", rider, weekdayWord(sl.Weekday), at, from), data); err != nil {
		return err
	}
	return s.tellLosers(ctx, tx, off.ID, d.ID, now, data)
}

// finishSlotNoFit closes a slot round nobody fitted: the next round opens,
// or after the last the slot offer ends with no driver.
func (s *Service) finishSlotNoFit(ctx context.Context, o offerRow) error {
	now := s.Clock.Now()
	return pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		se, err := lockSeries(ctx, tx, *o.SeriesID)
		if err != nil {
			return err
		}
		off, err := lockOffer(ctx, tx, o.ID)
		if err != nil {
			return err
		}
		if off.Status != "closing" {
			return nil
		}
		sl, err := readSlot(ctx, tx, *o.SlotID)
		if err != nil {
			return err
		}
		if sl.DriverID != nil || (se.Status != "active" && se.Status != "paused") {
			return s.closeStaleSlot(ctx, tx, off, se, sl, now)
		}
		if _, err := tx.Exec(ctx, "update offers set status = 'closed', outcome = 'no_fit', closed_at = $2 where id = $1", off.ID, now); err != nil {
			return err
		}
		if err := event(ctx, tx, now, nil, "offer", off.ID, "offer.closed", map[string]any{"outcome": "no_fit", "round": off.Round, "slot_id": sl.ID}); err != nil {
			return err
		}
		data := map[string]string{"series_id": se.ID.String(), "offer_id": off.ID.String(), "slot_id": sl.ID.String()}
		if err := s.tellLosers(ctx, tx, off.ID, uuid.Nil, now, data); err != nil {
			return err
		}
		if off.Round < s.cfg().MaxRounds {
			return s.openSlotRound(ctx, tx, se, sl, off.Attempt, off.Round+1, off.ExcludeDriverID, now)
		}
		return s.slotNoDriver(ctx, tx, se, sl, now)
	})
}

// newDriverFrom is R4.4's " Suresh is your new Wednesday driver from 25 Nov."
func newDriverFrom(d driverRow, sl slotRow, first *time.Time) string {
	if first == nil {
		return ""
	}
	return fmt.Sprintf(" %s is your new %s driver from %s.", label(FirstName(d.Name), "A driver"), weekdayWord(sl.Weekday), first.Format("2 Jan"))
}

// waitingRides are a slot's future needs_driver rides: the slot pick checks
// each of them (they are the dates its winner takes).
func waitingRides(ctx context.Context, q querier, slotID uuid.UUID, now time.Time) ([]rideRow, error) {
	rows, err := q.Query(ctx, "select "+rideCols+" from rides where slot_id = $1 and status = 'needs_driver' and pickup_at > $2 order by pickup_at",
		slotID, now)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
}
