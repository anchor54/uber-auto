package integration

// D5 races: D5-I14 (admin confirms while subscription_lapse runs) and a
// double "I've paid" tap. Contract: d5_helpers_test.go.

import (
	"context"
	"net/http"
	"sync"
	"testing"

	"commute-backend/internal/testkit"
)

// D5-I14: admin.confirm_payment and RunOnce at 5 Dec 00:05 in two goroutines,
// 50 times -> always live, paid to 31 Dec; when the pause won first, the
// rides come back as in I11 (assigned to Ravi, offers cancelled).
func TestD5_I14_RaceConfirmAgainstLapse(t *testing.T) {
	w := startD5(t)
	w.sweepAt(t, d5Dec(4, 23, 0)) // rides to 18 Dec, no pause yet
	ravi := w.uid("Ravi")
	admin := w.d5api(t, "Admin")
	w.as(t, "Ravi")
	rides := w.seriesRides(t, d5Date(5), d5Date(18))
	if len(rides) < holdRides {
		t.Fatalf("%d rides 5..18 Dec, want at least %d", len(rides), holdRides)
	}
	outcomes := map[string]int{}
	for i := 0; i < 50; i++ {
		// Reset: Ravi live, unpaid, every ride from 5 Dec his, no offers.
		w.exec(t, `UPDATE drivers SET status = 'live', subscription_until = '2026-11-30', paused_at = NULL,
			hold_until = NULL WHERE user_id = $1`, ravi)
		w.exec(t, `DELETE FROM subscription_payments WHERE driver_id = $1 AND period_start >= '2026-12-01'`, ravi)
		for _, id := range rides {
			w.exec(t, `DELETE FROM offers WHERE ride_id = $1`, id)
			w.exec(t, `UPDATE rides SET status = 'assigned', driver_id = $2, is_cover = false, previous_driver_id = NULL,
				needs_driver_reason = NULL, fail_reason = NULL, failed_at = NULL, version = version + 1 WHERE id = $1`, id, ravi)
		}
		pausedBefore := w.statusEvents(t, "Ravi", "paused")
		w.Clock.Set(d5Dec(1, 10, 0))
		pay := w.claimOK(t, "2026-12-01", "2026-12-31")
		w.Clock.Set(d5Dec(5, 0, 5))

		var conf *testkit.Resp
		var confErr, sweepErr error
		var wg sync.WaitGroup
		start := make(chan struct{})
		wg.Add(2)
		go func() {
			defer wg.Done()
			<-start
			conf, confErr = admin.raw(http.MethodPost, pathAdminConfirmPay(pay), nil)
		}()
		go func() {
			defer wg.Done()
			<-start
			_, sweepErr = w.Sweeper.RunOnce(context.Background())
		}()
		close(start)
		wg.Wait()
		if confErr != nil || sweepErr != nil {
			t.Fatalf("iteration %d: confirm err %v, sweep err %v", i, confErr, sweepErr)
		}
		if conf.Status != http.StatusOK {
			t.Fatalf("iteration %d: confirm %d %s", i, conf.Status, conf.Body)
		}

		if d := w.driverRow(t, "Ravi"); d != (d5Driver{Status: "live", SubUntil: "2026-12-31"}) {
			t.Fatalf("iteration %d: Ravi %+v, want live paid to 2026-12-31 with no pause", i, d)
		}
		pauseWon := w.statusEvents(t, "Ravi", "paused") > pausedBefore
		if pauseWon {
			outcomes["pause first"]++
		} else {
			outcomes["confirm first"]++
		}
		for _, id := range rides {
			r := w.ride(t, id)
			if r.str("status") != "assigned" || r.str("driver_id") != ravi {
				t.Fatalf("iteration %d (pause won %v): ride %s (%s) %s / %q, want assigned to Ravi",
					i, pauseWon, id, r.str("local_date"), r.str("status"), r.str("driver_id"))
			}
			for _, o := range w.rideOffers(t, id) {
				if o.Status == "open" || o.Status == "closing" {
					t.Fatalf("iteration %d: ride %s still has a running offer %+v", i, id, o)
				}
				if pauseWon && o.Outcome != "cancelled" {
					t.Errorf("iteration %d: ride %s offer %+v, want cancelled", i, id, o)
				}
			}
			if !pauseWon && len(w.rideOffers(t, id)) != 0 {
				t.Errorf("iteration %d: confirm won but ride %s got offers", i, id)
			}
		}
	}
	t.Logf("outcomes: %v (keys %v)", outcomes, sortedKeys(outcomes))
}

// Two "I've paid" taps at once: one claim, the other 409 already_claimed.
func TestD5_Edge_DoubleClaimRace(t *testing.T) {
	w := startD5(t)
	ravi := w.d5api(t, "Ravi")
	w.Clock.Set(d5Dec(1, 10, 0))
	for i := 0; i < 20; i++ {
		w.exec(t, `DELETE FROM subscription_payments WHERE driver_id = $1 AND period_start >= '2026-12-01'`, w.uid("Ravi"))
		var res [2]*testkit.Resp
		var errs [2]error
		var wg sync.WaitGroup
		start := make(chan struct{})
		for k := 0; k < 2; k++ {
			wg.Add(1)
			go func(k int) {
				defer wg.Done()
				<-start
				res[k], errs[k] = ravi.raw(http.MethodPost, pathD5Payments, map[string]string{"period_start": "2026-12-01"})
			}(k)
		}
		close(start)
		wg.Wait()
		ok, dup := 0, 0
		for k := 0; k < 2; k++ {
			if errs[k] != nil {
				t.Fatalf("iteration %d: %v", i, errs[k])
			}
			switch res[k].Status {
			case http.StatusOK, http.StatusCreated:
				ok++
			case http.StatusConflict:
				expectError(t, res[k], http.StatusConflict, "already_claimed")
				dup++
			default:
				t.Fatalf("iteration %d: claim %d %s", i, res[k].Status, res[k].Body)
			}
		}
		if ok != 1 || dup != 1 {
			t.Fatalf("iteration %d: %d claims made and %d refused, want 1 and 1", i, ok, dup)
		}
		if n := w.count(t, `SELECT count(*) FROM subscription_payments WHERE driver_id = $1 AND period_start = '2026-12-01'`,
			w.uid("Ravi")); n != 1 {
			t.Fatalf("iteration %d: %d payment rows, want 1", i, n)
		}
	}
}
