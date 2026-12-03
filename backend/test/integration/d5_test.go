package integration

// D5 "Subscription Renewal": one test per Integration tests row (D5-I1..I16,
// I14 in d5_concurrency_test.go). Contract: d5_helpers_test.go.

import (
	"net/http"
	"testing"
)

// D5-I1: RunOnce at 28 Nov 10:00 and 10:01, at 1 Dec 10:00, at 3 Dec 10:00 ->
// three pushes in total, one of each kind; three reminder rows.
func TestD5_I1_RemindersOnceEach(t *testing.T) {
	w := startD5(t)

	w.sweepAt(t, d5Nov(28, 9, 59))
	w.expectMsgs(t, "Ravi", 0, "fee")

	w.sweepAt(t, d5Nov(28, 10, 0))
	w.sweepAt(t, d5Nov(28, 10, 1))
	// SPEC-AMBIGUITY: the calendar says "… is due on 1 Dec.", the Notifications
	// table "… due on 1 {month}."; we match the common prefix.
	w.expectMsgs(t, "Ravi", 1, pushD5BeforeDue)
	w.expectMsgs(t, "Ravi", 1, "fee")

	w.sweepAt(t, d5Dec(1, 9, 59))
	w.expectMsgs(t, "Ravi", 1, "fee")
	w.sweepAt(t, d5Dec(1, 10, 0))
	// SPEC-AMBIGUITY: "Pay by {date}" has no format; it must name 4 Dec.
	w.expectMsgs(t, "Ravi", 1, pushD5Due, pushD5DueTail, "4 Dec")

	w.sweepAt(t, d5Dec(3, 10, 0))
	w.sweepAt(t, d5Dec(3, 10, 1))
	w.expectMsgs(t, "Ravi", 1, pushD5LastDay)
	w.expectMsgs(t, "Ravi", 3, "fee")

	if n := w.count(t, `SELECT count(*) FROM subscription_reminders WHERE driver_id = $1`, w.uid("Ravi")); n != 3 {
		t.Errorf("Ravi has %d reminder rows, want 3", n)
	}
	for _, k := range []string{"before_due", "due", "last_day"} {
		if n := w.count(t, `SELECT count(*) FROM subscription_reminders WHERE driver_id = $1
			AND period_start = '2026-12-01' AND kind::text = $2`, w.uid("Ravi"), k); n != 1 {
			t.Errorf("Ravi: %d %s reminder rows for December, want 1", n, k)
		}
	}
	for _, n := range []string{"Suresh", "Meena"} {
		w.expectMsgs(t, n, 0, "fee")
		if c := w.count(t, `SELECT count(*) FROM subscription_reminders WHERE driver_id = $1`, w.uid(n)); c != 0 {
			t.Errorf("%s (paid to 31 Dec) has %d reminder rows, want 0", n, c)
		}
	}
}

// D5-I2: Ravi claims December on 27 Nov; RunOnce on 28 Nov -> no push.
func TestD5_I2_NoReminderAfterClaim(t *testing.T) {
	w := startD5(t)
	w.expectPlan(t, "Ravi", "paid", "2026-11-30", "")
	w.claimOK(t, "2026-12-01", "2026-12-31") // 27 Nov 09:00: exactly 4 days before
	w.expectMsgs(t, "Admin", 1, pushD5AdminClaim)
	w.expectPlan(t, "Ravi", "claimed", "2026-11-30", "")

	w.sweepAt(t, d5Nov(28, 10, 0))
	w.sweepAt(t, d5Dec(1, 10, 0))
	w.sweepAt(t, d5Dec(3, 10, 0))
	w.expectMsgs(t, "Ravi", 0, "fee")
	if n := w.count(t, `SELECT count(*) FROM subscription_reminders WHERE driver_id = $1`, w.uid("Ravi")); n != 0 {
		t.Errorf("Ravi has %d reminder rows after claiming, want 0", n)
	}
}

