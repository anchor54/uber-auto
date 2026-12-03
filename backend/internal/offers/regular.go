package offers

// D4.3, a driver's regular days: the slots they drive by rider, stopping
// one weekday with a rider (slot.release) and changing the weekly day off
// (day_off.change), each with a preview. A released slot loses its driver
// at once; its future rides assigned to this driver need a driver and wait
// for one slot offer (15 minutes, up to 3 rounds, not to this driver).
// Locks: the driver first, then each series in id order.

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

// RegularSlot is one weekday and direction a driver drives for a rider.
type RegularSlot struct {
	SlotID          uuid.UUID `json:"slot_id"`
	SeriesID        uuid.UUID `json:"series_id"`
	Weekday         int       `json:"weekday"`
	Day             string    `json:"day"`
	Direction       string    `json:"direction"`
	LocalPickupTime string    `json:"local_pickup_time"`
	RiderID         uuid.UUID `json:"rider_id"`
	RiderName       string    `json:"rider_name"`
	Pickup          Place     `json:"pickup"`
	Drop            Place     `json:"drop"`
}

// RegularRider is one rider card on D4.3.
type RegularRider struct {
	RiderID   uuid.UUID     `json:"rider_id"`
	Name      string        `json:"name"`
	FirstName string        `json:"first_name"`
	SeriesID  uuid.UUID     `json:"series_id"`
	Pickup    Place         `json:"pickup"`
	Drop      Place         `json:"drop"`
	Slots     []RegularSlot `json:"slots"`
}

// RegularDays is regular_days.get's answer.
type RegularDays struct {
	DayOff     *int           `json:"day_off"`
	DayOffName *string        `json:"day_off_name"`
	Riders     []RegularRider `json:"riders"`
}

