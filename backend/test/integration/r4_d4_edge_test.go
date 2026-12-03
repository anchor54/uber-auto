package integration

// R4+D4 edge cases: leave rules, shortening, too-late limits, crashed and
// late sweepers, "Not for me", cover give-up, day-off change with nothing to
// release, and leave days as clashes in R1's pick and R3's fit check.
// Contract: r4_d4_helpers_test.go.

import (
	"net/http"
	"testing"

	"commute-backend/internal/testkit"
)

// D4.1 rules: from today; at most 30 days; to >= from.
//
// SPEC-AMBIGUITY: "at most 30 days per leave" is read as 30 calendar days
// counting both ends (17 Nov .. 16 Dec is allowed, .. 17 Dec is not).
func TestD4_LeaveRangeRules(t *testing.T) {
	w := startR4(t)
	expectError(t, w.leaveAdd(t, "Ravi", "2026-11-15", "2026-11-18"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.leaveAdd(t, "Ravi", "2026-11-20", "2026-11-18"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.leaveAdd(t, "Ravi", "2026-11-17", "2026-12-17"), http.StatusUnprocessableEntity, "bad_range")
	expectError(t, w.post(t, "Ravi", pathD4LeavePreview, leaveBody("2026-11-15", "2026-11-18")),
		http.StatusUnprocessableEntity, "bad_range")
	if n := w.count(t, `SELECT count(*) FROM driver_leave`); n != 0 {
		t.Fatalf("%d leave rows after refused requests", n)
	}
	w.expectAssigned(t, w.priyaWed(t), "Ravi", false)
	// Today is allowed (today's rides are already past: none affected).
	w.leaveAddOK(t, "Ravi", "2026-11-16", "2026-11-16")
	w.leaveAddOK(t, "Ravi", "2026-11-17", "2026-12-16")
}

// Riders can't call driver endpoints.
func TestD4_RoleChecks(t *testing.T) {
	w := startR4(t)
	expectStatus(t, w.leaveAdd(t, "Priya", wed18, wed18), http.StatusForbidden)
	expectStatus(t, w.as(t, "Priya").Do(t, http.MethodGet, pathD4Leave, nil), http.StatusForbidden)
	expectStatus(t, w.as(t, "Priya").Do(t, http.MethodGet, pathD4RegularDays, nil), http.StatusForbidden)
	expectStatus(t, w.post(t, "Priya", pathD4DayOffChange, map[string]any{"day_off": 5}), http.StatusForbidden)
	if n := w.count(t, `SELECT count(*) FROM driver_leave`); n != 0 {
		t.Errorf("a rider created %d leave rows", n)
	}
}

// D4.3: regular_days.get lists each rider's slots and the day off.
func TestD4_RegularDays(t *testing.T) {
	w := startR4(t)
	r := w.as(t, "Ravi").Do(t, http.MethodGet, pathD4RegularDays, nil)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	if d, ok := m["day_off"]; !ok || num(t, d, "day_off") != 7 {
		t.Errorf("day_off %v, want 7", m["day_off"])
	}
	for _, s := range []string{w.seriesSlotID(t, w.seriesID, 1), w.seriesSlotID(t, w.seriesID, 3),
		w.seriesSlotID(t, w.seriesID, 5), w.seriesSlotID(t, w.ankitSeries, 2)} {
		if !containsString(r.Body, s) {
			t.Errorf("regular_days lacks slot %s: %s", s, r.Body)
		}
	}
	if !containsString(r.Body, "Priya") || !containsString(r.Body, "Ankit") {
		t.Errorf("regular_days lacks rider names: %s", r.Body)
	}
	if containsString(r.Body, w.seriesSlotID(t, w.kavyaSeries, 3)) {
		t.Errorf("regular_days lists Anil's slot: %s", r.Body)
	}
}

// D4.1: rides within 15 minutes of pickup (or on the way) are left out.
func TestD4_LeaveLeavesOutRidesWithin15Minutes(t *testing.T) {
	w := startR4(t)
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	w.setAt(18, 8, 20)
	_, resp := w.leaveAddOK(t, "Ravi", wed18, wed18)
	if got := idsUnder(resp, "rides"); contains(got, pr) || !contains(got, ak) {
		t.Errorf("leave.add rides %v, want Ankit's only", got)
	}
	w.expectAssigned(t, pr, "Ravi", false)
	w.expectNoOpenRideOffer(t, pr)
	w.expectNeedsDriver(t, ak)
	w.expectOneRideOffer(t, ak)
}

// Cancelling twice, or a leave that is over -> 409 already_ended.
func TestD4_CancelLeaveAlreadyEnded(t *testing.T) {
	w := startR4(t)
	id, _ := w.leaveAddOK(t, "Ravi", wed18, wed18)
	expectStatus(t, w.leaveCancel(t, "Ravi", id), http.StatusOK)
	expectError(t, w.leaveCancel(t, "Ravi", id), http.StatusConflict, "already_ended")

	past, _ := w.leaveAddOK(t, "Ravi", "2026-11-17", "2026-11-17")
	w.setAt(19, 10, 0)
	expectError(t, w.leaveCancel(t, "Ravi", past), http.StatusConflict, "already_ended")
	expectError(t, w.leaveShorten(t, "Ravi", past, "2026-11-17"), http.StatusConflict, "already_ended")
	// Another driver's leave is not theirs to change.
	own, _ := w.leaveAddOK(t, "Ravi", "2026-11-25", "2026-11-25")
	expectStatus(t, w.leaveCancel(t, "Suresh", own), http.StatusForbidden, http.StatusNotFound)
}

// leave.change shortening: rides on the removed dates that still need a
// driver return to Ravi; the kept dates stay with their offers.
func TestD4_ShortenLeave(t *testing.T) {
	w := startR4(t)
	id, _ := w.leaveAddOK(t, "Ravi", wed18, "2026-11-20")
	thu, priFri, akFri := w.rideOn(t, "Ankit", "2026-11-19"), w.rideOn(t, "Priya", "2026-11-20"), w.rideOn(t, "Ankit", "2026-11-20")
	for _, x := range []string{thu, priFri, akFri} {
		w.expectNeedsDriver(t, x)
	}
	r := w.leaveShorten(t, "Ravi", id, wed18)
	expectStatus(t, r, http.StatusOK)
	got := idsUnder(r.Map(t), "rides_returned")
	for _, x := range []string{thu, priFri, akFri} {
		w.expectAssigned(t, x, "Ravi", false)
		w.expectNoOpenRideOffer(t, x)
		if !contains(got, x) {
			t.Errorf("rides_returned %v lacks %s", got, x)
		}
	}
	for _, x := range []string{w.priyaWed(t), w.ankitWed(t)} {
		w.expectNeedsDriver(t, x)
		w.expectOneRideOffer(t, x)
	}
	var to string
	w.one(t, `SELECT to_date::text FROM driver_leave WHERE id = $1`, []any{id}, &to)
	if to != wed18 {
		t.Errorf("to_date %s, want %s", to, wed18)
	}
}

// SPEC-AMBIGUITY: the too-late limit is "no new round once pickup is less
// than 10 minutes away", checked when the next round would open. Exactly 10
// minutes before pickup is not "less than", so round 2 opens.
func TestR4_TooLateBoundaryExactlyTenMinutes(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.setAt(18, 8, 15)
	w.drvOK(t, "Ravi", pr, actGiveUp, map[string]any{"reason": "personal"})
	w.setAt(18, 8, 20)
	w.Sweep(t)
	if o := w.latestRideOffer(t, pr); o.Round != 2 || o.Status != "open" {
		t.Fatalf("offer %+v, want round 2 open at pickup - 10 min", o)
	}
	w.setAt(18, 8, 25)
	w.Sweep(t)
	w.expectRideStatus(t, pr, "failed")
	if n := len(w.rideOffers(t, pr)); n != 2 {
		t.Errorf("%d offers, want 2", n)
	}
}

// The sweeper runs 30 minutes late: pickup still far -> the pick works.
func TestR4_LateSweeperStillPicks(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.markInterested(t, "Suresh", w.expectOneRideOffer(t, pr).ID)
	w.setAt(16, 21, 35)
	w.Sweep(t)
	w.expectAssigned(t, pr, "Suresh", true)
}

// The sweeper runs late and pickup is now less than 10 minutes away -> failed.
//
// SPEC-AMBIGUITY: "the pick runs late but still works if pickup is more than
// 10 minutes away; otherwise the ride is failed" is read as: no pick at all
// once fewer than 10 minutes are left, even if an interested driver fits.
func TestR4_LateSweeperTooCloseFails(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.setAt(18, 8, 10)
	w.drvOK(t, "Ravi", pr, actGiveUp, map[string]any{"reason": "personal"})
	o := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o.ID)
	w.setAt(18, 8, 25)
	w.Sweep(t)
	r := w.expectRideStatus(t, pr, "failed")
	if r.str("driver_id") != "" {
		t.Errorf("failed ride has driver %s", w.driverName(t, r.str("driver_id")))
	}
	w.expectNoOpenRideOffer(t, pr)
	w.expectPushes(t, "Suresh", pushR4Covering, 0)
	w.expectSomePush(t, "Priya", pushR4CouldntFind)
}

// "Not for me" in round 1 -> skipped for later rounds of the same offer.
func TestR4_DismissedLeftOutOfLaterRounds(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	w.dismiss(t, "Meena", o.ID)
	w.Push.Reset()
	w.closeRide(t)
	o2 := w.latestRideOffer(t, pr)
	if o2.Round != 2 {
		t.Fatalf("offer %+v, want round 2", o2)
	}
	w.expectRecipients(t, o2.ID, "Suresh", "Anil")
	if n := w.pushesAbout(t, "Meena", pushR4StillOpen, pr); n != 0 {
		t.Errorf("Meena got %d round-2 pushes after Not for me", n)
	}
}

// A closing offer younger than 5 minutes is not picked up again yet.
func TestR4_ClosingOfferRetakenOnlyAfterFiveMinutes(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o.ID)
	w.exec(t, `UPDATE offers SET status = 'closing', closing_at = $2 WHERE id = $1`, o.ID, at(16, 21, 8))
	w.setAt(16, 21, 11)
	w.Sweep(t)
	w.expectNeedsDriver(t, pr)
	if got := w.offer(t, o.ID); got.Status != "closing" {
		t.Errorf("offer %+v, want still closing", got)
	}
	w.setAt(16, 21, 14)
	w.Sweep(t)
	w.expectAssigned(t, pr, "Suresh", true)
}