// D5-I3: claim 1 Dec, admin confirms 2 Dec -> paid to 31 Dec, still live,
// "Payment received" push.
func TestD5_I3_OnTimeRenewal(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(1, 8, 0))
	m := w.expectPlan(t, "Ravi", "due", "2026-11-30", "")
	if got := planStr(m, "due_date"); got != "2026-12-01" {
		t.Errorf("due_date %q, want 2026-12-01", got)
	}
	if got := planStr(m, "grace_end"); got != "2026-12-04" {
		t.Errorf("grace_end %q, want 2026-12-04", got)
	}
	w.expectEligible(t, "Ravi", false)

	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.expectPlan(t, "Ravi", "claimed", "2026-11-30", "")

	w.Clock.Set(d5Dec(2, 11, 0))
	w.adminConfirmOK(t, id)
	w.expectLiveRavi(t, "2026-12-31")
	w.expectPlan(t, "Ravi", "paid", "2026-12-31", "")
	w.expectEligible(t, "Ravi", true)
	w.expectMsgs(t, "Ravi", 1, pushD5Received, "31 Dec")
	w.expectMsgs(t, "Ravi", 0, pushD5ActiveAgain)
	// SPEC-AMBIGUITY: D1's first-payment push "You're live" is not for renewals.
	w.expectMsgs(t, "Ravi", 0, "You're live")
	if n := w.statusEvents(t, "Ravi", "paused"); n != 0 {
		t.Errorf("%d paused events, want 0", n)
	}
	// A second confirm is wrong_status.
	expectError(t, w.adminConfirm(t, id), http.StatusConflict, "wrong_status")
}

// D5-I4: 2 Dec, unpaid: Kavya creates an auto series -> Ravi is not a
// recipient; his own Wednesday ride stays assigned and works.
func TestD5_I4_GraceRidesYesOffersNo(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(2, 7, 0))
	priya, ankit := w.rideOn(t, "Priya", d5Date(2)), w.rideOn(t, "Ankit", d5Date(2))
	w.expectRavis(t, priya)
	w.expectRavis(t, ankit)
	w.expectEligible(t, "Ravi", false)

	sid, _ := w.createSeries(t, "Kavya", kavyaReq())
	off := w.openOffer(t, sid)
	w.expectRecipients(t, off.ID, "Suresh", "Meena")

	r := w.as(t, "Ravi").Do(t, http.MethodGet, pathDrvRunFrom(d5Date(2), 1), nil)
	expectStatus(t, r, http.StatusOK)
	if findObj(anyJSON(t, r), priya) == nil {
		t.Errorf("Today (2 Dec) doesn't list Priya's ride: %s", r.Body)
	}
	w.driveToEnd(t, priya)
	w.expectAssigned(t, ankit, "Ravi", false)
	if d := w.driverRow(t, "Ravi"); d.Status != "live" {
		t.Errorf("Ravi %+v during grace, want live", d)
	}
}

