package offers

// D5, what a driver's pause does to rides and slots. The drivers package
// runs the renewal timeline (subscription_lapse, release_held_slots,
// admin.confirm_payment) and calls these inside its transaction, after it
// has locked the driver row: each function here locks the driver again (a
// no-op in the same transaction), then rides and series in id order.
//
//   - Pause: every assigned ride of the driver's within the hold (today to
//     hold_until, pickup ahead; on_the_way rides are left alone) needs a
//     driver (reason driver_paused) with a one-ride offer; their slots keep
//     the driver; each affected rider is told once, without the reason.
//   - Generation treats a paused slot driver like one on leave (rides.go).
//   - Release after the hold: each slot is released with a slot offer
//     (R4's releaseSlot); rides still waiting stay needs_driver.
//   - Reactivation: rides still needs_driver on the driver's slots whose
//     offers haven't picked anyone come back when they fit; covered rides
//     stay with their covers.

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

// ReasonDriverPaused is offers.reason and rides.needs_driver_reason for
// rides and slots a paused driver couldn't keep.
const ReasonDriverPaused = "driver_paused"

// DriverPauseResult is what a pause did to the driver's rides.
type DriverPauseResult struct {
	Rides  []uuid.UUID `json:"rides"`
	Riders []uuid.UUID `json:"riders"`
}

// PauseRides hands the driver's rides in the hold to covers and tells each
// affected rider "{driver} isn't available from {date}. We're finding you
// drivers for your rides." [today] is the pause day, [holdUntil] the last
// day of the hold. The caller has set the driver paused.
func (s *Service) PauseRides(ctx context.Context, tx pgx.Tx, driverID uuid.UUID, today, holdUntil, now time.Time) (DriverPauseResult, error) {
	out := DriverPauseResult{Rides: []uuid.UUID{}, Riders: []uuid.UUID{}}
	d, err := lockDriver(ctx, tx, driverID)
	if err != nil {
		return out, err
	}
	rows, err := tx.Query(ctx, "select "+rideCols+` from rides where driver_id = $1 and status = 'assigned'
		and local_date between $2 and $3 and pickup_at > $4 order by id for update`, driverID, today, holdUntil, now)
	if err != nil {
		return out, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return out, err
	}
	riders := map[uuid.UUID]bool{}
	for _, r := range rides {
		if err := s.coverPausedRide(ctx, tx, d, r, now); err != nil {
			return out, err
		}
		out.Rides = append(out.Rides, r.ID)
		riders[r.RiderID] = true
	}
	// Riders whose regular days he drives hear it too, even with no ride in
	// the hold.
	rows, err = tx.Query(ctx, `select distinct se.rider_id from series_slots sl join series se on se.id = sl.series_id
		where sl.driver_id = $1 and sl.active and se.status in ('active', 'paused')`, driverID)
	if err != nil {
		return out, err
	}
	regular, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return out, err
	}
	for _, id := range regular {
		riders[id] = true
	}
	for id := range riders {
		out.Riders = append(out.Riders, id)
	}
	slices.SortFunc(out.Riders, func(a, b uuid.UUID) int { return strings.Compare(a.String(), b.String()) })
	body := fmt.Sprintf("%s isn't available from %s. We're finding you drivers for your rides.", label(FirstName(d.Name), "Your driver"), today.Format("2 Jan"))
	for _, rider := range out.Riders {
		if err := s.push(ctx, tx, now, rider, "driver_unavailable", "Finding you drivers", body,
			map[string]string{"driver_id": driverID.String(), "from_date": scheduling.FormatDate(today)}); err != nil {
			return out, err
		}
	}
	return out, nil
}

