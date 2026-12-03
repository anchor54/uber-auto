package integration

// R4+D4 races: R4-I10 (cancel leave against the pick) and two drivers racing
// for a cover ride while the original driver re-claims it (cancels the
// leave), the rider skips, and two sweeper runs close the same offer.
// Contract: r4_d4_helpers_test.go.

import (
	"net/http"
	"sync"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// R4-I10: cancel and RunOnce in two goroutines, 50 times -> the ride is either
// Suresh's (and the cancel reports it covered) or Ravi's (and the offer
// cancelled); never two drivers, never none.
func TestR4_I10_RaceCancelLeaveAgainstPick(t *testing.T) {
	w := startR4(t)
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	w.as(t, "Ravi")
	w.as(t, "Suresh")
	outcomes := map[string]int{}
	for i := 0; i < 50; i++ {
		w.resetWed(t, pr, ak)
		leaveID, _ := w.leaveAddOK(t, "Ravi", wed18, wed18)
		o := w.expectOneRideOffer(t, pr)
		w.markInterested(t, "Suresh", o.ID)
		w.Advance(t, 5*time.Minute)

		var cancel *testkit.Resp
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(2)
		go func() { defer wg.Done(); <-start; cancel = w.leaveCancel(t, "Ravi", leaveID) }()
		go func() { defer wg.Done(); <-start; w.Sweep(t) }()
		close(start)
		wg.Wait()
		w.Sweep(t) // settle

		if cancel.Status != http.StatusOK {
			t.Fatalf("iteration %d: cancel %d %s", i, cancel.Status, cancel.Body)
		}
		m := cancel.Map(t)
		r := w.ride(t, pr)
		if r.str("status") != "assigned" {
			t.Fatalf("iteration %d: Priya's ride %s / %q, want assigned (never none)", i, r.str("status"), r.str("driver_id"))
		}
		switch r.str("driver_id") {
		case w.uid("Suresh"):
			outcomes["Suresh"]++
			if !contains(idsUnder(m, "rides_covered"), pr) {
				t.Errorf("iteration %d: Suresh has it but the cancel didn't report it covered: %s", i, cancel.Body)
			}
			if !r.boolean("is_cover") {
				t.Errorf("iteration %d: Suresh's ride is_cover false", i)
			}
		case w.uid("Ravi"):
			outcomes["Ravi"]++
			if o := w.latestRideOffer(t, pr); o.Status != "closed" || o.Outcome != "cancelled" {
				t.Errorf("iteration %d: back with Ravi but offer %+v, want closed / cancelled", i, o)
			}
			if contains(idsUnder(m, "rides_covered"), pr) {
				t.Errorf("iteration %d: Ravi has it but the cancel reported it covered", i)
			}
		default:
			t.Errorf("iteration %d: ride went to %s", i, w.driverName(t, r.str("driver_id")))
		}
		w.expectNoOpenRideOffer(t, pr)
		w.expectAssigned(t, ak, "Ravi", false)
		w.expectNoOpenRideOffer(t, ak)
		if n := w.count(t, `SELECT count(*) FROM offer_recipients WHERE offer_id = $1 AND result = 'picked'`, o.ID); n > 1 {
			t.Errorf("iteration %d: %d picked", i, n)
		}
	}
	t.Logf("outcomes: %v", outcomes)
}

// Two drivers (Suresh and Meena) mark interest at the same moment; at the
// window's end two sweeper runs, Ravi's leave cancel and (every other
// iteration) Priya's skip run together. The ride ends with exactly one owner
// or skipped: a cover (Suresh or Meena, is_cover, reported covered), Ravi
// (offer cancelled), or skipped with no driver and no open offer. At most one
// driver is picked and at most one "You're covering" push goes out.
func TestR4_Race_TwoDriversVsReclaimAndSkip(t *testing.T) {
	w := startR4(t)
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	for _, n := range []string{"Ravi", "Suresh", "Meena", "Priya"} {
		w.as(t, n)
	}
	outcomes := map[string]int{}
	for i := 0; i < 20; i++ {
		w.resetWed(t, pr, ak)
		leaveID, _ := w.leaveAddOK(t, "Ravi", wed18, wed18)
		o := w.expectOneRideOffer(t, pr)

		var wg sync.WaitGroup
		start := make(chan struct{})
		marks := make([]*testkit.Resp, 2)
		for j, d := range []string{"Suresh", "Meena"} {
			wg.Add(1)
			go func(j int, d string) {
				defer wg.Done()
				<-start
				marks[j] = w.as(t, d).Do(t, http.MethodPost, pathMarkInterested(o.ID), nil)
			}(j, d)
		}
		close(start)
		wg.Wait()
		for j, r := range marks {
			if r.Status != http.StatusNoContent {
				t.Fatalf("iteration %d: mark %d: %d %s", i, j, r.Status, r.Body)
			}
		}
		w.Advance(t, 5*time.Minute)

		skipping := i%2 == 1
		var cancel, skip *testkit.Resp
		start = make(chan struct{})
		wg.Add(3)
		go func() { defer wg.Done(); <-start; w.Sweep(t) }()
		go func() { defer wg.Done(); <-start; w.Sweep(t) }()
		go func() { defer wg.Done(); <-start; cancel = w.leaveCancel(t, "Ravi", leaveID) }()
		if skipping {
			wg.Add(1)
			go func() {
				defer wg.Done()
				<-start
				skip = w.as(t, "Priya").Do(t, http.MethodPost, pathR3Skip, map[string]any{"ride_ids": []string{pr}})
			}()
		}
		close(start)
		wg.Wait()
		w.Sweep(t) // settle and send

		if cancel.Status >= 500 || (skip != nil && skip.Status >= 500) {
			t.Fatalf("iteration %d: cancel %d %s / skip %v", i, cancel.Status, cancel.Body, skip)
		}
		r := w.ride(t, pr)
		st, drv := r.str("status"), r.str("driver_id")
		open := len(w.openRideOffers(t, pr))
		switch {
		case st == "skipped":
			outcomes["skipped"]++
			if drv != "" || open != 0 {
				t.Errorf("iteration %d: skipped ride with driver %q and %d open offers", i, drv, open)
			}
			if skip == nil || skip.Status != http.StatusOK {
				t.Errorf("iteration %d: skipped but the skip wasn't sent or failed", i)
			}
		case st == "assigned" && (drv == w.uid("Suresh") || drv == w.uid("Meena")):
			outcomes["cover"]++
			if !r.boolean("is_cover") {
				t.Errorf("iteration %d: cover ride is_cover false", i)
			}
			if cancel.Status == http.StatusOK && !contains(idsUnder(cancel.Map(t), "rides_covered"), pr) {
				t.Errorf("iteration %d: cover kept it but the cancel didn't report it: %s", i, cancel.Body)
			}
			if skip != nil && skip.Status == http.StatusOK {
				t.Errorf("iteration %d: skip 200 but the ride is assigned", i)
			}
		case st == "assigned" && drv == w.uid("Ravi"):
			outcomes["Ravi"]++
			if r.boolean("is_cover") {
				t.Errorf("iteration %d: Ravi's ride is_cover", i)
			}
			if skip != nil && skip.Status == http.StatusOK {
				t.Errorf("iteration %d: skip 200 but the ride is assigned", i)
			}
		default:
			t.Errorf("iteration %d: ride %s / %s", i, st, w.driverName(t, drv))
		}
		if open != 0 {
			t.Errorf("iteration %d: %d open offers left on Priya's ride", i, open)
		}
		if n := w.count(t, `SELECT count(*) FROM offer_recipients r JOIN offers f ON f.id = r.offer_id
			WHERE f.ride_id = $1 AND r.result = 'picked'`, pr); n > 1 {
			t.Errorf("iteration %d: %d drivers picked", i, n)
		}
		if n := w.pushes("Suresh", pushR4Covering) + w.pushes("Meena", pushR4Covering); n > 1 {
			t.Errorf("iteration %d: %d covering pushes", i, n)
		}
		w.expectAssigned(t, ak, "Ravi", false)
	}
	t.Logf("outcomes: %v", outcomes)
	if n := w.count(t, `SELECT count(*) FROM rides r WHERE r.status = 'skipped' AND EXISTS (
		SELECT 1 FROM offers o WHERE o.ride_id = r.id AND o.status IN ('open', 'closing'))`); n != 0 {
		t.Errorf("%d skipped rides with an open offer", n)
	}
}