// D5-I5: unpaid; RunOnce at 5 Dec 00:05 -> paused, hold_until 11 Dec; every
// assigned ride 5..11 Dec -> needs_driver with one-ride offers to Suresh and
// Meena; slots still name Ravi; pushes to Ravi, Priya, Ankit (no reason).
func TestD5_I5_PauseAfterGrace(t *testing.T) {
	w := startD5(t)
	hold := w.seriesRides(t, d5Date(5), d5Date(11))
	if len(hold) != holdRides {
		t.Fatalf("%d rides 5..11 Dec before the pause, want %d", len(hold), holdRides)
	}
	for _, id := range hold {
		w.expectAssigned(t, id, "Ravi", false)
	}
	w.sweepAt(t, d5Dec(4, 23, 59))
	if d := w.driverRow(t, "Ravi"); d.Status != "live" {
		t.Fatalf("Ravi %+v at 4 Dec 23:59, want live (grace)", d)
	}

	w.sweepAt(t, d5Dec(5, 0, 5))
	w.expectPausedRavi(t, d5Dec(5, 0, 5), "2026-12-11")
	for _, id := range hold {
		w.expectCover(t, id)
		if r := w.ride(t, id); r.str("previous_driver_id") != w.uid("Ravi") {
			t.Errorf("ride %s previous_driver_id %q, want Ravi", id, r.str("previous_driver_id"))
		}
	}
	for _, s := range w.ravisSlots(t) {
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Errorf("slot %s lost Ravi during the hold", s)
		}
	}
	if n := w.statusEvents(t, "Ravi", "paused"); n != 1 {
		t.Errorf("%d paused events, want 1", n)
	}
	w.expectMsgs(t, "Ravi", 1, pushD5Paused, "11 Dec")
	for _, r := range []string{"Priya", "Ankit"} {
		// SPEC-AMBIGUITY: one push per rider (not per ride); date format "5 Dec".
		w.expectMsgs(t, r, 1, pushD5RiderAway, "5 Dec", pushD5RiderAwayEnd)
		w.expectNoReason(t, r)
	}
	w.expectPlan(t, "Ravi", "paused", "2026-11-30", "2026-12-11")
	dr := w.as(t, "Ravi").Do(t, http.MethodGet, pathD5Driver, nil)
	expectStatus(t, dr, http.StatusOK)
	if st := statusOf(dr.Map(t)); st != "paused" {
		t.Errorf("driver.get status %q, want paused", st)
	}
	w.expectEligible(t, "Ravi", false)
}

// D5-I6a: RunOnce twice on 5 Dec -> one pause.
func TestD5_I6_PauseIdempotent(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(5, 0, 5))
	w.sweepAt(t, d5Dec(5, 0, 6))
	w.expectPausedRavi(t, d5Dec(5, 0, 5), "2026-12-11")
	if n := w.statusEvents(t, "Ravi", "paused"); n != 1 {
		t.Errorf("%d paused events after two runs, want 1", n)
	}
	w.expectMsgs(t, "Ravi", 1, pushD5Paused)
	w.expectMsgs(t, "Priya", 1, pushD5RiderAway)
	w.expectMsgs(t, "Ankit", 1, pushD5RiderAway)
	for _, id := range w.seriesRides(t, d5Date(5), d5Date(11)) {
		if offs := w.rideOffers(t, id); len(offs) != 1 {
			t.Errorf("ride %s has %d one-ride offers after two runs, want 1", id, len(offs))
		}
	}
}

// D5-I6b: the sweeper is down from the 4th; the first run on 7 Dec pauses
// with hold_until 13 Dec.
func TestD5_I6_PauseCatchesUp(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(7, 6, 0))
	w.expectPausedRavi(t, d5Dec(7, 6, 0), "2026-12-13")
	hold := w.seriesRides(t, d5Date(7), d5Date(13))
	if len(hold) != holdRides {
		t.Fatalf("%d rides 7..13 Dec, want %d", len(hold), holdRides)
	}
	for _, id := range hold {
		w.expectCover(t, id)
	}
	w.expectMsgs(t, "Ravi", 1, pushD5Paused, "13 Dec")
	w.expectMsgs(t, "Priya", 1, pushD5RiderAway)
}

// D5-I7: claim 4 Dec 23:00; RunOnce 5 Dec -> no pause; reject 6 Dec; RunOnce
// -> paused.
func TestD5_I7_PendingClaimHoldsPause(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(4, 23, 0))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.sweepAt(t, d5Dec(5, 0, 5))
	w.expectLiveRavi(t, "2026-11-30")
	w.expectPlan(t, "Ravi", "claimed", "2026-11-30", "")
	w.expectEligible(t, "Ravi", false) // still unpaid: no offers
	w.expectRavis(t, w.rideOn(t, "Priya", d5Date(7)))

	w.Clock.Set(d5Dec(6, 10, 0))
	expectStatus(t, w.adminReject(t, id, "No payment with this reference"), http.StatusOK)
	if st := w.paymentStatus(t, id); st != "rejected" {
		t.Errorf("payment %q, want rejected", st)
	}
	w.expectMsgs(t, "Ravi", 1, pushD5Rejected)

	w.sweepAt(t, d5Dec(6, 10, 1))
	w.expectPausedRavi(t, d5Dec(6, 10, 1), "2026-12-12")
	for _, rid := range w.seriesRides(t, d5Date(7), d5Date(11)) {
		w.expectCover(t, rid)
	}
}