// coverPausedRide is handToCover without the per-ride push: no driver,
// needs_driver (driver_paused), a one-ride offer that excludes the driver.
// A ride under 10 minutes from pickup still gets its offer; the too-late
// rule fails it when there is no time for a round.
func (s *Service) coverPausedRide(ctx context.Context, tx pgx.Tx, d driverRow, r rideRow, now time.Time) error {
	if err := changeStatus(ctx, tx, r, lifecycle.NeedsDriver, now,
		"driver_id = null, previous_driver_id = $5, needs_driver_reason = $6, reminder_sent_at = null", d.ID, ReasonDriverPaused); err != nil {
		return err
	}
	if err := rideEvent(ctx, tx, now, &d.ID, r, "ride.driver_paused", lifecycle.NeedsDriver, map[string]any{"driver_id": d.ID, "reason": ReasonDriverPaused}); err != nil {
		return err
	}
	r, err := lockRide(ctx, tx, r.ID)
	if err != nil {
		return err
	}
	if live, err := liveRideOffer(ctx, tx, r.ID); err != nil || live {
		return err
	}
	c, err := s.rideContext(ctx, tx, r)
	if err != nil {
		return err
	}
	// Round 1 opens even under 10 minutes before pickup; the close then
	// finds no time for another round and the ride fails (rider told).
	return s.openRideOffer(ctx, tx, r, c, 1, now)
}

// ReleaseResult is what release_held_slots did for one driver.
type ReleaseResult struct {
	Slots  []uuid.UUID `json:"slots"`
	Riders []uuid.UUID `json:"riders"`
}

// ReleaseHeldSlots releases every slot the paused driver still has: each
// gets a slot offer (15-minute rounds, up to 3, not to this driver); their
// future assigned rides need a driver and rides already waiting stay so.
// Each rider gets "We're finding you a new regular driver for {weekdays}."
// and the driver "Your riders have been offered to other drivers." (when
// there was anything to release).
func (s *Service) ReleaseHeldSlots(ctx context.Context, tx pgx.Tx, driverID uuid.UUID, now time.Time) (ReleaseResult, error) {
	out := ReleaseResult{Slots: []uuid.UUID{}, Riders: []uuid.UUID{}}
	d, err := lockDriver(ctx, tx, driverID)
	if err != nil {
		return out, err
	}
	rows, err := tx.Query(ctx, `select sl.id, sl.series_id from series_slots sl join series se on se.id = sl.series_id
		where sl.driver_id = $1 and sl.active and se.status in ('active', 'paused') order by sl.series_id, sl.id`, driverID)
	if err != nil {
		return out, err
	}
	type pair struct{ slot, series uuid.UUID }
	pairs, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (pair, error) {
		var p pair
		err := r.Scan(&p.slot, &p.series)
		return p, err
	})
	if err != nil {
		return out, err
	}
	type released struct {
		se    seriesRow
		days  []int
		slots []uuid.UUID
	}
	var order []uuid.UUID
	bySeries := map[uuid.UUID]*released{}
	for _, p := range pairs {
		rel, ok := bySeries[p.series]
		if !ok {
			se, err := lockSeries(ctx, tx, p.series)
			if err != nil {
				return out, err
			}
			rel = &released{se: se}
			bySeries[p.series] = rel
			order = append(order, p.series)
		}
		sl, err := readSlot(ctx, tx, p.slot)
		if err != nil {
			return out, err
		}
		if sl.DriverID == nil || *sl.DriverID != driverID || !sl.Active {
			continue
		}
		if _, err := s.releaseSlot(ctx, tx, d, rel.se, sl, ReasonDriverPaused, now); err != nil {
			return out, err
		}
		out.Slots = append(out.Slots, sl.ID)
		rel.slots = append(rel.slots, sl.ID)
		if !slices.Contains(rel.days, sl.Weekday) {
			rel.days = append(rel.days, sl.Weekday)
		}
	}
	for _, id := range order {
		rel := bySeries[id]
		if len(rel.slots) == 0 {
			continue
		}
		slices.Sort(rel.days)
		if !slices.Contains(out.Riders, rel.se.RiderID) {
			out.Riders = append(out.Riders, rel.se.RiderID)
		}
		if err := s.push(ctx, tx, now, rel.se.RiderID, "slot_finding_driver", "Finding a new driver",
			fmt.Sprintf("We're finding you a new regular driver for %s.", dayList(rel.days)),
			map[string]string{"series_id": rel.se.ID.String(), "slot_ids": joinIDs(rel.slots)}); err != nil {
			return out, err
		}
	}
	if len(out.Slots) > 0 {
		if err := s.push(ctx, tx, now, driverID, "driver_riders_released", "Riders offered to other drivers",
			"Your riders have been offered to other drivers.", map[string]string{"driver_id": driverID.String()}); err != nil {
			return out, err
		}
	}
	return out, nil
}