// driverSlots lists the driver's active slots of active or paused series.
func (s *Service) driverSlots(ctx context.Context, q querier, driverID uuid.UUID) ([]RegularSlot, error) {
	rows, err := q.Query(ctx, `select sl.id, se.id, sl.weekday, sl.direction, (extract(epoch from sl.local_pickup_time) / 60)::int,
			se.rider_id, coalesce(rd.name, ''), se.pickup_lat, se.pickup_lng, se.pickup_label, se.drop_lat, se.drop_lng, se.drop_label
		from series_slots sl join series se on se.id = sl.series_id left join riders rd on rd.user_id = se.rider_id
		where sl.driver_id = $1 and sl.active and se.status in ('active', 'paused')
		order by se.id, sl.weekday, sl.direction`, driverID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []RegularSlot{}
	for rows.Next() {
		var r RegularSlot
		var minute int
		if err := rows.Scan(&r.SlotID, &r.SeriesID, &r.Weekday, &r.Direction, &minute, &r.RiderID, &r.RiderName,
			&r.Pickup.Lat, &r.Pickup.Lng, &r.Pickup.Label, &r.Drop.Lat, &r.Drop.Lng, &r.Drop.Label); err != nil {
			return nil, err
		}
		r.Day, r.LocalPickupTime = scheduling.WeekdayName(r.Weekday), scheduling.FormatClock(minute)
		if r.Direction == "return" {
			r.Pickup, r.Drop = r.Drop, r.Pickup
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// RegularDaysFor is regular_days.get.
func (s *Service) RegularDaysFor(ctx context.Context, driverID uuid.UUID) (RegularDays, error) {
	out := RegularDays{Riders: []RegularRider{}}
	d, err := readDriver(ctx, s.DB, driverID)
	if noRows(err) {
		return out, errf(403, "not_a_driver", "This needs a driver account.")
	}
	if err != nil {
		return out, err
	}
	out.DayOff = d.DayOff
	if d.DayOff != nil {
		out.DayOffName = ptr(scheduling.WeekdayName(*d.DayOff))
	}
	slots, err := s.driverSlots(ctx, s.DB, driverID)
	if err != nil {
		return out, err
	}
	idx := map[uuid.UUID]int{}
	for _, sl := range slots {
		i, ok := idx[sl.SeriesID]
		if !ok {
			i = len(out.Riders)
			idx[sl.SeriesID] = i
			from, to := sl.Pickup, sl.Drop
			if sl.Direction == "return" {
				from, to = to, from
			}
			out.Riders = append(out.Riders, RegularRider{RiderID: sl.RiderID, Name: sl.RiderName, FirstName: FirstName(sl.RiderName),
				SeriesID: sl.SeriesID, Pickup: from, Drop: to, Slots: []RegularSlot{}})
		}
		out.Riders[i].Slots = append(out.Riders[i].Slots, sl)
	}
	return out, nil
}

// releasedRides are a slot's future rides that this driver holds and that
// go to the slot offer: assigned, pickup ahead.
func releasedRides(ctx context.Context, q querier, slotID, driverID uuid.UUID, now time.Time, lock bool) ([]rideRow, error) {
	sql := "select " + rideCols + ` from rides where slot_id = $1 and driver_id = $2 and status = 'assigned' and pickup_at > $3
		order by pickup_at, id`
	if lock {
		sql += " for update"
	}
	rows, err := q.Query(ctx, sql, slotID, driverID, now)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
}

// SlotReleasePreview is slot.release.preview.
type SlotReleasePreview struct {
	SlotID uuid.UUID   `json:"slot_id"`
	Slot   RegularSlot `json:"slot"`
	Rides  []RideView  `json:"rides"`
	// "From now on {rider}'s {weekday} rides go to another driver. …"
	Message string `json:"message"`
}

// SlotReleaseResult is slot.release's answer.
type SlotReleaseResult struct {
	Slot   SlotView        `json:"slot"`
	Offer  *RideOfferBrief `json:"offer"`
	Rides  []RideView      `json:"rides"`
	Series *SeriesView     `json:"series,omitempty"`
}

func (s *Service) ownSlot(ctx context.Context, q querier, driverID, slotID uuid.UUID) (slotRow, error) {
	sl, err := readSlot(ctx, q, slotID)
	if noRows(err) {
		return sl, errNotFound("slot")
	}
	if err != nil {
		return sl, err
	}
	if sl.DriverID == nil || *sl.DriverID != driverID || !sl.Active {
		return sl, errf(409, "not_your_slot", "You don't drive this weekday.")
	}
	return sl, nil
}

// SlotReleasePreviewFor is slot.release.preview. Nothing is saved.
func (s *Service) SlotReleasePreviewFor(ctx context.Context, driverID, slotID uuid.UUID) (SlotReleasePreview, error) {
	now := s.Clock.Now()
	out := SlotReleasePreview{SlotID: slotID, Rides: []RideView{}}
	sl, err := s.ownSlot(ctx, s.DB, driverID, slotID)
	if err != nil {
		return out, err
	}
	rides, err := releasedRides(ctx, s.DB, slotID, driverID, now, false)
	if err != nil {
		return out, err
	}
	for _, r := range rides {
		v, err := s.rideView(ctx, s.DB, r, false)
		if err != nil {
			return out, err
		}
		out.Rides = append(out.Rides, v)
	}
	all, err := s.driverSlots(ctx, s.DB, driverID)
	if err != nil {
		return out, err
	}
	for _, x := range all {
		if x.SlotID == sl.ID {
			out.Slot = x
		}
	}
	rider := label(FirstName(out.Slot.RiderName), "Your rider")
	out.Message = fmt.Sprintf("From now on %s's %s rides go to another driver. Your other days with %s stay.", rider, weekdayWord(sl.Weekday), rider)
	return out, nil
}

// releaseSlot clears a slot's driver (the driver and the series locked),
// hands its future rides to the slot offer and tells the rider. reason is
// slot_released or day_off_change.
func (s *Service) releaseSlot(ctx context.Context, tx pgx.Tx, d driverRow, se seriesRow, sl slotRow, reason string, now time.Time) ([]uuid.UUID, error) {
	if _, err := tx.Exec(ctx, "update series_slots set driver_id = null where id = $1", sl.ID); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx, "update series set version = version + 1, updated_at = $2 where id = $1", se.ID, now); err != nil {
		return nil, err
	}
	if err := event(ctx, tx, now, &d.ID, "series_slot", sl.ID, "slot.released", map[string]any{
		"series_id": se.ID, "weekday": sl.Weekday, "direction": sl.Direction, "old_driver_id": d.ID, "reason": reason}); err != nil {
		return nil, err
	}
	rides, err := releasedRides(ctx, tx, sl.ID, d.ID, now, true)
	if err != nil {
		return nil, err
	}
	var ids []uuid.UUID
	for _, r := range rides {
		if err := changeStatus(ctx, tx, r, lifecycle.NeedsDriver, now,
			"driver_id = null, previous_driver_id = $5, needs_driver_reason = $6, reminder_sent_at = null", d.ID, reason); err != nil {
			return nil, err
		}
		if err := rideEvent(ctx, tx, now, &d.ID, r, "ride.slot_released", lifecycle.NeedsDriver, map[string]any{"driver_id": d.ID, "reason": reason}); err != nil {
			return nil, err
		}
		ids = append(ids, r.ID)
	}
	// One slot offer for the weekday (a running one is replaced).
	if err := s.cancelSlotOffers(ctx, tx, sl.ID, now); err != nil {
		return nil, err
	}
	sl.DriverID = nil
	exclude := &d.ID
	if reason == ReasonDriverPaused {
		// D5: a released paused driver may find riders on Requests like anyone.
		exclude = nil
	}
	if err := s.openSlotRound(ctx, tx, se, sl, 0, 1, exclude, now); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx, `update offers set reason = $2 where kind = 'slot' and slot_id = $1 and status = 'open' and reason is null`,
		sl.ID, reason); err != nil {
		return nil, err
	}
	if reason == ReasonDriverPaused {
		// D5: the caller tells each rider once for all their weekdays.
		return ids, nil
	}
	at := scheduling.FormatClock(sl.Pickup)
	name := label(FirstName(d.Name), "Your driver")
	body := fmt.Sprintf("%s has stopped driving you on %ss. We're finding you a new %s driver for %s.", name, weekdayWord(sl.Weekday),
		weekdayWord(sl.Weekday), at)
	if reason == "day_off_change" {
		body = fmt.Sprintf("%s's day off is now %s. We're finding you a new %s driver for %s.", name, weekdayWord(sl.Weekday),
			weekdayWord(sl.Weekday), at)
	}
	return ids, s.push(ctx, tx, now, se.RiderID, "slot_finding_driver", "Finding a new driver", body,
		map[string]string{"series_id": se.ID.String(), "slot_id": sl.ID.String()})
}

// ReleaseSlot is slot.release ("Stop driving {rider} on {weekday}s").
func (s *Service) ReleaseSlot(ctx context.Context, driverID, slotID uuid.UUID) (SlotReleaseResult, error) {
	now := s.Clock.Now()
	var out SlotReleaseResult
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, driverID)
		if noRows(err) {
			return errf(403, "not_a_driver", "This needs a driver account.")
		}
		if err != nil {
			return err
		}
		sl, err := readSlot(ctx, tx, slotID)
		if noRows(err) {
			return errNotFound("slot")
		}
		if err != nil {
			return err
		}
		se, err := lockSeries(ctx, tx, sl.SeriesID)
		if err != nil {
			return err
		}
		if sl, err = s.ownSlot(ctx, tx, driverID, slotID); err != nil {
			return err
		}
		ids, err := s.releaseSlot(ctx, tx, d, se, sl, "slot_released", now)
		if err != nil {
			return err
		}
		if out.Rides, err = s.rideViews(ctx, tx, ids); err != nil {
			return err
		}
		offs, err := liveOffersFor(ctx, tx, nil, []uuid.UUID{slotID})
		if err != nil {
			return err
		}
		if len(offs) > 0 {
			out.Offer = &offs[0]
		}
		v, err := s.seriesView(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		for _, x := range v.Slots {
			if x.ID == slotID {
				out.Slot = x
			}
		}
		out.Series = &v
		return nil
	})
	return out, err
}