// D5-I8: claim 1 Dec, admin never answers; RunOnce 5 Dec -> paused.
func TestD5_I8_OldClaimDoesNotHold(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(1, 10, 0))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.sweepAt(t, d5Dec(5, 0, 5))
	w.expectPausedRavi(t, d5Dec(5, 0, 5), "2026-12-11")
	if st := w.paymentStatus(t, id); st != "claimed" {
		t.Errorf("payment %q, want still claimed", st)
	}
	// SPEC-AMBIGUITY: state "paused" wins over a waiting claim.
	w.expectPlan(t, "Ravi", "paused", "2026-11-30", "2026-12-11")
}

// D5-I9: a ride on the way at the pause is untouched and completes; others go
// to covers. SPEC-AMBIGUITY: the spec's 5 Dec is a Saturday (Ankit rides
// weekdays), so this runs on Mon 7 Dec: the sweeper last ran on 4 Dec and
// its first run on the 7th is at 09:25, with Ravi on his way to Ankit's 09:50.
func TestD5_I9_RidesOnTheWayUntouched(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(4, 12, 0))
	priya7, ankit7 := w.rideOn(t, "Priya", d5Date(7)), w.rideOn(t, "Ankit", d5Date(7))
	w.driveToEnd(t, priya7) // 08:10 .. 09:15
	w.Clock.Set(d5Dec(7, 9, 20))
	w.drvOK(t, "Ravi", ankit7, actOnMyWay, nil)

	w.sweepAt(t, d5Dec(7, 9, 25))
	w.expectPausedRavi(t, d5Dec(7, 9, 25), "2026-12-13")
	r := w.ride(t, ankit7)
	if r.str("status") != "on_the_way" || r.str("driver_id") != w.uid("Ravi") {
		t.Errorf("Ankit's 7 Dec ride %s / %q, want on_the_way with Ravi", r.str("status"), r.str("driver_id"))
	}
	if offs := w.rideOffers(t, ankit7); len(offs) != 0 {
		t.Errorf("the ride on the way got offers: %+v", offs)
	}
	if st := w.ride(t, priya7).str("status"); st != "completed" {
		t.Errorf("Priya's completed 7 Dec ride is %s", st)
	}
	others := w.seriesRides(t, d5Date(8), d5Date(13))
	if len(others) != 6 {
		t.Fatalf("%d rides 8..13 Dec, want 6", len(others))
	}
	for _, id := range others {
		w.expectCover(t, id)
	}

	w.Clock.Set(d5Dec(7, 9, 50))
	w.drvOK(t, "Ravi", ankit7, actArrived, nil)
	w.Clock.Set(d5Dec(7, 9, 51))
	w.drvOK(t, "Ravi", ankit7, actStart, nil)
	w.Clock.Set(d5Dec(7, 10, 30))
	w.drvOK(t, "Ravi", ankit7, actEnd, nil)
	if r := w.ride(t, ankit7); r.str("status") != "completed" || r.str("driver_id") != w.uid("Ravi") {
		t.Errorf("Ankit's 7 Dec ride %s / %q, want completed by Ravi", r.str("status"), r.str("driver_id"))
	}
}