// ReturnPausedRides gives a reactivated driver back the rides on their own
// slots that still need a driver and whose offers haven't picked anyone,
// when they fit (their offers close as cancelled; the rider is told).
// Rides that don't fit keep their offers; covered rides stay with covers.
func (s *Service) ReturnPausedRides(ctx context.Context, tx pgx.Tx, driverID uuid.UUID, now time.Time) ([]uuid.UUID, error) {
	out := []uuid.UUID{}
	d, err := lockDriver(ctx, tx, driverID)
	if err != nil {
		return out, err
	}
	rows, err := tx.Query(ctx, `select r.id from rides r join series_slots sl on sl.id = r.slot_id
		where sl.driver_id = $1 and r.status = 'needs_driver' and r.pickup_at > $2 and r.needs_driver_reason = $3
		order by r.id`, driverID, now, ReasonDriverPaused)
	if err != nil {
		return out, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return out, err
	}
	for _, id := range ids {
		r, err := lockRide(ctx, tx, id)
		if err != nil {
			return out, err
		}
		if r.Status != lifecycle.NeedsDriver || deref(r.NeedsDriverReason) != ReasonDriverPaused {
			continue
		}
		// An offer mid-pick (closing) has picked: leave it to the pick.
		var closing int
		if err := tx.QueryRow(ctx, `select count(*) from offers where kind = 'ride' and ride_id = $1 and status = 'closing'`, r.ID).Scan(&closing); err != nil {
			return out, err
		}
		if closing > 0 {
			continue
		}
		back, err := s.giveBack(ctx, tx, d, r, now)
		if err != nil {
			return out, err
		}
		if back {
			out = append(out, r.ID)
		}
	}
	return out, nil
}

// PausedRider is one row of D5.3's "Your riders": a regular rider of the
// paused driver and how many of their rides in the hold are covered.
type PausedRider struct {
	RiderID   uuid.UUID `json:"rider_id"`
	Name      string    `json:"name"`
	FirstName string    `json:"first_name"`
	Rides     int       `json:"rides"`
	Covered   int       `json:"covered"`
	// "{n} of {m} rides covered"
	CoverLine string `json:"cover_line"`
}

// PausedRiders lists the paused driver's regular riders (slots still his)
// and riders of rides set aside on [from]..[to], with cover counts.
func (s *Service) PausedRiders(ctx context.Context, q querier, driverID uuid.UUID, from, to time.Time) ([]PausedRider, error) {
	out := []PausedRider{}
	rows, err := q.Query(ctx, `with affected as (
			select se.rider_id from series_slots sl join series se on se.id = sl.series_id
			where sl.driver_id = $1 and sl.active and se.status in ('active', 'paused')
			union
			select rider_id from rides where previous_driver_id = $1 and local_date between $2 and $3
		)
		select x.rider_id, coalesce(rd.name, ''),
			(select count(*) from rides r where r.rider_id = x.rider_id and r.previous_driver_id = $1 and r.local_date between $2 and $3
			   and r.status not in ('skipped', 'cancelled') and (r.driver_id is null or r.driver_id <> $1))::int,
			(select count(*) from rides r where r.rider_id = x.rider_id and r.previous_driver_id = $1 and r.local_date between $2 and $3
			   and r.driver_id is not null and r.driver_id <> $1 and r.status in ('assigned', 'on_the_way', 'completed', 'rider_no_show'))::int
		from affected x left join riders rd on rd.user_id = x.rider_id
		order by coalesce(rd.name, ''), x.rider_id`, driverID, from, to)
	if err != nil {
		return out, err
	}
	defer rows.Close()
	for rows.Next() {
		var p PausedRider
		if err := rows.Scan(&p.RiderID, &p.Name, &p.Rides, &p.Covered); err != nil {
			return out, err
		}
		p.FirstName = FirstName(p.Name)
		p.CoverLine = fmt.Sprintf("%d of %d rides covered", p.Covered, p.Rides)
		out = append(out, p)
	}
	return out, rows.Err()
}

// slotDriverPaused tells whether a slot's driver is paused (generation
// treats them like a driver on leave).
func slotDriverPaused(ctx context.Context, q querier, driverID *uuid.UUID) (bool, error) {
	if driverID == nil {
		return false, nil
	}
	var st string
	err := q.QueryRow(ctx, "select status from drivers where user_id = $1", *driverID).Scan(&st)
	if noRows(err) {
		return false, nil
	}
	return st == "paused", err
}
