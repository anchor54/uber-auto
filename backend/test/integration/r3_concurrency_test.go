package integration

// R3 races: R3-I20 (rider skip against the driver's give-up) and a rider
// change racing the one-ride offer's pick. Contract: r3_helpers_test.go.

import (
	"net/http"
	"sync"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// R3-I20: Skip and Ravi's ride.give_up for the same ride in two goroutines,
// 50 times -> always exactly one wins; the other 409; never a skipped ride
// with an open offer.
//
// SPEC-AMBIGUITY: R3.1 allows skipping a needs_driver ride, so when the
// give-up commits first the skip may still succeed on the needs_driver ride
// (re-reading the driver, as the spec's lock rule says), closing the new
// offer as cancelled. The test accepts exactly these outcomes:
//   skip 200 + give-up 409  -> skipped, no open offer
//   give-up 200 + skip 409  -> needs_driver with one open offer
//   give-up 200 + skip 200  -> skipped, its offer closed (no open offer)
// and never a 5xx, never both 409, never skipped with an open offer.
func TestR3_I20_RaceSkipAgainstGiveUp(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	priya, ravi := w.as(t, "Priya"), w.as(t, "Ravi")
	ravID := w.uid("Ravi")

	outcomes := map[string]int{}
	for i := 0; i < 50; i++ {
		// Fresh assigned ride with no offers.
		w.exec(t, `DELETE FROM offers WHERE ride_id = $1`, id)
		w.exec(t, `UPDATE rides SET status = 'assigned', driver_id = $2, rider_changed = false, skip_reason = NULL,
			give_up_reason = NULL, previous_driver_id = NULL, version = version + 1 WHERE id = $1`, id, ravID)

		var skipR, giveR *testkit.Resp
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(2)
		go func() {
			defer wg.Done()
			<-start
			skipR = priya.Do(t, http.MethodPost, pathR3Skip, map[string]any{"ride_ids": []string{id}})
		}()
		go func() {
			defer wg.Done()
			<-start
			giveR = ravi.Do(t, http.MethodPost, pathDrvRide(id, actGiveUp), map[string]any{"reason": "personal"})
		}()
		close(start)
		wg.Wait()

		if skipR.Status >= 500 || giveR.Status >= 500 {
			t.Fatalf("iteration %d: skip %d %s / give-up %d %s", i, skipR.Status, skipR.Body, giveR.Status, giveR.Body)
		}
		r := w.ride(t, id)
		st := r.str("status")
		open := len(w.openRideOffers(t, id))
		if st == "skipped" && open != 0 {
			t.Fatalf("iteration %d: skipped ride with %d open offers", i, open)
		}
		ok := func(s, g int) bool { return skipR.Status == s && giveR.Status == g }
		switch {
		case ok(http.StatusOK, http.StatusConflict):
			outcomes["skip won"]++
			if st != "skipped" {
				t.Errorf("iteration %d: skip won but ride is %s", i, st)
			}
			if r.str("driver_id") != "" && r.str("driver_id") != ravID {
				t.Errorf("iteration %d: skipped ride moved to another driver", i)
			}
		case ok(http.StatusConflict, http.StatusOK):
			outcomes["give-up won"]++
			if st != "needs_driver" || open != 1 || !r.null("driver_id") {
				t.Errorf("iteration %d: give-up won but ride %s, %d open offers, driver %q", i, st, open, r.str("driver_id"))
			}
		case ok(http.StatusOK, http.StatusOK):
			outcomes["give-up then skip"]++
			if st != "skipped" {
				t.Errorf("iteration %d: both succeeded but ride is %s, want skipped", i, st)
			}
		default:
			t.Errorf("iteration %d: skip %d %s / give-up %d %s (want exactly one 409, or give-up then skip)",
				i, skipR.Status, skipR.Body, giveR.Status, giveR.Body)
		}
	}
	t.Logf("outcomes: %v", outcomes)
	if n := w.count(t, `SELECT count(*) FROM rides r WHERE r.status = 'skipped' AND EXISTS (
		SELECT 1 FROM offers o WHERE o.ride_id = r.id AND o.status IN ('open', 'closing'))`); n != 0 {
		t.Errorf("%d skipped rides with an open offer", n)
	}
}

// Rider change racing a driver pick: six of Priya's rides are moved to 09:30
// (doesn't fit Ravi) and go to one-ride offers; Suresh is interested in all.
// At the window's end the sweeper's pick and Priya's skips of those rides run
// at the same time. Each ride ends either skipped (skip won or came after
// the pick) with no open offer, or assigned to Suresh with the skip refused
// (409); never a 5xx, never a skipped ride with an open offer, never a
// needs_driver ride left without an offer, never an overlap for Suresh.
func TestR3_Race_RiderChangeAgainstPick(t *testing.T) {
	dates := []string{"2026-11-18", "2026-11-20", "2026-11-23", "2026-11-25", "2026-11-27", "2026-11-30"}
	for iter := 0; iter < 3; iter++ {
		w := startR3(t)
		var ids []string
		for _, d := range dates {
			id := w.rideID(t, d, "outbound")
			expectStatus(t, w.change(t, "Priya", id, "09:30", true), http.StatusOK)
			ids = append(ids, id)
		}
		w.Sweep(t)
		for _, id := range ids {
			off := w.expectOneRideOffer(t, id)
			w.markInterested(t, "Suresh", off.ID)
		}
		w.Advance(t, 5*time.Minute)
		priya := w.as(t, "Priya")

		resps := make([]*testkit.Resp, len(ids))
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(1 + len(ids))
		go func() {
			defer wg.Done()
			<-start
			w.Sweep(t)
		}()
		for i, id := range ids {
			go func(i int, id string) {
				defer wg.Done()
				<-start
				resps[i] = priya.Do(t, http.MethodPost, pathR3Skip, map[string]any{"ride_ids": []string{id}})
			}(i, id)
		}
		close(start)
		wg.Wait()
		w.Sweep(t) // settle anything the race left due

		for i, id := range ids {
			r := w.ride(t, id)
			st := r.str("status")
			open := len(w.openRideOffers(t, id))
			switch resps[i].Status {
			case http.StatusOK:
				if st != "skipped" || open != 0 {
					t.Errorf("iter %d %s: skip 200 but ride %s with %d open offers", iter, dates[i], st, open)
				}
			case http.StatusConflict:
				if st != "assigned" || r.str("driver_id") != w.uid("Suresh") || open != 0 {
					t.Errorf("iter %d %s: skip 409 but ride %s, driver %s, %d open offers", iter, dates[i], st,
						w.driverName(t, r.str("driver_id")), open)
				}
			default:
				t.Errorf("iter %d %s: skip %d %s", iter, dates[i], resps[i].Status, resps[i].Body)
			}
			if st == "needs_driver" && open == 0 {
				t.Errorf("iter %d %s: needs_driver with no offer", iter, dates[i])
			}
			if d := r.str("driver_id"); st == "assigned" && d != w.uid("Suresh") {
				t.Errorf("iter %d %s: assigned to %s, want Suresh", iter, dates[i], w.driverName(t, d))
			}
		}
		if n := w.count(t, `SELECT count(*) FROM rides r WHERE r.status = 'skipped' AND EXISTS (
			SELECT 1 FROM offers o WHERE o.ride_id = r.id AND o.status IN ('open', 'closing'))`); n != 0 {
			t.Errorf("iter %d: %d skipped rides with an open offer", iter, n)
		}
	}
}