// D5-I10: during the pause, generation creates rides on Ravi's slots
// needs_driver with offers. SPEC-AMBIGUITY: "generation reaches 12 Dec" (a
// Saturday); generation runs today + 14, so after a 7 Dec sweep the new
// dates are up to Mon 21 Dec. Rides generated by the pausing run itself
// depend on step order and are not checked.
func TestD5_I10_GenerationWhilePaused(t *testing.T) {
	w := startD5(t)
	w.pauseOn5th(t)
	before := map[string]bool{}
	for _, id := range w.seriesRides(t, d5Date(1), "2027-01-31") {
		before[id] = true
	}
	w.sweepAt(t, d5Dec(7, 0, 5))
	var fresh []string
	for _, id := range w.seriesRides(t, d5Date(1), "2027-01-31") {
		if !before[id] {
			fresh = append(fresh, id)
		}
	}
	if len(fresh) == 0 {
		t.Fatal("the 7 Dec sweep generated no rides")
	}
	for _, rider := range []string{"Priya", "Ankit"} {
		id := w.rideOn(t, rider, d5Date(21))
		if before[id] {
			t.Errorf("%s's 21 Dec ride existed before the 7 Dec sweep", rider)
		}
	}
	for _, id := range fresh {
		w.expectCover(t, id)
	}
	for _, s := range w.ravisSlots(t) {
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Errorf("slot %s lost Ravi during the hold", s)
		}
	}
}

// D5-I11: reactivation within the hold. Suresh covers Priya's 7 Dec; claim
// and confirm -> Ravi live, paid to 31 Dec; the cover stays; rides still
// needs_driver with no pick come back with their offers cancelled.
// SPEC-AMBIGUITY: the spec confirms on 8 Dec, but one-ride offers run at
// most 3 x 5 minutes and then fail the ride, so by 8 Dec nothing would still
// be waiting; we confirm at 00:13 while round 2 runs.
func TestD5_I11_ReactivationWithinHold(t *testing.T) {
	w := startD5(t)
	w.pauseOn5th(t)
	priya7 := w.rideOn(t, "Priya", d5Date(7))
	o := w.expectCover(t, priya7)
	w.markInterested(t, "Suresh", o.ID)
	w.sweepAt(t, d5Dec(5, 0, 10))
	w.expectAssigned(t, priya7, "Suresh", true)

	var waiting []string
	for _, id := range w.seriesRides(t, d5Date(5), d5Date(11)) {
		if id == priya7 {
			continue
		}
		w.expectNeedsDriver(t, id)
		if len(w.openRideOffers(t, id)) != 1 {
			t.Fatalf("ride %s has no running offer before the confirm: %+v", id, w.rideOffers(t, id))
		}
		waiting = append(waiting, id)
	}

	w.Clock.Set(d5Dec(5, 0, 12))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.mark(t)
	w.Clock.Set(d5Dec(5, 0, 13))
	w.adminConfirmOK(t, id)

	w.expectLiveRavi(t, "2026-12-31")
	w.expectPlan(t, "Ravi", "paid", "2026-12-31", "")
	w.expectEligible(t, "Ravi", true)
	w.expectAssigned(t, priya7, "Suresh", true)
	for _, rid := range waiting {
		w.expectRavis(t, rid)
		offs := w.rideOffers(t, rid)
		if last := offs[len(offs)-1]; last.Outcome != "cancelled" {
			t.Errorf("ride %s: last offer %+v, want outcome cancelled", rid, last)
		}
	}
	w.expectMsgs(t, "Ravi", 1, pushD5ActiveAgain)
	if n := w.statusEvents(t, "Ravi", "live"); n < 1 {
		t.Errorf("no live status event on reactivation")
	}
}

// pauseAndRelease: paused 5 Dec 00:05; nothing at 11 Dec 23:59; released at
// the first run on 12 Dec (00:00). Marks the outbox before the release.
func (w *d5world) pauseAndRelease(t *testing.T) {
	t.Helper()
	w.pauseOn5th(t)
	w.sweepAt(t, d5Dec(11, 23, 59))
	for _, s := range w.ravisSlots(t) {
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Errorf("slot %s released at 11 Dec 23:59, before the hold ended", s)
		}
		if n := len(w.slotOffers(t, s)); n != 0 {
			t.Errorf("slot %s has %d slot offers at 11 Dec 23:59", s, n)
		}
	}
	w.mark(t)
	w.sweepAt(t, d5Dec(12, 0, 0))
}

