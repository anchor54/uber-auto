package integration

// R3 edge cases (spec "Edge cases" table, Backend errors, Rider flow rules)
// that can be checked through the API and the database. Contract:
// r3_helpers_test.go.

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

// Skip both rides of Wed 18 Nov at 07:31: the 08:30 is past the cutoff, so
// the call is refused, lists it, and skips nothing.
// SPEC-AMBIGUITY: rides.skip with a mix of rides before and past the cutoff
// is treated as all-or-nothing (one transaction); the app never sends it.
func TestR3_Edge_SkipIsAllOrNothing(t *testing.T) {
	w := startR3(t)
	out := w.rideID(t, "2026-11-18", "outbound")
	ret := w.rideID(t, "2026-11-18", "return")
	w.setLocal(t, "2026-11-18", 7, 31)

	r := w.skip(t, "Priya", out, ret)
	expectErrorWithState(t, r, http.StatusConflict, "too_close_to_pickup")
	if !strings.Contains(string(r.Body), out) {
		t.Errorf("too_close_to_pickup does not list the 08:30 ride: %s", r.Body)
	}
	w.expectRideStatus(t, out, "assigned")
	w.expectRideStatus(t, ret, "assigned")

	expectStatus(t, w.skip(t, "Priya", ret), http.StatusOK)
	x := w.expectRideStatus(t, ret, "skipped")
	expectSkipReason(t, x, "rider")
	w.expectRideStatus(t, out, "assigned")
}

// Skipping an already skipped ride -> 409 wrong_status; changing the time of
// a skipped ride -> 409 wrong_status.
func TestR3_Edge_WrongStatus(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	w.skipOK(t, id)
	expectErrorWithState(t, w.skip(t, "Priya", id), http.StatusConflict, "wrong_status")
	expectErrorWithState(t, w.change(t, "Priya", id, "08:45", true), http.StatusConflict, "wrong_status")
	w.expectRideTime(t, w.expectRideStatus(t, id, "skipped"), "pickup_at", r3Local("2026-11-18", 8, 30))

	t.Run("unskip a ride that isn't skipped", func(t *testing.T) {
		other := w.rideID(t, "2026-11-20", "outbound")
		expectError(t, w.unskipPreview(t, "Priya", other), http.StatusConflict, "not_rider_skipped")
		expectError(t, w.unskip(t, "Priya", other, true), http.StatusConflict, "not_rider_skipped")
	})
}

// Skipping a needs_driver ride closes its open one-ride offer (cancelled).
func TestR3_Edge_SkipClosesOpenOffer(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	expectStatus(t, w.change(t, "Priya", id, "09:30", true), http.StatusOK)
	off := w.expectOneRideOffer(t, id)

	w.skipOK(t, id)
	x := w.expectRideStatus(t, id, "skipped")
	expectSkipReason(t, x, "rider")
	w.expectNoOpenRideOffer(t, id)
	for _, o := range w.rideOffers(t, id) {
		if o.ID == off.ID && o.Outcome != "cancelled" {
			t.Errorf("offer outcome %q after the skip, want cancelled", o.Outcome)
		}
	}
	// The window closing later picks nobody.
	w.markInterestedIfOpen(t, "Suresh", off.ID)
	w.Advance(t, 5*time.Minute)
	w.Sweep(t)
	w.expectRideStatus(t, id, "skipped")
}

// markInterestedIfOpen tries mark-interested and ignores a refusal (the offer
// may already be closed).
func (w *r3world) markInterestedIfOpen(t *testing.T, driver, offerID string) {
	t.Helper()
	w.as(t, driver).Do(t, http.MethodPost, pathMarkInterested(offerID), nil)
}

// 422 bad_time for times that aren't times.
func TestR3_Edge_BadTime(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	for _, bad := range []string{"25:00", "08:61", "abc", ""} {
		expectError(t, w.changePreview(t, "Priya", id, bad), http.StatusUnprocessableEntity, "bad_time")
		expectError(t, w.change(t, "Priya", id, bad, true), http.StatusUnprocessableEntity, "bad_time")
		expectError(t, w.slotsPreview(t, "Priya", []int{3}, "outbound", bad), http.StatusUnprocessableEntity, "bad_time")
	}
	w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
}