// DayOffPreview is day_off.preview's answer.
type DayOffPreview struct {
	DayOff     *int          `json:"day_off"`
	DayOffName *string       `json:"day_off_name"`
	Slots      []RegularSlot `json:"slots"`
	Message    string        `json:"message"`
}

// DayOffResult is day_off.change's answer.
type DayOffResult struct {
	Driver        DayOffDriver     `json:"driver"`
	DayOff        *int             `json:"day_off"`
	SlotsReleased []uuid.UUID      `json:"slots_released"`
	Offers        []RideOfferBrief `json:"offers"`
}

// DayOffDriver is the driver after a day-off change.
type DayOffDriver struct {
	ID         uuid.UUID `json:"id"`
	Name       string    `json:"name"`
	DayOff     *int      `json:"day_off"`
	DayOffName *string   `json:"day_off_name"`
	DayOffSet  bool      `json:"day_off_set"`
}

func validDayOff(w *int) error {
	if w != nil && (*w < 1 || *w > 7) {
		return errf(422, "bad_weekday", "The day off is 1 (Monday) to 7 (Sunday), or none.")
	}
	return nil
}

func slotsOn(all []RegularSlot, w *int) []RegularSlot {
	out := []RegularSlot{}
	if w == nil {
		return out
	}
	for _, sl := range all {
		if sl.Weekday == *w {
			out = append(out, sl)
		}
	}
	return out
}