// D5-I12: still paused; first run on 12 Dec -> every slot cleared, one slot
// offer per slot, riders' and Ravi's pushes; a repeat run does nothing.
func TestD5_I12_ReleaseAfterHold(t *testing.T) {
	w := startD5(t)
	w.pauseAndRelease(t)

	check := func(when string) {
		t.Helper()
		for _, s := range w.ravisSlots(t) {
			if d := w.slotDriver(t, s); d != "" {
				t.Errorf("%s: slot %s still has driver %s", when, s, d)
			}
			offs := w.slotOffers(t, s)
			if len(offs) != 1 {
				t.Errorf("%s: slot %s has %d slot offers, want 1: %+v", when, s, len(offs), offs)
				continue
			}
			o := offs[0]
			if o.Status != "open" || o.Round != 1 || o.ExpiresAt.Sub(o.OpenedAt) != window {
				t.Errorf("%s: slot offer %+v, want open round 1 with a 15-minute window", when, o)
			}
			w.expectRecipients(t, o.ID, "Suresh", "Meena")
		}
		w.expectMsgs(t, "Priya", 1, pushD5NewRegular+d5PriyaDays+".")
		w.expectMsgs(t, "Ankit", 1, pushD5NewRegular+d5AnkitDays+".")
		w.expectMsgs(t, "Priya", 1, pushD5NewRegular)
		w.expectMsgs(t, "Ankit", 1, pushD5NewRegular)
		w.expectMsgs(t, "Ravi", 1, pushD5Offered)
		if d := w.driverRow(t, "Ravi"); d.Status != "paused" {
			t.Errorf("%s: Ravi %+v, want still paused", when, d)
		}
	}
	check("release")
	w.sweepAt(t, d5Dec(12, 0, 5))
	check("repeat run")

	// SPEC-AMBIGUITY: the spec doesn't say what happens to rides after the hold
	// still assigned to Ravi; a paused driver with no slots must hold none.
	if n := w.count(t, `SELECT count(*) FROM rides WHERE driver_id = $1 AND local_date >= '2026-12-12'
		AND status IN ('assigned', 'on_the_way')`, w.uid("Ravi")); n != 0 {
		t.Errorf("Ravi still holds %d rides from 12 Dec after the release", n)
	}
}

// D5-I13: continue I12; confirm payment -> Ravi live; slots don't come back.
func TestD5_I13_ReactivationAfterRelease(t *testing.T) {
	w := startD5(t)
	w.pauseAndRelease(t)
	w.Clock.Set(d5Dec(12, 0, 6))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.mark(t)
	w.Clock.Set(d5Dec(12, 0, 7))
	w.adminConfirmOK(t, id)

	w.expectLiveRavi(t, "2026-12-31")
	w.expectPlan(t, "Ravi", "paid", "2026-12-31", "")
	w.expectMsgs(t, "Ravi", 1, pushD5ActiveAgain)
	for _, s := range w.ravisSlots(t) {
		if d := w.slotDriver(t, s); d != "" {
			t.Errorf("slot %s came back to %s", s, w.driverName(t, d))
		}
		if o := w.openSlotOffer(t, s); o.Outcome != "" {
			t.Errorf("slot offer %+v closed by the reactivation", o)
		}
	}

	// SPEC-AMBIGUITY: "he finds new riders on Requests like anyone else" -> the
	// release's slot offers don't exclude him; round 2 includes him.
	w.sweepAt(t, d5Dec(12, 0, 15))
	for _, s := range w.ravisSlots(t) {
		o := w.openSlotOffer(t, s)
		if o.Round != 2 {
			t.Errorf("slot %s: open offer round %d, want 2", s, o.Round)
		}
		w.expectRecipients(t, o.ID, "Ravi", "Suresh", "Meena")
	}
}