// Arrive-by slot: the server works out pickup = arrival - trip - 10 min,
// rounded down to 5 minutes: 09:45 - 51 - 10 = 08:44 -> 08:40.
// SPEC-AMBIGUITY: the arrival is sent as {"arrive_by": "HH:MM"}.
func TestR3_Edge_ArriveBy(t *testing.T) {
	w := startR3(t)
	w.exec(t, `UPDATE series_slots SET timing = 'arrive_by', arrive_by_time = '09:30'
		WHERE series_id = $1 AND weekday = 3 AND direction = 'outbound'`, w.seriesID)
	id := w.rideID(t, "2026-11-18", "outbound")
	want := r3Local("2026-11-18", 8, 40)

	p := w.post(t, "Priya", pathR3ChangeTimePreview(id), map[string]any{"arrive_by": "09:45"})
	expectStatus(t, p, http.StatusOK)
	if got := timeOf(t, p, "pickup_at"); !got.Equal(want) {
		t.Errorf("preview pickup_at %s, want 08:40", got.In(ist))
	}
	if !fitsOf(t, p) {
		t.Errorf("arrive-by 09:45 doesn't fit: %s", p.Body)
	}
	expectStatus(t, w.post(t, "Priya", pathR3ChangeTime(id), map[string]any{"arrive_by": "09:45", "confirm_driver_change": false}), http.StatusOK)
	x := w.expectRide(t, id, "assigned", "Ravi", want)
	expectRiderChanged(t, x, true)
}

// A change to a date not generated yet (more than 14 days away) creates that
// ride row early; when generation reaches the date nothing is overwritten.
// SPEC-AMBIGUITY: the ride has no id yet, so the date endpoints
// (series/{id}/dates/{date}/change-time, rides.skip by series + date) are
// this suite's choice.
func TestR3_Edge_ChangeDateNotGeneratedYet(t *testing.T) {
	w := startR3(t)
	if _, ok := w.maybeRideID(t, "2026-12-09", "outbound"); ok {
		t.Fatal("9 Dec already generated at 16 Nov")
	}

	p := w.post(t, "Priya", pathR3DateChangeTimePreview(w.seriesID, "2026-12-09"),
		map[string]any{"direction": "outbound", "pickup_time": "08:45"})
	expectStatus(t, p, http.StatusOK)
	if !fitsOf(t, p) {
		t.Errorf("9 Dec 08:45 doesn't fit: %s", p.Body)
	}
	r := w.post(t, "Priya", pathR3DateChangeTime(w.seriesID, "2026-12-09"),
		map[string]any{"direction": "outbound", "pickup_time": "08:45", "confirm_driver_change": false})
	expectStatus(t, r, http.StatusOK)
	moved := w.rideID(t, "2026-12-09", "outbound")
	x := w.expectRide(t, moved, "assigned", "Ravi", r3Local("2026-12-09", 8, 45))
	expectRiderChanged(t, x, true)

	r = w.post(t, "Priya", pathR3Skip, map[string]any{"series_id": w.seriesID, "date": "2026-12-11", "directions": []string{"return"}})
	expectStatus(t, r, http.StatusOK)
	skipped := w.rideID(t, "2026-12-11", "return")
	x = w.expectRideStatus(t, skipped, "skipped")
	expectSkipReason(t, x, "rider")
	expectRiderChanged(t, x, true)
	if _, ok := w.maybeRideID(t, "2026-12-11", "outbound"); ok {
		t.Error("skipping the 11 Dec return created the outbound row too")
	}

	w.setLocal(t, "2026-11-27", 2, 0) // horizon reaches 11 Dec
	w.Sweep(t)
	if id := w.rideID(t, "2026-12-09", "outbound"); id != moved {
		t.Errorf("9 Dec outbound row replaced: %s, want %s", id, moved)
	}
	w.expectRide(t, moved, "assigned", "Ravi", r3Local("2026-12-09", 8, 45))
	x = w.expectRideStatus(t, w.rideID(t, "2026-12-11", "return"), "skipped")
	expectSkipReason(t, x, "rider")
	w.expectRide(t, w.rideID(t, "2026-12-11", "outbound"), "assigned", "Ravi", r3Local("2026-12-11", 8, 30))
	w.expectRide(t, w.rideID(t, "2026-12-09", "return"), "assigned", "Ravi", r3Local("2026-12-09", 18, 30))
}