// The cover driver gives the cover ride up -> a new one-ride offer that
// excludes the cover driver; the regular driver is not asked.
func TestR4_CoverGivesUp(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Suresh"))
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.markInterested(t, "Suresh", w.expectOneRideOffer(t, pr).ID)
	w.closeRide(t)
	w.expectAssigned(t, pr, "Suresh", true)
	w.drvOK(t, "Suresh", pr, actGiveUp, map[string]any{"reason": "vehicle"})
	w.expectNeedsDriver(t, pr)
	o := w.expectOneRideOffer(t, pr)
	if got := w.offerCol(t, o.ID, "reason"); got != "gave_up" {
		t.Errorf("reason %q, want gave_up", got)
	}
	w.expectRecipients(t, o.ID, "Anil", "Meena")
}

// A day off moved to a day with no rides releases nothing.
func TestD4_DayOffChangeNothingToRelease(t *testing.T) {
	w := startR4(t)
	pv := w.post(t, "Ravi", pathD4DayOffPreview, map[string]any{"day_off": 6})
	expectStatus(t, pv, http.StatusOK)
	if v, _ := findKey(anyJSON(t, pv), "slots"); v != nil {
		if l, _ := v.([]any); len(l) != 0 {
			t.Errorf("preview lists slots for Saturday: %s", pv.Body)
		}
	}
	expectStatus(t, w.post(t, "Ravi", pathD4DayOffChange, map[string]any{"day_off": 6}), http.StatusOK)
	var d int
	w.one(t, `SELECT day_off FROM drivers WHERE user_id = $1`, []any{w.uid("Ravi")}, &d)
	if d != 6 {
		t.Errorf("day_off %d, want 6", d)
	}
	if n := w.count(t, `SELECT count(*) FROM offers WHERE kind = 'slot'`); n != 0 {
		t.Errorf("%d slot offers, want none", n)
	}
	if n := w.count(t, `SELECT count(*) FROM series_slots WHERE driver_id = $1`, w.uid("Ravi")); n != 8 {
		t.Errorf("Ravi has %d slots, want 8 (Priya 3 + Ankit 5)", n)
	}
}

