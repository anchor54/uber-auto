package integration

// R6+D6 races: R6-I4 (the pick runs once with two ride.get calls and RunOnce
// at the same time) and the rider cancelling while the pick runs.
// Contract: r6_d6_helpers_test.go.

import (
	"net/http"
	"sync"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// R6-I4: at 11:10:31 two goroutines call ride.get while RunOnce runs ->
// exactly one pick and one set of pushes. Repeated 8 times.
func TestR6_I4_PickRunsOnce(t *testing.T) {
	w := startR6(t)
	w.as(t, "Kavya")
	w.as(t, "Imran")
	for i := 0; i < 8; i++ {
		w.sendLocation(t, "Imran", r6LocImran)
		id := w.bookNow(t)
		o := w.liveOffer(t, id)
		w.markInterested(t, "Imran", o.ID)
		w.Advance(t, 31*time.Second)

		var wg sync.WaitGroup
		gate := make(chan struct{})
		var gets [2]*testkit.Resp
		for g := 0; g < 2; g++ {
			wg.Add(1)
			go func(g int) {
				defer wg.Done()
				<-gate
				gets[g] = w.as(t, "Kavya").Do(t, http.MethodGet, pathR6Ride(id), nil)
			}(g)
		}
		wg.Add(1)
		go func() { defer wg.Done(); <-gate; w.Sweep(t) }()
		close(gate)
		wg.Wait()

		for g, r := range gets {
			if r.Status != http.StatusOK {
				t.Fatalf("iteration %d: ride.get %d: %d %s", i, g, r.Status, r.Body)
			}
		}
		r := w.ride(t, id)
		if r.str("status") != "on_the_way" || r.str("driver_id") != w.uid("Imran") {
			t.Fatalf("iteration %d: ride %s with %s, want on_the_way with Imran", i, r.str("status"), w.driverName(t, r.str("driver_id")))
		}
		if n := w.pickedCount(t, id); n != 1 {
			t.Errorf("iteration %d: %d picks, want 1", i, n)
		}
		if n := len(w.offersOf(t, id)); n != 1 {
			t.Errorf("iteration %d: %d offers, want 1", i, n)
		}
		w.expectOutbox(t, "Kavya", id, 1, pushR6ImranAway)
		w.expectOutbox(t, "Imran", id, 1, pushR6GotIt)
		if n := w.count(t, `SELECT count(*) FROM events WHERE entity_id = $1 AND data->>'new_status' = 'on_the_way'`, id); n != 1 {
			t.Errorf("iteration %d: %d on_the_way events, want 1", i, n)
		}
		expectStatus(t, w.cancel(t, "Kavya", id, nil), http.StatusOK) // free Kavya and Imran for the next run
	}
}

// The rider cancels in the same moment as the pick: the ride lock serialises
// them. Either the cancel comes first (no pick) or the pick does and the free
// cancel then cancels it and tells Imran. The ride always ends cancelled and
// Imran never keeps it. Repeated 15 times.
func TestR6_CancelWhilePickRuns(t *testing.T) {
	w := startR6(t)
	w.as(t, "Kavya")
	w.as(t, "Imran")
	outcomes := map[string]int{}
	for i := 0; i < 15; i++ {
		w.sendLocation(t, "Imran", r6LocImran)
		id := w.bookNow(t)
		w.markInterested(t, "Imran", w.liveOffer(t, id).ID)
		w.Advance(t, 31*time.Second)

		var cancel *testkit.Resp
		var wg sync.WaitGroup
		gate := make(chan struct{})
		wg.Add(3)
		go func() { defer wg.Done(); <-gate; cancel = w.cancel(t, "Kavya", id, nil) }()
		go func() { defer wg.Done(); <-gate; w.Sweep(t) }()
		go func() { defer wg.Done(); <-gate; w.as(t, "Imran").Do(t, http.MethodGet, pathOffer(w.offersOf(t, id)[0].ID), nil) }()
		close(gate)
		wg.Wait()
		w.Sweep(t) // settle

		if cancel.Status != http.StatusOK {
			t.Fatalf("iteration %d: cancel %d %s", i, cancel.Status, cancel.Body)
		}
		r := w.ride(t, id)
		if r.str("status") != "cancelled" {
			t.Fatalf("iteration %d: ride %s, want cancelled", i, r.str("status"))
		}
		if n := w.count(t, `SELECT count(*) FROM rides WHERE driver_id = $1 AND status IN ('assigned','on_the_way')
			AND series_id IS NULL`, w.uid("Imran")); n != 0 {
			t.Fatalf("iteration %d: Imran holds %d one-time rides", i, n)
		}
		w.expectNoLiveOffer(t, id)
		switch w.pickedCount(t, id) {
		case 0:
			outcomes["cancel first"]++
			if o := w.offersOf(t, id); len(o) != 1 || o[0].Outcome != "cancelled" {
				t.Errorf("iteration %d: offers %+v, want one, cancelled", i, o)
			}
			w.expectOutbox(t, "Imran", id, 0, pushR6GotIt)
		case 1:
			outcomes["pick first"]++
			w.expectOutbox(t, "Imran", id, 1, pushR6Cancelled)
		default:
			t.Errorf("iteration %d: more than one pick", i)
		}
	}
	t.Logf("outcomes: %v", outcomes)
}