// A weekday change moves only rides still before the cutoff: at Wed 07:45,
// every Wednesday -> 08:15 leaves today's 08:30 alone (cutoff 07:15).
func TestR3_Edge_WeekdayChangeSkipsRidesPastCutoff(t *testing.T) {
	w := startR3(t)
	today := w.rideID(t, "2026-11-18", "outbound")
	w.setLocal(t, "2026-11-18", 7, 45)

	p := w.slotsPreview(t, "Priya", []int{3}, "outbound", "08:15")
	expectStatus(t, p, http.StatusOK)
	if res := weekdayResults(t, p)[3]; strOf(res, "first_date") != "2026-11-25" {
		t.Errorf("first_date %q, want 2026-11-25", strOf(res, "first_date"))
	}
	expectStatus(t, w.slotsChange(t, "Priya", []int{3}, "outbound", "08:15", false), http.StatusOK)
	w.expectRide(t, today, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
	w.expectRide(t, w.rideID(t, "2026-11-25", "outbound"), "assigned", "Ravi", r3Local("2026-11-25", 8, 15))
}

// A weekday change leaves a rider-skipped date skipped at its own time, both
// when it fits and when it doesn't (not skipped -> needs_driver only).
func TestR3_Edge_WeekdayChangeLeavesSkippedRide(t *testing.T) {
	for _, tc := range []struct {
		name, time string
		confirm    bool
	}{{"fits", "08:15", false}, {"doesn't fit", "09:30", true}} {
		t.Run(tc.name, func(t *testing.T) {
			w := startR3(t)
			d25 := w.rideID(t, "2026-11-25", "outbound")
			w.skipOK(t, d25)
			expectStatus(t, w.slotsChange(t, "Priya", []int{3}, "outbound", tc.time, tc.confirm), http.StatusOK)
			x := w.expectRideStatus(t, d25, "skipped")
			expectSkipReason(t, x, "rider")
			w.expectRideTime(t, x, "pickup_at", r3Local("2026-11-25", 8, 30))
		})
	}
}

// Changing a weekday back to its old time after the driver was cleared: a
// new slot offer; the old driver can say they're interested like anyone else.
func TestR3_Edge_WeekdayBackToOldTime(t *testing.T) {
	w := startR3(t)
	slotID := w.wedTo0930(t)
	for i := 0; i < 3; i++ {
		w.Advance(t, 15*time.Minute)
		w.Sweep(t)
	}
	if n := len(w.slotOffers(t, slotID)); n != 3 {
		t.Fatalf("%d slot offer rounds before the change back, want 3", n)
	}

	expectStatus(t, w.slotsChange(t, "Priya", []int{3}, "outbound", "08:30", true), http.StatusOK)
	w.Sweep(t)
	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" || s.DriverID != "" {
		t.Errorf("WED slot %+v, want 08:30 with no driver yet", s)
	}
	offs := w.slotOffers(t, slotID)
	if len(offs) != 4 || offs[3].Status != "open" || offs[3].Round != 1 {
		t.Fatalf("slot offers %+v, want a new open round-1 offer", offs)
	}
	if _, ok := w.recipients(t, offs[3].ID)[w.uid("Ravi")]; !ok {
		t.Error("Ravi is not a recipient of the new slot offer")
	}
	w.markInterested(t, "Ravi", offs[3].ID)
	w.Advance(t, 15*time.Minute)
	w.Sweep(t)
	if s := w.slot(t, 3, "outbound"); s.DriverID != w.uid("Ravi") {
		t.Errorf("WED slot %+v, want Ravi again", s)
	}
	w.expectRide(t, w.rideID(t, "2026-11-25", "outbound"), "assigned", "Ravi", r3Local("2026-11-25", 8, 30))
}