// Nobody eligible for a released slot: no rounds are spent.
//
// SPEC-AMBIGUITY: "slot offer -> slot without driver" doesn't say what the
// slot's waiting rides become when nobody is eligible; with nobody to offer
// a one-ride offer to either, they are accepted as needs_driver or failed,
// but never assigned and never with an open offer round spent.
func TestR4_NobodyEligibleForSlot(t *testing.T) {
	w := startR4(t)
	wed := w.seriesSlotID(t, w.seriesID, 3)
	w.lapse(t, "Suresh", "Anil", "Meena")
	expectStatus(t, w.post(t, "Ravi", pathD4SlotRelease(wed), nil), http.StatusOK)
	if d := w.slotDriver(t, wed); d != "" {
		t.Errorf("slot driver %s, want null", w.driverName(t, d))
	}
	if n := len(w.slotOffers(t, wed)); n != 0 {
		t.Errorf("%d slot offers, want none (no rounds)", n)
	}
	for _, x := range w.ridesOfSlot(t, wed, wed18) {
		if st := x.str("status"); st != "needs_driver" && st != "failed" {
			t.Errorf("ride %s: %s, want needs_driver or failed", x.str("local_date"), st)
		}
	}
}

// Leave days are clashes in R1's series pick.
//
// SPEC-AMBIGUITY: a leave day inside the series' first 14 days makes the
// driver not fit (clashed) for the whole series, like any clash in that
// window (orchestrator ruling: leave days count as clashes in R1's pick).
func TestR4_LeaveClashesInSeriesPick(t *testing.T) {
	newSeries := func(w *r4world) string {
		w.SignUp(t, "9876543299")
		req := priyaReq()
		req.Slots = slotsAt("14:00", 2, 4) // Tue/Thu, from Tue 17 Nov
		id, _ := w.createSeries(t, "9876543299", req)
		off := w.openOffer(t, id)
		w.markInterested(t, "Ravi", off.ID)
		w.markInterested(t, "Suresh", off.ID)
		w.closeWindow(t)
		return id
	}
	t.Run("on leave Thu 19 -> clashed", func(t *testing.T) {
		w := startR4(t, testkit.WithShuffle("Ravi", "Suresh"))
		w.leaveAddOK(t, "Ravi", "2026-11-19", "2026-11-19")
		id := newSeries(w)
		offs := w.offers(t, id)
		if got := w.result(t, offs[0].ID, "Ravi"); got != "clashed" {
			t.Errorf("Ravi result %q, want clashed (on leave Thu 19)", got)
		}
		for _, s := range w.slots(t, id) {
			if s.DriverID != w.uid("Suresh") {
				t.Errorf("slot %+v, want Suresh", s)
			}
		}
	})
	t.Run("control: no leave -> Ravi", func(t *testing.T) {
		w := startR4(t, testkit.WithShuffle("Ravi", "Suresh"))
		id := newSeries(w)
		for _, s := range w.slots(t, id) {
			if s.DriverID != w.uid("Ravi") {
				t.Errorf("slot %+v, want Ravi", s)
			}
		}
	})
}

