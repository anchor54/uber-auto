package offers

// R5, ending a series. The rider picks the last ride (or "End now"); every
// later ride that is booked, or skipped by a pause, is cancelled
// (cancel_reason series_ended; the row is kept), its open offers close
// cancelled, and the drivers are told at once. A scheduled end keeps the
// series active until its last ride's date; the sweeper's end_series makes
// it ended after local midnight. "Keep my commute" undoes a scheduled end
// until the last ride starts. Every transaction locks the drivers (in id
// order), then the series, then the rides.

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/ending"
	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

// endCutoff is the last ride's pickup of a scheduled end (nil when none).
func endCutoff(ctx context.Context, q querier, se seriesRow) (*time.Time, error) {
	if se.EndsOn == nil || se.EndLastRideID == nil {
		return nil, nil
	}
	var p time.Time
	err := q.QueryRow(ctx, "select pickup_at from rides where id = $1", *se.EndLastRideID).Scan(&p)
	if noRows(err) {
		return nil, nil
	}
	return &p, err
}

// afterEnd tells whether a ride on [date] at [pickup] falls after the
// series' scheduled end.
func afterEnd(se seriesRow, lastPickup *time.Time, date, pickup time.Time) bool {
	if se.EndsOn == nil {
		return false
	}
	if date.After(*se.EndsOn) {
		return true
	}
	return lastPickup != nil && pickup.After(*lastPickup)
}

func endingRide(r rideRow) ending.Ride {
	return ending.Ride{PickupAt: r.PickupAt, Status: r.Status, SkipReason: deref(r.SkipReason), CancelReason: deref(r.CancelReason)}
}

// LastRideBrief is a ride as the end screens show it: "Fri 27 Nov, 18:30".
type LastRideBrief struct {
	RideID          uuid.UUID `json:"ride_id"`
	ID              uuid.UUID `json:"id"`
	Date            string    `json:"date"`
	Day             string    `json:"day"`
	Direction       string    `json:"direction"`
	PickupAt        time.Time `json:"pickup_at"`
	LocalDate       string    `json:"local_date"`
	LocalPickupTime string    `json:"local_pickup_time"`
	Label           string    `json:"label"`
}

func (s *Service) lastRideBrief(r rideRow, dir, tz string) LastRideBrief {
	at := s.localClock(r.PickupAt, tz)
	return LastRideBrief{RideID: r.ID, ID: r.ID, Date: scheduling.FormatDate(r.LocalDate), LocalDate: scheduling.FormatDate(r.LocalDate), Day: r.LocalDate.Format("Mon"),
		Direction: dir, PickupAt: r.PickupAt, LocalPickupTime: at, Label: dayDate(r.LocalDate) + ", " + at}
}

// EndChoice is one entry of the last-ride picker and what choosing it cancels.
type EndChoice struct {
	LastRideBrief
	EndsOn         string      `json:"ends_on"`
	RidesCancelled []uuid.UUID `json:"rides_cancelled"`
	Cancels        []uuid.UUID `json:"cancels"`
	CancelCount    int         `json:"cancel_count"`
	ButtonLabel    string      `json:"button_label"`
}

// EndNowChoice is "End now (no more rides)".
type EndNowChoice struct {
	RidesCancelled []uuid.UUID `json:"rides_cancelled"`
	Cancels        []uuid.UUID `json:"cancels"`
	CancelCount    int         `json:"cancel_count"`
	ButtonLabel    string      `json:"button_label"`
}

// EndReason is one "Why are you leaving?" choice.
type EndReason struct {
	Code  string `json:"code"`
	Label string `json:"label"`
}

// EndPreview is series.end.preview.
type EndPreview struct {
	Series     SeriesView   `json:"series"`
	DriverName string       `json:"driver_name"`
	Line       string       `json:"line"`
	Choices    []EndChoice  `json:"choices"`
	Now        EndNowChoice `json:"now"`
	Reasons    []EndReason  `json:"reasons"`
	// R3's pause, offered instead.
	PauseInstead string `json:"pause_instead"`
}

