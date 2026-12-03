package integration

// D5 edge cases and boundary minutes. Contract: d5_helpers_test.go.

import (
	"net/http"
	"testing"

	"commute-backend/internal/testkit"
)

// Eligibility ends at the last minute of subscription_until; the Due state
// starts on the 28th.
func TestD5_Edge_EligibilityAndStateBoundaries(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Nov(27, 23, 59))
	w.expectPlan(t, "Ravi", "paid", "2026-11-30", "")
	// SPEC-AMBIGUITY: "Shown from the 28th" -> state due from 28 Nov 00:00.
	w.Clock.Set(d5Nov(28, 0, 0))
	m := w.expectPlan(t, "Ravi", "due", "2026-11-30", "")
	if planStr(m, "due_date") != "2026-12-01" || planStr(m, "grace_end") != "2026-12-04" {
		t.Errorf("due_date/grace_end %q/%q, want 2026-12-01/2026-12-04", planStr(m, "due_date"), planStr(m, "grace_end"))
	}

	w.Clock.Set(d5Nov(30, 23, 59))
	w.expectEligible(t, "Ravi", true)
	sid, _ := w.createSeries(t, "Kavya", kavyaReq())
	w.expectRecipients(t, w.openOffer(t, sid).ID, "Ravi", "Suresh", "Meena")
	expectStatus(t, w.as(t, "Kavya").Do(t, http.MethodPost, pathCancelRequest(sid), nil), http.StatusNoContent)

	w.Clock.Set(d5Dec(1, 0, 0))
	w.expectEligible(t, "Ravi", false)
	sid2, _ := w.createSeries(t, "Kavya", kavyaReq())
	w.expectRecipients(t, w.openOffer(t, sid2).ID, "Suresh", "Meena")
	w.expectPlan(t, "Ravi", "due", "2026-11-30", "")
	dr := w.as(t, "Ravi").Do(t, http.MethodGet, pathD5Driver, nil)
	if e, ok := findKey(anyJSON(t, dr), "eligible"); !ok || e != false {
		t.Errorf("driver.get eligible %v at 1 Dec 00:00, want false", e)
	}
}

// The pause happens at the first run on the 5th, not at 4 Dec 23:59.
func TestD5_Edge_PauseBoundaryMinute(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(4, 23, 59))
	w.expectLiveRavi(t, "2026-11-30")
	w.sweepAt(t, d5Dec(5, 0, 0))
	w.expectPausedRavi(t, d5Dec(5, 0, 0), "2026-12-11")
}

// A claim holds the pause off for 3 days, then no longer.
// SPEC-AMBIGUITY: a claim exactly 3 days old is not "younger than 3 days".
func TestD5_Edge_ClaimHoldExpiresAfter3Days(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(4, 23, 0))
	w.claimOK(t, "2026-12-01", "2026-12-31")
	w.sweepAt(t, d5Dec(5, 0, 5))
	w.sweepAt(t, d5Dec(7, 22, 59))
	w.expectLiveRavi(t, "2026-11-30")
	w.sweepAt(t, d5Dec(7, 23, 0))
	w.expectPausedRavi(t, d5Dec(7, 23, 0), "2026-12-13")
}

// Spec edge: pays on the 4th at 23:00 and claims; the admin confirms on the
// 6th -> no pause ever happens.
func TestD5_Edge_ClaimOn4thConfirmedOn6th(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(4, 23, 0))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.sweepAt(t, d5Dec(5, 0, 5))
	w.sweepAt(t, d5Dec(6, 9, 0))
	w.Clock.Set(d5Dec(6, 10, 0))
	w.adminConfirmOK(t, id)
	w.sweepAt(t, d5Dec(6, 10, 1))
	w.expectLiveRavi(t, "2026-12-31")
	if n := w.statusEvents(t, "Ravi", "paused"); n != 0 {
		t.Errorf("%d paused events, want 0", n)
	}
	w.expectMsgs(t, "Ravi", 1, pushD5Received, "31 Dec")
	w.expectMsgs(t, "Ravi", 0, pushD5ActiveAgain)
	w.expectMsgs(t, "Ravi", 0, pushD5Paused)
	for _, rid := range w.seriesRides(t, d5Date(7), d5Date(11)) {
		w.expectRavis(t, rid)
	}
}

// A claim made during the grace but confirmed after the lapse reactivates at
// once and brings every waiting ride back.
func TestD5_Edge_ClaimInGraceConfirmedAfterLapse(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(1, 10, 0))
	id := w.claimOK(t, "2026-12-01", "2026-12-31")
	w.pauseOn5th(t)
	hold := w.seriesRides(t, d5Date(5), d5Date(11))
	for _, rid := range hold {
		w.expectCover(t, rid)
	}
	w.mark(t)
	w.Clock.Set(d5Dec(5, 0, 7))
	w.adminConfirmOK(t, id)
	w.expectLiveRavi(t, "2026-12-31")
	for _, rid := range hold {
		w.expectRavis(t, rid)
		offs := w.rideOffers(t, rid)
		if last := offs[len(offs)-1]; last.Outcome != "cancelled" {
			t.Errorf("ride %s: offer %+v, want cancelled", rid, last)
		}
	}
	w.expectMsgs(t, "Ravi", 1, pushD5ActiveAgain)
}