// DayOffPreviewFor is day_off.preview: the slots that would be released.
func (s *Service) DayOffPreviewFor(ctx context.Context, driverID uuid.UUID, w *int) (DayOffPreview, error) {
	out := DayOffPreview{DayOff: w, Slots: []RegularSlot{}}
	if err := validDayOff(w); err != nil {
		return out, err
	}
	if _, err := readDriver(ctx, s.DB, driverID); err != nil {
		if noRows(err) {
			return out, errf(403, "not_a_driver", "This needs a driver account.")
		}
		return out, err
	}
	all, err := s.driverSlots(ctx, s.DB, driverID)
	if err != nil {
		return out, err
	}
	out.Slots = slotsOn(all, w)
	if w != nil {
		out.DayOffName = ptr(scheduling.WeekdayName(*w))
	}
	if len(out.Slots) > 0 {
		var parts []string
		for _, sl := range out.Slots {
			parts = append(parts, fmt.Sprintf("%s %s %s", label(FirstName(sl.RiderName), "Rider"), weekdayWord(sl.Weekday), sl.LocalPickupTime))
		}
		out.Message = "You'll stop driving: " + strings.Join(parts, ", ") + ". We'll find them new drivers."
	}
	return out, nil
}

// ChangeDayOff is day_off.change: the new day off applies at once; every
// slot of the driver's on that weekday is released with a slot offer.
func (s *Service) ChangeDayOff(ctx context.Context, driverID uuid.UUID, w *int) (DayOffResult, error) {
	now := s.Clock.Now()
	out := DayOffResult{SlotsReleased: []uuid.UUID{}, Offers: []RideOfferBrief{}}
	if err := validDayOff(w); err != nil {
		return out, err
	}
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, driverID)
		if noRows(err) {
			return errf(403, "not_a_driver", "This needs a driver account.")
		}
		if err != nil {
			return err
		}
		all, err := s.driverSlots(ctx, tx, driverID)
		if err != nil {
			return err
		}
		affected := slotsOn(all, w)
		slices.SortFunc(affected, func(a, b RegularSlot) int {
			if c := strings.Compare(a.SeriesID.String(), b.SeriesID.String()); c != 0 {
				return c
			}
			return strings.Compare(a.SlotID.String(), b.SlotID.String())
		})
		if _, err := tx.Exec(ctx, "update drivers set day_off = $2, day_off_set = true where user_id = $1", driverID, w); err != nil {
			return err
		}
		if err := event(ctx, tx, now, &driverID, "driver", driverID, "driver.day_off_changed",
			map[string]any{"old_day_off": d.DayOff, "new_day_off": w}); err != nil {
			return err
		}
		locked := map[uuid.UUID]seriesRow{}
		for _, a := range affected {
			se, ok := locked[a.SeriesID]
			if !ok {
				if se, err = lockSeries(ctx, tx, a.SeriesID); err != nil {
					return err
				}
				locked[a.SeriesID] = se
			}
			sl, err := readSlot(ctx, tx, a.SlotID)
			if err != nil {
				return err
			}
			if sl.DriverID == nil || *sl.DriverID != driverID {
				continue
			}
			if _, err := s.releaseSlot(ctx, tx, d, se, sl, "day_off_change", now); err != nil {
				return err
			}
			out.SlotsReleased = append(out.SlotsReleased, sl.ID)
		}
		if out.Offers, err = liveOffersFor(ctx, tx, nil, out.SlotsReleased); err != nil {
			return err
		}
		var name string
		var set bool
		var dayOff *int
		if err := tx.QueryRow(ctx, "select name, day_off, day_off_set from drivers where user_id = $1", driverID).Scan(&name, &dayOff, &set); err != nil {
			return err
		}
		out.Driver = DayOffDriver{ID: driverID, Name: name, DayOff: dayOff, DayOffSet: set}
		if dayOff != nil {
			out.Driver.DayOffName = ptr(scheduling.WeekdayName(*dayOff))
		}
		out.DayOff = dayOff
		return nil
	})
	return out, err
}