// EndRequest is series.end's body: the last ride's id, or now.
type EndRequest struct {
	LastRideID *uuid.UUID
	Now        bool
	Reason     string
}

// EndResult is series.end's answer.
type EndResult struct {
	Series         SeriesView     `json:"series"`
	EndsOn         *string        `json:"ends_on"`
	Ended          bool           `json:"ended"`
	LastRide       *LastRideBrief `json:"last_ride"`
	RidesCancelled []uuid.UUID    `json:"rides_cancelled"`
}

// KeepResult is series.keep's answer.
type KeepResult struct {
	Series        SeriesView  `json:"series"`
	RidesRestored []uuid.UUID `json:"rides_restored"`
	RidesOffered  []uuid.UUID `json:"rides_offered"`
	RidesPaused   []uuid.UUID `json:"rides_paused"`
}

// seriesRides is a series' rides from [after] on, in pickup order.
func seriesRides(ctx context.Context, q querier, seriesID uuid.UUID, after time.Time, lock bool) ([]rideRow, error) {
	sql := "select " + rideCols + " from rides where series_id = $1 and pickup_at > $2 order by pickup_at, id"
	if lock {
		sql += " for update"
	}
	rows, err := q.Query(ctx, sql, seriesID, after)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
}

// cancelSet is the ids of [rides] an end at [last] (nil: now) cancels.
func cancelSet(rides []rideRow, last *time.Time, now time.Time) []uuid.UUID {
	out := []uuid.UUID{}
	for _, r := range rides {
		if ending.Cancels(endingRide(r), last, now) {
			out = append(out, r.ID)
		}
	}
	return out
}

func slotDirections(slots []slotRow) map[uuid.UUID]string {
	m := map[uuid.UUID]string{}
	for _, sl := range slots {
		m[sl.ID] = sl.Direction
	}
	return m
}

func dirOfRide(r rideRow, dirs map[uuid.UUID]string) string {
	if r.SlotID != nil {
		if d, ok := dirs[*r.SlotID]; ok {
			return d
		}
	}
	return "outbound"
}

// slotDriverNames is "Ravi", or "your drivers" when weekdays differ.
func (s *Service) slotDriverNames(ctx context.Context, q querier, slots []slotRow) string {
	var ids []uuid.UUID
	for _, sl := range slots {
		if sl.DriverID != nil && !slices.Contains(ids, *sl.DriverID) {
			ids = append(ids, *sl.DriverID)
		}
	}
	switch len(ids) {
	case 0:
		return "Your driver"
	case 1:
		var name string
		if err := q.QueryRow(ctx, "select name from drivers where user_id = $1", ids[0]).Scan(&name); err != nil {
			return "Your driver"
		}
		return label(FirstName(name), "Your driver")
	}
	return "Your drivers"
}

// EndPreviewFor is series.end.preview: the rides the rider can choose as
// last and what each choice cancels; 409 wrong_status for a series that
// can't be ended here.
func (s *Service) EndPreviewFor(ctx context.Context, riderID, seriesID uuid.UUID) (EndPreview, error) {
	now := s.Clock.Now()
	out := EndPreview{Choices: []EndChoice{}, Reasons: []EndReason{}}
	if err := s.checkOwner(ctx, s.DB, riderID, seriesID); err != nil {
		return out, err
	}
	se, err := readSeries(ctx, s.DB, seriesID)
	if err != nil {
		return out, err
	}
	if !ending.CanEnd(se.Status) {
		return out, s.seriesError(ctx, endWrongStatus(se), seriesID)
	}
	slots, err := readSlots(ctx, s.DB, seriesID)
	if err != nil {
		return out, err
	}
	dirs := slotDirections(slots)
	rides, err := seriesRides(ctx, s.DB, seriesID, now, false)
	if err != nil {
		return out, err
	}
	for _, r := range rides {
		if ending.CheckLastRide(endingRide(r), now) != ending.OK {
			continue
		}
		p := r.PickupAt
		ids := cancelSet(rides, &p, now)
		out.Choices = append(out.Choices, EndChoice{LastRideBrief: s.lastRideBrief(r, dirOfRide(r, dirs), se.TimeZone),
			EndsOn: scheduling.FormatDate(r.LocalDate), RidesCancelled: ids, Cancels: ids, CancelCount: len(ids),
			ButtonLabel: "End after " + dayDate(r.LocalDate)})
	}
	nowIDs := cancelSet(rides, nil, now)
	out.Now = EndNowChoice{RidesCancelled: nowIDs, Cancels: nowIDs, CancelCount: len(nowIDs), ButtonLabel: "End now"}
	for _, code := range ending.EndReasons {
		out.Reasons = append(out.Reasons, EndReason{Code: code, Label: ending.EndReasonLabels[code]})
	}
	out.DriverName = s.slotDriverNames(ctx, s.DB, slots)
	who := out.DriverName
	if who == "Your drivers" {
		who = "Your drivers are"
	} else {
		who += " is"
	}
	out.Line = fmt.Sprintf("Choose your last ride. %s told right away.", who)
	out.PauseInstead = "Only away for a while? Pause instead"
	out.Series, err = s.seriesView(ctx, s.DB, seriesID)
	return out, err
}