// A ride in the hold less than 10 minutes from pickup at the pause still gets
// an offer; with no taker it fails at pickup and the rider is told.
func TestD5_Edge_RideTooCloseAtPause(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(4, 12, 0))
	priya7 := w.rideOn(t, "Priya", d5Date(7))
	w.sweepAt(t, d5Dec(7, 8, 25)) // first run that day; pickup 08:30
	if d := w.driverRow(t, "Ravi"); d.Status != "paused" {
		t.Fatalf("Ravi %+v, want paused", d)
	}
	w.expectNeedsDriver(t, priya7)
	if n := len(w.openRideOffers(t, priya7)); n != 1 {
		t.Fatalf("Priya's 08:30 ride has %d running offers, want 1: %+v", n, w.rideOffers(t, priya7))
	}
	w.mark(t)
	w.sweepAt(t, d5Dec(7, 8, 30))
	r := w.ride(t, priya7)
	if r.str("status") != "failed" || r.str("fail_reason") != "no_driver" {
		t.Errorf("Priya's ride %s / %s, want failed no_driver", r.str("status"), r.str("fail_reason"))
	}
	w.expectMsgs(t, "Priya", 1, "We couldn't find a driver")
}

// A lapsed driver taps I'm interested on an offer he received while paid ->
// 403; interest given before the lapse is recorded ineligible at the pick.
func TestD5_Edge_LapsedDriverOldOffer(t *testing.T) {
	t.Run("tap after lapse", func(t *testing.T) {
		w := startD5(t)
		w.Clock.Set(d5Nov(30, 23, 55))
		sid, _ := w.createSeries(t, "Kavya", kavyaReq())
		off := w.openOffer(t, sid)
		w.expectRecipients(t, off.ID, "Ravi", "Suresh", "Meena")
		w.Clock.Set(d5Dec(1, 0, 1))
		r := w.as(t, "Ravi").Do(t, http.MethodPost, pathMarkInterested(off.ID), nil)
		expectStatus(t, r, http.StatusForbidden)
		if code, _ := r.Map(t)["code"].(string); code != "not_eligible" && code != "not_a_recipient" {
			t.Errorf("code %q, want not_eligible or not_a_recipient", code)
		}
	})
	t.Run("pick after lapse", func(t *testing.T) {
		w := startD5(t, testkit.WithShuffle("Ravi", "Suresh"))
		w.Clock.Set(d5Nov(30, 23, 55))
		sid, _ := w.createSeries(t, "Kavya", kavyaReq())
		off := w.openOffer(t, sid)
		w.markInterested(t, "Ravi", off.ID)
		w.markInterested(t, "Suresh", off.ID)
		w.sweepAt(t, d5Dec(1, 0, 10))
		if got := w.result(t, off.ID, "Ravi"); got != "ineligible" {
			t.Errorf("Ravi's result %q, want ineligible", got)
		}
		for _, s := range w.slots(t, sid) {
			if s.DriverID != w.uid("Suresh") {
				t.Errorf("Kavya's slot %+v, want Suresh", s)
			}
		}
	})
}

// Renewal for the next period while still paid: from 28 Dec only; confirm
// moves subscription_until to 31 Jan; no January reminder after the claim.
func TestD5_Edge_RenewNextMonthWhilePaid(t *testing.T) {
	w := startD5(t)
	w.Clock.Set(d5Dec(1, 9, 0))
	w.adminConfirmOK(t, w.claimOK(t, "2026-12-01", "2026-12-31"))

	w.Clock.Set(d5Dec(27, 23, 59))
	expectError(t, w.claim(t, "Ravi", "2027-01-01"), http.StatusConflict, "not_due")
	w.Clock.Set(d5Dec(28, 0, 0))
	id := w.claimOK(t, "2027-01-01", "2027-01-31")
	w.expectPlan(t, "Ravi", "claimed", "2026-12-31", "")
	w.mark(t)
	w.sweepAt(t, d5Dec(29, 10, 0))
	w.expectMsgs(t, "Ravi", 0, "fee")
	w.Clock.Set(d5Dec(29, 11, 0))
	w.adminConfirmOK(t, id)
	w.expectLiveRavi(t, "2027-01-31")
	w.expectPlan(t, "Ravi", "paid", "2027-01-31", "")
	w.expectMsgs(t, "Ravi", 1, pushD5Received, "31 Jan")
	w.expectEligible(t, "Ravi", true)
}

// The first reminder goes 3 days before the 1st: the 29th in a 31-day month,
// the 26th in a 28-day month.
func TestD5_Edge_FirstReminderDayByMonthLength(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(28, 10, 0))
	w.expectMsgs(t, "Suresh", 0, "fee")
	w.sweepAt(t, d5Dec(29, 10, 0))
	w.expectMsgs(t, "Suresh", 1, "Your January fee of ₹1199 is due on 1 Jan")
	w.expectMsgs(t, "Meena", 1, "Your January fee of ₹1199 is due on 1 Jan")

	// Suresh paid through February (as if confirmed in time).
	for _, p := range [][2]string{{"2027-01-01", "2027-01-31"}, {"2027-02-01", "2027-02-28"}} {
		w.exec(t, `INSERT INTO subscription_payments (driver_id, period_start, period_end, amount, reference, status, claimed_at, reviewed_at)
			SELECT user_id, $2::date, $3::date, 1199, reference, 'confirmed', now(), now() FROM drivers WHERE user_id = $1`,
			w.uid("Suresh"), p[0], p[1])
	}
	w.exec(t, `UPDATE drivers SET subscription_until = '2027-02-28' WHERE user_id = $1`, w.uid("Suresh"))
	w.mark(t)
	w.sweepAt(t, d5Feb(25, 10, 0))
	w.expectMsgs(t, "Suresh", 0, "fee")
	w.sweepAt(t, d5Feb(26, 10, 0))
	w.expectMsgs(t, "Suresh", 1, "Your March fee of ₹1199 is due on 1 Mar")
}