// D5-I15: claim January on 20 Dec -> 409 not_due; claim December twice ->
// 409 already_claimed.
func TestD5_I15_ClaimRules(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Nov(26, 23, 59))
	r := w.claim(t, "Ravi", "2026-12-01")
	expectError(t, r, http.StatusConflict, "not_due")

	w.Clock.Set(d5Dec(1, 9, 0))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	m := expectErrorWithState(t, w.claim(t, "Ravi", "2026-12-01"), http.StatusConflict, "already_claimed")
	if findObj(m["state"], id) == nil {
		t.Errorf("already_claimed state isn't the waiting payment %s: %v", id, m["state"])
	}
	w.adminConfirmOK(t, id)
	expectError(t, w.claim(t, "Ravi", "2026-12-01"), http.StatusConflict, "already_claimed")

	w.Clock.Set(d5Dec(20, 10, 0))
	expectError(t, w.claim(t, "Ravi", "2027-01-01"), http.StatusConflict, "not_due")
	if n := w.count(t, `SELECT count(*) FROM subscription_payments WHERE driver_id = $1`, w.uid("Ravi")); n != 1 {
		t.Errorf("%d payment rows, want 1", n)
	}
}

// D5-I16: five completed December rides marked upi, upi, cash, not_paid and
// none -> UPI 2 fares, cash 1, not paid 2; commission 0.
func TestD5_I16_EarningsTotals(t *testing.T) {
	w := startD5(t)
	rides := []string{
		w.rideOn(t, "Ankit", d5Date(1)), // upi
		w.rideOn(t, "Priya", d5Date(2)), // upi
		w.rideOn(t, "Ankit", d5Date(2)), // cash
		w.rideOn(t, "Ankit", d5Date(3)), // not_paid
		w.rideOn(t, "Priya", d5Date(4)), // none
	}
	marks := []string{"upi", "upi", "cash", "not_paid", ""}
	fare := map[string]float64{}
	for i, id := range rides {
		w.driveToEnd(t, id)
		if marks[i] != "" {
			w.drvOK(t, "Ravi", id, actPayment, map[string]any{"mark": marks[i]})
		}
		fare[id] = num(t, w.ride(t, id).str("fare_snapshot"), "fare_snapshot")
	}
	upi := fare[rides[0]] + fare[rides[1]]
	cash := fare[rides[2]]
	notPaid := fare[rides[3]] + fare[rides[4]]

	r := w.as(t, "Ravi").Do(t, http.MethodGet, pathD5Earnings("2026-12"), nil)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	for k, want := range map[string]float64{"upi": upi, "cash": cash, "total": upi + cash,
		"commission": 0, "not_paid": notPaid, "not_paid_count": 2} {
		v, ok := m[k]
		if !ok {
			t.Errorf("earnings has no %q: %s", k, r.Body)
			continue
		}
		if got := num(t, v, k); got != want {
			t.Errorf("earnings %s = %v, want %v", k, got, want)
		}
	}
	unpaid, _ := m["unpaid_rides"].([]any)
	if len(unpaid) != 2 || findObj(unpaid, rides[3]) == nil || findObj(unpaid, rides[4]) == nil {
		t.Errorf("unpaid_rides %v, want the not_paid and the unmarked ride", m["unpaid_rides"])
	}
	regs, _ := m["regular_riders"].([]any)
	if len(regs) != 2 {
		t.Errorf("regular_riders %v, want Priya and Ankit", m["regular_riders"])
	}
	for rider, rid := range map[string]string{"Priya": rides[1], "Ankit": rides[0]} {
		o := findBy(regs, "rider_id", w.uid(rider))
		if o == nil {
			t.Errorf("regular_riders has no %s", rider)
			continue
		}
		if got := num(t, o["fare"], "fare"); got != fare[rid] {
			t.Errorf("%s's fare %v, want %v", rider, got, fare[rid])
		}
	}
	expectError(t, w.as(t, "Ravi").Do(t, http.MethodGet, pathD5Earnings("2026-13"), nil),
		http.StatusUnprocessableEntity, "bad_month")
}