func endWrongStatus(se seriesRow) *Error {
	switch se.Status {
	case "finding_driver":
		return errf(409, "wrong_status", "This request is still finding a driver. Cancel the request instead.")
	case "ended":
		return errf(409, "wrong_status", "This series has already ended.")
	}
	return errf(409, "wrong_status", "This series can't be ended.")
}

// lockForEnd locks every driver of the series' slots and of its booked
// rides from [from] on (in id order), then the series; errRetry when a
// driver changed in between.
func (s *Service) lockForEnd(ctx context.Context, tx pgx.Tx, seriesID uuid.UUID, from time.Time) (map[uuid.UUID]driverRow, seriesRow, error) {
	ids := func() ([]uuid.UUID, error) {
		rows, err := tx.Query(ctx, `select driver_id from series_slots where series_id = $1 and driver_id is not null
			union select driver_id from rides where series_id = $1 and driver_id is not null and pickup_at > $2
			  and status in ('assigned', 'on_the_way')`, seriesID, from)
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

func cleanReason(r string) *string {
	r = strings.TrimSpace(r)
	if r == "" {
		return nil
	}
	if len(r) > 200 {
		r = r[:200]
	}
	return &r
}

// EndSeries is series.end: with a last ride, ends_on is its date and every
// later ride is cancelled (the series stays active until then); with now,
// every ride ahead is cancelled and the series ends at once.
func (s *Service) EndSeries(ctx context.Context, riderID, seriesID uuid.UUID, req EndRequest) (EndResult, error) {
	now := s.Clock.Now()
	out := EndResult{RidesCancelled: []uuid.UUID{}}
	if req.LastRideID == nil && !req.Now {
		return out, errf(422, "not_a_future_ride", "Choose your last ride, or end now.")
	}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		out.RidesCancelled = out.RidesCancelled[:0]
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		locked, se, err := s.lockForEnd(ctx, tx, seriesID, now)
		if err != nil {
			return err
		}
		if !ending.CanEnd(se.Status) {
			return endWrongStatus(se)
		}
		slots, err := readSlots(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		dirs := slotDirections(slots)
		today := s.today(now)
		var last *rideRow
		if !req.Now {
			r, err := readRide(ctx, tx, *req.LastRideID)
			if noRows(err) || (err == nil && (r.SeriesID == nil || *r.SeriesID != se.ID)) {
				return errf(422, "not_a_future_ride", "That isn't a ride of this series.")
			}
			if err != nil {
				return err
			}
			switch ending.CheckLastRide(endingRide(r), now) {
			case ending.NotAFutureRide:
				return errf(422, "not_a_future_ride", "Choose a ride that is still ahead.")
			case ending.TooCloseToPickup:
				return &Error{Status: 409, Code: "too_close_to_pickup", Message: "That ride is less than 1 hour away. Choose a later one.",
					Extra: map[string]any{"cutoff_at": scheduling.ChangeCutoffAt(r.PickupAt, r.PickupAt)}}
			}
			last = &r
		}
		rides, err := seriesRides(ctx, tx, se.ID, now, true)
		if err != nil {
			return err
		}
		var lastPickup *time.Time
		if last != nil {
			lastPickup = &last.PickupAt
		}
		rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
		type coverNote struct {
			driver uuid.UUID
			r      rideRow
		}
		var covers []coverNote
		for _, r := range rides {
			if !ending.Cancels(endingRide(r), lastPickup, now) {
				continue
			}
			tag, err := tx.Exec(ctx, `update rides set status = 'cancelled', cancel_reason = 'series_ended', cancelled_at = $2,
					cancelled_by = 'rider', skip_reason = null, reminder_sent_at = null, version = version + 1, updated_at = $2
				where id = $1 and status = $3`, r.ID, now, r.Status)
			if err != nil {
				return err
			}
			if tag.RowsAffected() == 0 {
				return errRetry
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.cancelled", lifecycle.Cancelled,
				map[string]any{"by": "rider", "cancel_reason": ending.CancelReasonSeriesEnded, "driver_id": r.DriverID,
					"skip_reason": r.SkipReason}); err != nil {
				return err
			}
			if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
				return err
			}
			if r.DriverID != nil && r.Status == lifecycle.Assigned && r.IsCover {
				covers = append(covers, coverNote{*r.DriverID, r})
			}
			out.RidesCancelled = append(out.RidesCancelled, r.ID)
		}
		reason := cleanReason(req.Reason)
		data := map[string]any{"old_status": se.Status, "reason": reason, "rides_cancelled": len(out.RidesCancelled)}
		if last != nil {
			endsOn := last.LocalDate
			if _, err := tx.Exec(ctx, `update series set ends_on = $2, end_reason = $3, end_last_ride_id = $4, end_requested_at = $5,
					version = version + 1, updated_at = $5 where id = $1`, se.ID, endsOn, reason, last.ID, now); err != nil {
				return err
			}
			data["new_status"], data["ends_on"], data["last_ride_id"] = se.Status, scheduling.FormatDate(endsOn), last.ID
			if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.end_scheduled", data); err != nil {
				return err
			}
			// The series' slot offers close too: nobody takes on a
			// weekday of a series that is ending.
			if err := s.cancelSlotOffersTelling(ctx, tx, slots, now); err != nil {
				return err
			}
			out.EndsOn = ptr(scheduling.FormatDate(endsOn))
			b := s.lastRideBrief(*last, dirOfRide(*last, dirs), se.TimeZone)
			out.LastRide = &b
		} else {
			if _, err := tx.Exec(ctx, `update series set status = 'ended', ends_on = $2, end_reason = $3, end_last_ride_id = null,
					end_requested_at = $4, ended_at = $4, version = version + 1, updated_at = $4 where id = $1`, se.ID, today, reason, now); err != nil {
				return err
			}
			data["new_status"], data["ends_on"], data["now"] = "ended", scheduling.FormatDate(today), true
			if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.ended", data); err != nil {
				return err
			}
			if err := s.closeSeriesForEnd(ctx, tx, se, slots, &riderID, now); err != nil {
				return err
			}
			out.EndsOn, out.Ended = ptr(scheduling.FormatDate(today)), true
		}
		// The slot drivers, each with their own push.
		for _, d := range sortedIDs(mapKeys(locked)) {
			var mine []slotRow
			for _, sl := range slots {
				if sl.DriverID != nil && *sl.DriverID == d {
					mine = append(mine, sl)
				}
			}
			if len(mine) == 0 {
				continue
			}
			msg := fmt.Sprintf("%s has ended their commute.", rider)
			if last != nil {
				var lr *rideRow
				for i := len(rides) - 1; i >= 0; i-- {
					r := rides[i]
					if !r.PickupAt.After(last.PickupAt) && r.DriverID != nil && *r.DriverID == d &&
						(r.Status == lifecycle.Assigned || r.Status == lifecycle.OnTheWay) {
						lr = &rides[i]
						break
					}
				}
				if lr != nil {
					msg = fmt.Sprintf("%s's last ride with you is %s, %s. Your %s are free from then.", rider, dayDate(lr.LocalDate),
						s.localClock(lr.PickupAt, se.TimeZone), slotTimesLine(mine))
				}
			}
			payload := map[string]string{"series_id": se.ID.String()}
			if out.EndsOn != nil {
				payload["ends_on"] = *out.EndsOn
			}
			if err := s.push(ctx, tx, now, d, "series_ending", "Commute ending", msg, payload); err != nil {
				return err
			}
		}
		// Cover drivers holding later rides.
		for _, c := range covers {
			if err := s.push(ctx, tx, now, c.driver, "ride_cancelled", "Ride cancelled",
				fmt.Sprintf("%s has ended their commute. Your %s ride is cancelled.", rider, dayWord(c.r.LocalDate)), rideData(c.r)); err != nil {
				return err
			}
		}
		out.Series, err = s.seriesView(ctx, tx, se.ID)
		return err
	})
	return out, s.seriesError(ctx, err, seriesID)
}

