package integration

// R5 races: R5-I10 (End now against On my way) and the rider ending the
// series while a one-ride pick runs. Contract: r5_helpers_test.go.

import (
	"net/http"
	"sync"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// R5-I10: Priya ends now while Ravi taps On my way for Mon 08:30 at 07:31,
// in two goroutines, 50 times. Either the end wins (ride cancelled, On my
// way 409) or On my way wins (ride on_the_way, the end keeps that ride and
// cancels the rest). Never a cancelled ride that is on the way.
// SPEC-AMBIGUITY: "clock set so the cutoff hasn't passed for the end" with
// On my way opening 60 minutes before pickup means End now must be able to
// cancel a ride under 1 hour away; the series is ended in both outcomes.
func TestR5_I10_RaceEndNowAgainstOnMyWay(t *testing.T) {
	w := startR5(t)
	w.as(t, "Priya")
	w.as(t, "Ravi")
	am := w.rideID(t, mon30, "outbound")
	amAt := r3Local(mon30, 8, 30)
	outcomes := map[string]int{}
	for i := 0; i < 50; i++ {
		w.resetEnd(t, mon30)
		w.setLocal(t, mon30, 7, 31)

		var endR, omw *testkit.Resp
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(2)
		go func() { defer wg.Done(); <-start; endR = w.end(t, "Priya", w.seriesID, "", "") }()
		go func() { defer wg.Done(); <-start; omw = w.drv(t, "Ravi", am, actOnMyWay, nil) }()
		close(start)
		wg.Wait()

		if endR.Status != http.StatusOK {
			t.Fatalf("iteration %d: end %d %s", i, endR.Status, endR.Body)
		}
		r := w.ride(t, am)
		switch omw.Status {
		case http.StatusOK:
			outcomes["on_my_way"]++
			if r.str("status") != "on_the_way" || r.str("cancel_reason") != "" {
				t.Errorf("iteration %d: On my way won but the ride is %s / %q", i, r.str("status"), r.str("cancel_reason"))
			}
			if contains(idsUnder(endR.Map(t), "rides_cancelled"), am) {
				t.Errorf("iteration %d: the end reports the on-the-way ride cancelled", i)
			}
		case http.StatusConflict:
			outcomes["end"]++
			expectCancelledByEnd(t, r)
		default:
			t.Fatalf("iteration %d: On my way %d %s", i, omw.Status, omw.Body)
		}
		if r.str("status") == "cancelled" && !r.null("on_the_way_at") {
			t.Fatalf("iteration %d: a cancelled ride that is on the way", i)
		}
		if st := w.seriesStatus(t, w.seriesID); st != "ended" {
			t.Errorf("iteration %d: series %s, want ended", i, st)
		}
		for _, x := range w.ridesAfter(t, amAt) {
			expectCancelledByEnd(t, x)
		}
		if t.Failed() {
			t.FailNow()
		}
	}
	t.Logf("outcomes: %v", outcomes)
}

// Priya ends the series (last ride Fri 27 Nov) while the sweeper runs the
// pick of the one-ride offer for Mon 30 08:30 (Ravi gave it up, Suresh
// interested), in two goroutines, 20 times. Either the end closed the offer
// first (outcome cancelled, Suresh "no longer needs") or Suresh got the ride
// and the end then cancelled it (Suresh "has ended their commute ... ride is
// cancelled"). Always: the ride ends cancelled (series_ended), no offer left
// open, at most one driver picked, no live ride after Fri 27.
func TestR5_Race_EndAgainstOneRidePick(t *testing.T) {
	w := startR5(t)
	for _, n := range []string{"Priya", "Ravi", "Suresh"} {
		w.as(t, n)
	}
	am := w.rideID(t, mon30, "outbound")
	last, lastAt := w.lastRide(t)
	outcomes := map[string]int{}
	for i := 0; i < 20; i++ {
		w.resetEnd(t, mon30) // the clock only moves forward (5 minutes an iteration)
		w.drvOK(t, "Ravi", am, actGiveUp, map[string]any{"reason": "vehicle"})
		o := w.expectOneRideOffer(t, am)
		w.markInterested(t, "Suresh", o.ID)
		w.Advance(t, 5*time.Minute)
		w.markOutbox(t)

		var endR *testkit.Resp
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(2)
		go func() { defer wg.Done(); <-start; endR = w.end(t, "Priya", w.seriesID, last, "") }()
		go func() { defer wg.Done(); <-start; w.Sweep(t) }()
		close(start)
		wg.Wait()
		w.Sweep(t) // settle

		if endR.Status != http.StatusOK {
			t.Fatalf("iteration %d: end %d %s", i, endR.Status, endR.Body)
		}
		expectCancelledByEnd(t, w.ride(t, am))
		w.expectNoOpenRideOffer(t, am)
		if n := w.count(t, `SELECT count(*) FROM offer_recipients WHERE offer_id = $1 AND result = 'picked'`, o.ID); n > 1 {
			t.Errorf("iteration %d: %d picked", i, n)
		}
		if w.result(t, o.ID, "Suresh") == "picked" {
			outcomes["pick_first"]++
			w.expectOutbox(t, "Suresh", 1, pushR5Ended, pushR5RideCancel)
		} else {
			outcomes["end_first"]++
			if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "cancelled" {
				t.Errorf("iteration %d: offer %s / %s, want closed / cancelled", i, got.Status, got.Outcome)
			}
			w.expectOutbox(t, "Suresh", 1, pushR5NoLonger)
		}
		for _, x := range w.ridesAfter(t, lastAt) {
			if st := x.str("status"); st == "assigned" || st == "needs_driver" {
				t.Errorf("iteration %d: ride %s %s is %s after the end", i, x.str("local_date"),
					x.time(t, "pickup_at").In(ist).Format("15:04"), st)
			}
		}
		if t.Failed() {
			t.FailNow()
		}
	}
	t.Logf("outcomes: %v", outcomes)
}