// A return ride is changed on its own; the morning ride is untouched.
func TestR3_Edge_ReturnRideOnItsOwn(t *testing.T) {
	w := startR3(t)
	ret := w.rideID(t, "2026-11-18", "return")
	expectStatus(t, w.change(t, "Priya", ret, "19:00", false), http.StatusOK)
	w.Sweep(t)
	w.expectRide(t, ret, "assigned", "Ravi", r3Local("2026-11-18", 19, 0))
	w.expectRide(t, w.rideID(t, "2026-11-18", "outbound"), "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
	w.expectPushWith(t, "Ravi", pushR3Moved, "19:00")
}

// Undo a skip on the driver's weekly day off: the fit check fails.
func TestR3_Edge_UndoSkipOnDayOff(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-20", "outbound")
	w.skipOK(t, id)
	w.exec(t, `UPDATE drivers SET day_off = 5, day_off_set = true WHERE user_id = $1`, w.uid("Ravi"))
	p := w.unskipPreview(t, "Priya", id)
	expectStatus(t, p, http.StatusOK)
	if fitsOf(t, p) {
		t.Errorf("undo on Ravi's day off fits: %s", p.Body)
	}
	expectError(t, w.unskip(t, "Priya", id, false), http.StatusConflict, "needs_confirmation")
}

// Undo a skip is refused after the cutoff.
func TestR3_Edge_UndoSkipCutoff(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-20", "outbound")
	w.skipOK(t, id)
	w.setLocal(t, "2026-11-20", 7, 30)
	expectErrorWithState(t, w.unskipPreview(t, "Priya", id), http.StatusConflict, "too_close_to_pickup")
	expectErrorWithState(t, w.unskip(t, "Priya", id, true), http.StatusConflict, "too_close_to_pickup")
	w.expectRideStatus(t, id, "skipped")
}

// A ride skipped by a pause can't be undone one by one.
func TestR3_Edge_UnskipPauseSkippedRide(t *testing.T) {
	w := startR3(t)
	w.pauseOK(t, "2026-11-23", "2026-12-07")
	id := w.rideID(t, "2026-11-25", "outbound")
	expectError(t, w.unskip(t, "Priya", id, true), http.StatusConflict, "not_rider_skipped")
	x := w.expectRideStatus(t, id, "skipped")
	expectSkipReason(t, x, "pause")
}

// Pause starting today with a ride in 30 minutes: that ride stays booked; the
// rest of the range is paused.
func TestR3_Edge_PauseStartingTodayKeepsRidePastCutoff(t *testing.T) {
	w := startR3(t)
	w.setLocal(t, "2026-11-18", 8, 0)
	m := w.pauseOK(t, "2026-11-18", "2026-11-23")
	if n := countOf(t, m, "rides_skipped"); n != 3 {
		t.Errorf("rides_skipped %d, want 3 (18 Nov return, 20 Nov x 2)", n)
	}
	w.expectRide(t, w.rideID(t, "2026-11-18", "outbound"), "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
	for _, k := range [][2]string{{"2026-11-18", "return"}, {"2026-11-20", "outbound"}, {"2026-11-20", "return"}} {
		x := w.expectRideStatus(t, w.rideID(t, k[0], k[1]), "skipped")
		expectSkipReason(t, x, "pause")
	}
	w.expectRide(t, w.rideID(t, "2026-11-23", "outbound"), "assigned", "Ravi", r3Local("2026-11-23", 8, 30))

	t.Run("cancel after it started", func(t *testing.T) {
		expectError(t, w.cancelPause(t, "Priya"), http.StatusConflict, "already_started")
	})
}

// Pause range rules: from today or later; back on at least one day after the
// start and at most 90 days later.
func TestR3_Edge_PauseRanges(t *testing.T) {
	w := startR3(t)
	for _, c := range [][2]string{
		{"2026-11-15", "2026-11-20"}, // starts yesterday
		{"2026-11-23", "2026-11-23"}, // back on = start
		{"2026-11-23", "2026-11-20"}, // back on before start
		{"2026-11-23", istDay("2026-11-23", 91)},
	} {
		expectError(t, w.pause(t, "Priya", c[0], c[1]), http.StatusUnprocessableEntity, "bad_range")
	}
	if n := len(w.pauses(t)); n != 0 {
		t.Fatalf("%d pauses after refused ranges", n)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND status = 'skipped'`, w.seriesID); n != 0 {
		t.Errorf("%d rides skipped by refused pauses", n)
	}
	w.pauseOK(t, "2026-11-23", istDay("2026-11-23", 90))

	t.Run("from today", func(t *testing.T) {
		w2 := startR3(t)
		w2.pauseOK(t, "2026-11-16", "2026-11-17")
		x := w2.expectRideStatus(t, w2.rideID(t, "2026-11-16", "return"), "skipped")
		expectSkipReason(t, x, "pause")
	})
}

// series.pause on a series that isn't active -> 409 wrong_status.
func TestR3_Edge_PauseWrongStatus(t *testing.T) {
	w := startR3(t)
	w.exec(t, `UPDATE series SET status = 'ended' WHERE id = $1`, w.seriesID)
	expectErrorWithState(t, w.pause(t, "Priya", "2026-11-23", "2026-11-30"), http.StatusConflict, "wrong_status")
}

// end_pause rules: no pause -> 409 no_pause; on the last day, back-on not
// before the current one -> 422 bad_range; back-on today -> 422 bad_range.
func TestR3_Edge_EndPauseRules(t *testing.T) {
	w := startR3(t)
	expectError(t, w.endPause(t, "Priya", "2026-11-30"), http.StatusConflict, "no_pause")

	w.pauseOK(t, "2026-11-23", "2026-12-07")
	w.setLocal(t, "2026-12-06", 10, 0) // the pause's last day
	expectError(t, w.endPause(t, "Priya", "2026-12-07"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.endPause(t, "Priya", "2026-12-06"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.endPause(t, "Priya", "2026-12-14"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.cancelPause(t, "Priya"), http.StatusConflict, "already_started")
	ps := w.pauses(t)
	if len(ps) != 1 || ps[0].BackOn != "2026-12-07" || ps[0].EndedEarly || ps[0].Cancelled {
		t.Errorf("series_pauses %+v after refused calls, want unchanged", ps)
	}
}

// Pause while a ride's one-ride offer runs: the ride is skipped and its offer
// closes with outcome cancelled. Pause while a slot offer runs: allowed.
func TestR3_Edge_PauseWhileOffersRun(t *testing.T) {
	t.Run("one-ride offer", func(t *testing.T) {
		w := startR3(t)
		id := w.rideID(t, "2026-11-18", "outbound")
		expectStatus(t, w.change(t, "Priya", id, "09:30", true), http.StatusOK)
		off := w.expectOneRideOffer(t, id)
		w.pauseOK(t, "2026-11-18", "2026-11-23")
		x := w.expectRideStatus(t, id, "skipped")
		expectSkipReason(t, x, "pause")
		w.expectNoOpenRideOffer(t, id)
		for _, o := range w.rideOffers(t, id) {
			if o.ID == off.ID && o.Outcome != "cancelled" {
				t.Errorf("offer outcome %q, want cancelled", o.Outcome)
			}
		}
	})
	t.Run("slot offer", func(t *testing.T) {
		w := startR3(t)
		w.wedTo0930(t)
		w.pauseOK(t, "2026-11-18", "2026-11-23")
		x := w.expectRideStatus(t, w.rideID(t, "2026-11-18", "outbound"), "skipped")
		expectSkipReason(t, x, "pause")
		w.expectNoOpenRideOffer(t, w.rideID(t, "2026-11-18", "outbound"))
		w.expectRideStatus(t, w.rideID(t, "2026-11-25", "outbound"), "needs_driver")
	})
}

// schedule.month: each date's rides with time, driver, state; pauses.
func TestR3_Edge_ScheduleMonth(t *testing.T) {
	w := startR3(t)
	skipped := w.rideID(t, "2026-11-18", "outbound")
	w.skipOK(t, skipped)
	w.pauseOK(t, "2026-11-23", "2026-12-07")

	r := w.as(t, "Priya").Do(t, http.MethodGet, pathR3Schedule(w.seriesID, "2026-11"), nil)
	expectStatus(t, r, http.StatusOK)
	v := anyJSON(t, r)
	if o := findObj(v, skipped); o == nil || strOf(o, "status") != "skipped" {
		t.Errorf("schedule doesn't show 18 Nov skipped: %s", r.Body)
	}
	booked := w.rideID(t, "2026-11-20", "outbound")
	if o := findObj(v, booked); o == nil || strOf(o, "status") != "assigned" || !strings.Contains(string(mustJSON(t, o)), "Ravi") {
		t.Errorf("schedule doesn't show 20 Nov booked with Ravi: %v", o)
	}
	if p, ok := findKey(v, "pauses"); !ok || !strings.Contains(string(mustJSON(t, p)), "2026-11-23") {
		t.Errorf("schedule has no pause from 2026-11-23: %s", r.Body)
	}

	r = w.as(t, "Priya").Do(t, http.MethodGet, pathR3Schedule(w.seriesID, "2026-12"), nil)
	expectStatus(t, r, http.StatusOK)
	if o := findObj(anyJSON(t, r), w.rideID(t, "2026-12-02", "outbound")); o == nil || strOf(o, "status") != "skipped" {
		t.Errorf("December schedule doesn't show 2 Dec paused: %s", r.Body)
	}
}