// slotTimesLine is "Mon/Wed/Fri 08:30 and 18:30" for a driver's slots
// (or "Mon/Wed 08:30, Fri 09:30" when the days' times differ).
func slotTimesLine(slots []slotRow) string {
	byDay := map[int][]int{}
	var days []int
	for _, sl := range slots {
		if !slices.Contains(days, sl.Weekday) {
			days = append(days, sl.Weekday)
		}
		if !slices.Contains(byDay[sl.Weekday], sl.Pickup) {
			byDay[sl.Weekday] = append(byDay[sl.Weekday], sl.Pickup)
		}
	}
	slices.Sort(days)
	timesOf := func(w int) string {
		t := slices.Clone(byDay[w])
		slices.Sort(t)
		var parts []string
		for _, m := range t {
			parts = append(parts, scheduling.FormatClock(m))
		}
		switch len(parts) {
		case 0:
			return ""
		case 1:
			return parts[0]
		}
		return strings.Join(parts[:len(parts)-1], ", ") + " and " + parts[len(parts)-1]
	}
	var order []string
	group := map[string][]string{}
	for _, w := range days {
		t := timesOf(w)
		if _, ok := group[t]; !ok {
			order = append(order, t)
		}
		group[t] = append(group[t], shortDays[w])
	}
	var out []string
	for _, t := range order {
		out = append(out, strings.Join(group[t], "/")+" "+t)
	}
	return strings.Join(out, ", ")
}