// Leave days are clashes in R3's fit check: Priya skipped Wed 25, Ravi then
// takes Wed 25 off; undoing the skip doesn't fit Ravi (reason leave).
func TestR4_LeaveClashesInUnskipFit(t *testing.T) {
	w := startR4(t)
	id := w.rideOn(t, "Priya", "2026-11-25")
	w.skipOK(t, id)
	w.leaveAddOK(t, "Ravi", "2026-11-25", "2026-11-25")
	w.expectRideStatus(t, id, "skipped")
	w.expectNoOpenRideOffer(t, id)

	pv := w.unskipPreview(t, "Priya", id)
	expectStatus(t, pv, http.StatusOK)
	if fitsOf(t, pv) {
		t.Errorf("unskip preview fits on Ravi's leave day: %s", pv.Body)
	}
	if v, _ := findKey(anyJSON(t, pv), "reason"); v != "leave" {
		t.Errorf("reason %v, want leave", v)
	}
	expectError(t, w.unskip(t, "Priya", id, false), http.StatusConflict, "needs_confirmation")
	w.expectRideStatus(t, id, "skipped")
	expectStatus(t, w.unskip(t, "Priya", id, true), http.StatusOK)
	w.expectNeedsDriver(t, id)
	o := w.expectOneRideOffer(t, id)
	if _, in := w.recipients(t, o.ID)[w.uid("Ravi")]; in {
		t.Error("Ravi is a recipient on his leave day")
	}
}