// closeSeriesForEnd is what becoming ended does besides the status: slots
// inactive (their driver kept for history), a running or future pause
// closed, every live offer of the series (series, slot or ride) closed as
// cancelled with its interested drivers told.
func (s *Service) closeSeriesForEnd(ctx context.Context, tx pgx.Tx, se seriesRow, slots []slotRow, actor *uuid.UUID, now time.Time) error {
	if _, err := tx.Exec(ctx, "update series_slots set active = false where series_id = $1 and active", se.ID); err != nil {
		return err
	}
	// A running pause ends early; one not started yet is cancelled.
	if _, err := tx.Exec(ctx, `update series_pauses set closed_at = $2,
			ended_early_at = case when from_date <= $3 then $2 else ended_early_at end,
			cancelled_at = case when from_date > $3 then $2 else cancelled_at end
		where series_id = $1 and closed_at is null`, se.ID, now, s.today(now)); err != nil {
		return err
	}
	if err := s.cancelSlotOffersTelling(ctx, tx, slots, now); err != nil {
		return err
	}
	if err := s.cancelLiveOffers(ctx, tx, se, actor, now); err != nil {
		return err
	}
	// Any ride offer still open (a ride that wasn't cancelled: e.g. on the
	// way) has nothing left to offer.
	rows, err := tx.Query(ctx, `select distinct o.ride_id from offers o where o.series_id = $1 and o.kind = 'ride'
		and o.status in ('open', 'closing') and o.ride_id is not null`, se.ID)
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		r, err := readRide(ctx, tx, id)
		if err != nil {
			return err
		}
		if err := s.cancelRideOffers(ctx, tx, r, now); err != nil {
			return err
		}
	}
	return nil
}

// Keep is series.keep ("Keep my commute"): until the last ride starts, the
// end is undone and each cancelled ride comes back, to its slot driver when
// it still fits their day, else needs_driver with a one-ride offer.
func (s *Service) Keep(ctx context.Context, riderID, seriesID uuid.UUID) (KeepResult, error) {
	now := s.Clock.Now()
	out := KeepResult{RidesRestored: []uuid.UUID{}, RidesOffered: []uuid.UUID{}, RidesPaused: []uuid.UUID{}}
	err := s.retryTx(ctx, func(tx pgx.Tx) error {
		out.RidesRestored, out.RidesOffered, out.RidesPaused = out.RidesRestored[:0], out.RidesOffered[:0], out.RidesPaused[:0]
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		locked, se, err := s.lockForEnd(ctx, tx, seriesID, now)
		if err != nil {
			return err
		}
		if se.Status == "ended" {
			return errf(409, "already_ended", "This series has ended. Set up a new one.")
		}
		if se.EndsOn == nil {
			return errf(409, "no_end_scheduled", "There's no end to undo.")
		}
		if se.EndLastRideID != nil {
			lr, err := readRide(ctx, tx, *se.EndLastRideID)
			if err != nil {
				return err
			}
			// Until it starts (the rider is picked up).
			if lr.PickedUpAt != nil || lr.Status == lifecycle.Completed || lr.Status == lifecycle.RiderNoShow || lr.Status == lifecycle.Failed {
				return errf(409, "already_ended", "Your last ride has started. Set up a new series.")
			}
		} else if se.EndsOn.Before(s.today(now)) {
			return errf(409, "already_ended", "This series has ended. Set up a new one.")
		}
		if _, err := tx.Exec(ctx, `update series set ends_on = null, end_reason = null, end_last_ride_id = null, end_requested_at = null,
				version = version + 1, updated_at = $2 where id = $1`, se.ID, now); err != nil {
			return err
		}
		if err := event(ctx, tx, now, &riderID, "series", se.ID, "series.end_undone", map[string]any{
			"old_ends_on": scheduling.FormatDate(*se.EndsOn), "old_status": se.Status, "new_status": se.Status}); err != nil {
			return err
		}
		se.EndsOn, se.EndLastRideID = nil, nil
		pauses, err := readPauses(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		rows, err := tx.Query(ctx, "select "+rideCols+` from rides where series_id = $1 and status = 'cancelled'
			and cancel_reason = 'series_ended' and pickup_at > $2 order by pickup_at for update`, se.ID, now)
		if err != nil {
			return err
		}
		rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
		if err != nil {
			return err
		}
		for _, r := range rides {
			sl, err := slotOf(ctx, tx, r)
			if err != nil {
				return err
			}
			var d *driverRow
			if sl != nil && sl.DriverID != nil {
				if dr, ok := locked[*sl.DriverID]; ok && dr.live(s.today(now)) {
					d = &dr
				}
			}
			c, err := s.rideContext(ctx, tx, r)
			if err != nil {
				return err
			}
			fits := false
			if d != nil {
				fit, err := s.fitRide(ctx, tx, *d, r, c, r.PickupAt)
				if err != nil {
					return err
				}
				fits = fit.Fits
			}
			decision := ending.RestoreDecision(endingRide(r), now, inAnyPause(pauses, r.LocalDate), d != nil, fits)
			restore := func(status, set string, args ...any) (bool, error) {
				q := `update rides set status = '` + status + `', cancel_reason = null, cancelled_at = null, cancelled_by = null,
					reminder_sent_at = null, version = version + 1, updated_at = $2` + set + ` where id = $1 and status = 'cancelled'`
				return s.tryUpdate(ctx, tx, q, append([]any{r.ID, now}, args...)...)
			}
			switch decision {
			case ending.StayCancelled:
				continue
			case ending.BackPaused:
				if _, err := restore("skipped", ", skip_reason = 'pause', driver_id = null"); err != nil {
					return err
				}
				if err := rideEvent(ctx, tx, now, &riderID, r, "ride.restored", lifecycle.Skipped, map[string]any{"skip_reason": "pause"}); err != nil {
					return err
				}
				out.RidesPaused = append(out.RidesPaused, r.ID)
				continue
			case ending.BackAssigned:
				ok, err := restore("assigned", ", driver_id = $3", d.ID)
				if err != nil {
					return err
				}
				if ok {
					if err := rideEvent(ctx, tx, now, &riderID, r, "ride.restored", lifecycle.Assigned, map[string]any{"driver_id": d.ID}); err != nil {
						return err
					}
					out.RidesRestored = append(out.RidesRestored, r.ID)
					continue
				}
			}
			var prev *uuid.UUID
			if sl != nil && sl.DriverID != nil {
				prev = sl.DriverID
			} else if r.DriverID != nil {
				prev = r.DriverID
			}
			if _, err := restore("needs_driver", ", driver_id = null, previous_driver_id = coalesce($3, previous_driver_id)", prev); err != nil {
				return err
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.restored", lifecycle.NeedsDriver, map[string]any{"fits": false, "slot_driver_id": prev}); err != nil {
				return err
			}
			r, err = lockRide(ctx, tx, r.ID)
			if err != nil {
				return err
			}
			if err := s.reoffer(ctx, tx, r, c, now, true); err != nil {
				return err
			}
			out.RidesOffered = append(out.RidesOffered, r.ID)
		}
		rider := s.seriesRiderFirst(ctx, tx, se.RiderID)
		slots, err := readSlots(ctx, tx, se.ID)
		if err != nil {
			return err
		}
		for _, id := range sortedIDs(mapKeys(locked)) {
			var mine []int
			for _, sl := range slots {
				if sl.DriverID != nil && *sl.DriverID == id && !slices.Contains(mine, sl.Weekday) {
					mine = append(mine, sl.Weekday)
				}
			}
			if len(mine) == 0 {
				continue
			}
			slices.Sort(mine)
			var names []string
			for _, w := range mine {
				names = append(names, shortDays[w])
			}
			if err := s.push(ctx, tx, now, id, "series_kept", "Commute continues",
				fmt.Sprintf("%s is keeping their commute. Your %s rides continue.", rider, strings.Join(names, "/")),
				map[string]string{"series_id": se.ID.String()}); err != nil {
				return err
			}
		}
		out.Series, err = s.seriesView(ctx, tx, se.ID)
		return err
	})
	return out, s.seriesError(ctx, err, seriesID)
}

// EndDueSeries is the sweeper's end_series task: a series whose last
// ride's date is before today becomes ended (ended_at set, slots inactive
// with their driver kept, any pause closed, live offers closed).
// Conditional on the status, so repeats change nothing. The rider isn't
// told (they chose it).
func (s *Service) EndDueSeries(ctx context.Context) (int, error) {
	now := s.Clock.Now()
	today := s.today(now)
	rows, err := s.DB.Query(ctx, `select id from series where ends_on is not null and ends_on < $1
		and status in ('active', 'paused', 'no_driver_found') order by id`, today)
	if err != nil {
		return 0, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return 0, err
	}
	n := 0
	for _, id := range ids {
		err := s.retryTx(ctx, func(tx pgx.Tx) error {
			_, se, err := s.lockForEnd(ctx, tx, id, now)
			if err != nil {
				return err
			}
			if !ending.DueToEnd(se.Status, se.EndsOn, today) {
				return nil
			}
			tag, err := tx.Exec(ctx, `update series set status = 'ended', ended_at = $2, version = version + 1, updated_at = $2
				where id = $1 and status = $3`, se.ID, now, se.Status)
			if err != nil {
				return err
			}
			if tag.RowsAffected() == 0 {
				return nil
			}
			if err := event(ctx, tx, now, nil, "series", se.ID, "series.ended", map[string]any{
				"old_status": se.Status, "new_status": "ended", "ends_on": scheduling.FormatDate(*se.EndsOn), "reason": se.EndReason}); err != nil {
				return err
			}
			// Anything still booked after the end (made before it) is cancelled.
			late, err := tx.Query(ctx, "select "+rideCols+` from rides where series_id = $1 and local_date > $2
				and status in ('assigned', 'needs_driver') order by pickup_at for update`, se.ID, *se.EndsOn)
			if err != nil {
				return err
			}
			list, err := pgx.CollectRows(late, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
			if err != nil {
				return err
			}
			for _, r := range list {
				if _, err := tx.Exec(ctx, `update rides set status = 'cancelled', cancel_reason = 'series_ended', cancelled_at = $2,
						cancelled_by = 'rider', version = version + 1, updated_at = $2 where id = $1`, r.ID, now); err != nil {
					return err
				}
				if err := rideEvent(ctx, tx, now, nil, r, "ride.cancelled", lifecycle.Cancelled,
					map[string]any{"cancel_reason": ending.CancelReasonSeriesEnded}); err != nil {
					return err
				}
			}
			slots, err := readSlots(ctx, tx, se.ID)
			if err != nil {
				return err
			}
			if err := s.closeSeriesForEnd(ctx, tx, se, slots, nil, now); err != nil {
				return err
			}
			n++
			return nil
		})
		if err != nil {
			s.log().Error("end_series", "series", id, "err", err)
			return n, err
		}
	}
	return n, nil
}

// SetUsualPayment is series.set_usual_payment: upi or cash, shown to the
// drivers on their ride cards. 409 ended.
func (s *Service) SetUsualPayment(ctx context.Context, riderID, seriesID uuid.UUID, method string) (SeriesView, error) {
	method = normaliseMark(method)
	if method != "upi" && method != "cash" {
		return SeriesView{}, errf(422, "bad_payment_method", "Choose upi or cash.")
	}
	now := s.Clock.Now()
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		if err := s.checkOwner(ctx, tx, riderID, seriesID); err != nil {
			return err
		}
		se, err := lockSeries(ctx, tx, seriesID)
		if err != nil {
			return err
		}
		if se.Status == "ended" {
			return errf(409, "ended", "This series has ended.")
		}
		if se.UsualPayment == method {
			return nil
		}
		if _, err := tx.Exec(ctx, "update series set usual_payment = $2, version = version + 1, updated_at = $3 where id = $1",
			se.ID, method, now); err != nil {
			return err
		}
		// The rider's default for new series follows the latest choice.
		if _, err := tx.Exec(ctx, "update riders set usual_payment = $2 where user_id = $1", riderID, method); err != nil {
			return err
		}
		return event(ctx, tx, now, &riderID, "series", se.ID, "series.usual_payment_changed",
			map[string]any{"old": se.UsualPayment, "new": method})
	})
	if err != nil {
		return SeriesView{}, s.seriesError(ctx, err, seriesID)
	}
	return s.seriesView(ctx, s.DB, seriesID)
}

// cancelSlotOffersTelling closes the slots' live slot offers as cancelled
// and tells their interested drivers.
func (s *Service) cancelSlotOffersTelling(ctx context.Context, tx pgx.Tx, slots []slotRow, now time.Time) error {
	for _, sl := range slots {
		rows, err := tx.Query(ctx, `select distinct rr.driver_id from offer_recipients rr join offers o on o.id = rr.offer_id
			where o.kind = 'slot' and o.slot_id = $1 and o.status in ('open', 'closing')
			  and rr.interested_at is not null and rr.withdrawn_at is null and rr.result is null`, sl.ID)
		if err != nil {
			return err
		}
		drivers, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
		if err != nil {
			return err
		}
		if err := s.cancelSlotOffers(ctx, tx, sl.ID, now); err != nil {
			return err
		}
		for _, d := range sortedIDs(drivers) {
			if err := s.push(ctx, tx, now, d, "offer_withdrawn", "Request withdrawn", "The rider no longer needs this ride.",
				map[string]string{"series_id": sl.SeriesID.String(), "slot_id": sl.ID.String()}); err != nil {
				return err
			}
		}
	}
	return nil
}
