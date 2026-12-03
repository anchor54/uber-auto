package integration

// R4+D4 spec scenarios R4-I1 .. R4-I19 (R4-I10, the race, is in
// r4_d4_concurrency_test.go). Contract: r4_d4_helpers_test.go.

import (
	"net/http"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// R4-I1: Ravi leave.add Wed 18 Nov; Suresh and Anil interested; clock 21:05;
// RunOnce (shuffle: Anil, Suresh) -> both Wednesday rides needs_driver, then
// Priya's ride -> Suresh, is_cover; Anil clashed, Suresh picked; pushes;
// Friday still Ravi.
func TestR4_I1_LeaveAndCoverFound(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Anil", "Suresh"))
	pr, ak := w.priyaWed(t), w.ankitWed(t)

	t.Run("preview", func(t *testing.T) {
		r := w.post(t, "Ravi", pathD4LeavePreview, leaveBody(wed18, wed18))
		expectStatus(t, r, http.StatusOK)
		m := r.Map(t)
		if n := int(num(t, m["ride_count"], "ride_count")); n != 2 {
			t.Errorf("preview ride_count %d, want 2: %s", n, r.Body)
		}
		if !containsString(r.Body, "Priya") || !containsString(r.Body, "Ankit") {
			t.Errorf("preview doesn't group by Priya and Ankit: %s", r.Body)
		}
		if n := w.count(t, `SELECT count(*) FROM driver_leave`); n != 0 {
			t.Errorf("preview saved %d leave rows", n)
		}
		w.expectAssigned(t, pr, "Ravi", false)
	})

	leaveID, resp := w.leaveAddOK(t, "Ravi", wed18, wed18)
	if leaveID == "" {
		t.Fatal("no leave id")
	}
	if got := idsUnder(resp, "rides"); !contains(got, pr) || !contains(got, ak) {
		t.Errorf("leave.add rides %v, want Priya's %s and Ankit's %s", got, pr, ak)
	}
	if n := w.count(t, `SELECT count(*) FROM driver_leave WHERE driver_id = $1 AND from_date = $2::date
		AND to_date = $2::date AND cancelled_at IS NULL`, w.uid("Ravi"), wed18); n != 1 {
		t.Errorf("%d driver_leave rows for Ravi on Wed 18, want 1", n)
	}
	var offs = map[string]offerRow{}
	for _, id := range []string{pr, ak} {
		w.expectNeedsDriver(t, id)
		if p := w.ride(t, id).str("previous_driver_id"); p != "" && p != w.uid("Ravi") {
			t.Errorf("ride %s previous_driver_id %s, want Ravi", id, p)
		}
		o := w.expectOneRideOffer(t, id)
		if !o.OpenedAt.Equal(at(16, 21, 0)) || !o.ExpiresAt.Equal(at(16, 21, 5)) {
			t.Errorf("offer %+v, want opened 21:00, expiring 21:05", o)
		}
		if got := w.offerCol(t, o.ID, "reason"); got != "leave" {
			t.Errorf("offer reason %q, want leave", got)
		}
		w.expectRecipients(t, o.ID, "Suresh", "Anil", "Meena")
		if w.eventsFor(t, id) == 0 {
			t.Errorf("no events row for ride %s", id)
		}
		offs[id] = o
	}
	w.Sweep(t) // send the outbox (nothing is due yet)
	w.expectPushWith(t, "Priya", pushR4OffWed, pushR4FindingYou)
	w.expectPushWith(t, "Ankit", pushR4OffWed, pushR4FindingYou)
	for _, d := range []string{"Suresh", "Anil", "Meena"} {
		if w.pushesAbout(t, d, pushR4OneRide, pr) != 1 {
			t.Errorf("%s: want one %q push for Priya's ride; got %q", d, pushR4OneRide, w.pushTextsTo(d))
		}
	}

	t.Run("Requests lists the one-ride offer", func(t *testing.T) {
		r := w.as(t, "Suresh").Do(t, http.MethodGet, pathOffers, nil)
		expectStatus(t, r, http.StatusOK)
		o := findObj(anyJSON(t, r), offs[pr].ID)
		if o == nil {
			t.Fatalf("Suresh's offers.list has no %s: %s", offs[pr].ID, r.Body)
		}
		if k, _ := o["kind"].(string); k != "ride" {
			t.Errorf("offer kind %q, want ride", k)
		}
		if rid, _ := o["ride_id"].(string); rid != pr {
			t.Errorf("offer ride_id %q, want %s", rid, pr)
		}
	})
	t.Run("rider sees finding", func(t *testing.T) {
		r := w.as(t, "Priya").Do(t, http.MethodGet, pathRidesNext, nil)
		expectStatus(t, r, http.StatusOK)
		ride := findObj(anyJSON(t, r), pr)
		if ride == nil {
			t.Fatalf("rides.next has no Wed ride: %s", r.Body)
		}
		if strOf(ride, "status") != "needs_driver" || ride["finding"] != true {
			t.Errorf("rides.next ride status %v finding %v, want needs_driver / true", ride["status"], ride["finding"])
		}
		if c := w.leaveRide(t, "Ravi", pr); strOf(c, "cover_status") != "finding" {
			t.Errorf("leave.list cover_status %v, want finding", c["cover_status"])
		}
	})

	w.markInterested(t, "Suresh", offs[pr].ID)
	w.markInterested(t, "Anil", offs[pr].ID)
	w.Push.Reset()
	w.setAt(16, 21, 5)
	w.Sweep(t)

	w.expectAssigned(t, pr, "Suresh", true)
	if o := w.offer(t, offs[pr].ID); o.Status != "closed" || o.Outcome != "assigned" {
		t.Errorf("Priya's offer %+v, want closed / assigned", o)
	}
	if got := w.result(t, offs[pr].ID, "Anil"); got != "clashed" {
		t.Errorf("Anil result %q, want clashed", got)
	}
	if got := w.result(t, offs[pr].ID, "Suresh"); got != "picked" {
		t.Errorf("Suresh result %q, want picked", got)
	}
	w.expectPushWith(t, "Priya", "Suresh", pushR4WillPick)
	w.expectPushes(t, "Suresh", pushR4Covering, 1)
	w.expectSomePush(t, "Anil", pushNotPicked)
	w.expectPushWith(t, "Ravi", "Suresh "+pushR4IsCovering, "Priya")

	// Ankit's ride: nobody interested -> round 2.
	w.expectNeedsDriver(t, ak)
	if o := w.latestRideOffer(t, ak); o.Round != 2 || o.Status != "open" {
		t.Errorf("Ankit's offer %+v, want round 2 open", o)
	}

	t.Run("Friday and next week still Ravi", func(t *testing.T) {
		for _, d := range []string{"2026-11-20", "2026-11-23", "2026-11-25"} {
			w.expectAssigned(t, w.rideOn(t, "Priya", d), "Ravi", false)
		}
	})
	t.Run("rider and driver views", func(t *testing.T) {
		r := w.as(t, "Priya").Do(t, http.MethodGet, pathRidesNext, nil)
		expectStatus(t, r, http.StatusOK)
		ride := findObj(anyJSON(t, r), pr)
		if ride == nil {
			t.Fatalf("rides.next has no Wed ride: %s", r.Body)
		}
		if ride["is_cover"] != true {
			t.Errorf("rides.next is_cover %v, want true", ride["is_cover"])
		}
		if d, _ := ride["driver"].(map[string]any); d == nil || !containsString([]byte(strOf(d, "name")), "Suresh") {
			t.Errorf("rides.next driver %v, want Suresh", ride["driver"])
		}
		if got := strOf(ride, "regular_driver_next_date"); got != "2026-11-20" {
			t.Errorf("regular_driver_next_date %q, want 2026-11-20", got)
		}
		c := w.leaveRide(t, "Ravi", pr)
		if strOf(c, "cover_status") != "covered" {
			t.Errorf("leave.list cover_status %v, want covered", c["cover_status"])
		}
		if cv, _ := c["cover"].(map[string]any); cv == nil || !containsString([]byte(strOf(cv, "name")), "Suresh") {
			t.Errorf("leave.list cover %v, want Suresh", c["cover"])
		}
		run := w.as(t, "Suresh").Do(t, http.MethodGet, pathDrvRunFrom(wed18, 1), nil)
		expectStatus(t, run, http.StatusOK)
		if findObj(anyJSON(t, run), pr) == nil {
			t.Errorf("Suresh's Wed run lacks the cover ride: %s", run.Body)
		}
	})
}

// R4-I2: as I1 -> Ravi has no recipient row on either offer (any round).
func TestR4_I2_PreviousDriverExcluded(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Anil", "Suresh"))
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.markInterested(t, "Suresh", w.expectOneRideOffer(t, pr).ID)
	w.markInterested(t, "Anil", w.expectOneRideOffer(t, pr).ID)
	w.closeRide(t) // Priya's assigned; Ankit's goes to round 2
	w.closeRide(t) // Ankit's round 3
	for _, id := range []string{pr, ak} {
		if w.everRecipient(t, id, "Ravi") {
			t.Errorf("Ravi is a recipient of an offer for ride %s", id)
		}
		if w.everRecipient(t, id, "Vijay") {
			t.Errorf("bike driver Vijay is a recipient of an offer for ride %s", id)
		}
	}
	r := w.as(t, "Ravi").Do(t, http.MethodGet, pathOffers, nil)
	expectStatus(t, r, http.StatusOK)
	for _, o := range append(w.rideOffers(t, pr), w.rideOffers(t, ak)...) {
		if findObj(anyJSON(t, r), o.ID) != nil {
			t.Errorf("Ravi's offers.list shows offer %s", o.ID)
		}
	}
	if w.pushes("Ravi", pushR4OneRide)+w.pushes("Ravi", pushR4StillOpen) != 0 {
		t.Errorf("Ravi got offer pushes: %q", w.pushTextsTo("Ravi"))
	}
}

// R4-I3: leave; three windows with no interest -> rounds 2 and 3 push only
// non-responders; after round 3 failed, fail_reason no_driver; Priya told.
func TestR4_I3_NobodyInterestedThreeRounds(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.Sweep(t)
	for round := 1; round <= 3; round++ {
		o := w.latestRideOffer(t, pr)
		if o.Round != round || o.Status != "open" {
			t.Fatalf("before close %d: offer %+v, want round %d open", round, o, round)
		}
		if want := at(16, 21, 5*round); !o.ExpiresAt.Equal(want) {
			t.Errorf("round %d expires %s, want %s", round, o.ExpiresAt.In(ist), want.In(ist))
		}
		w.expectRecipients(t, o.ID, "Suresh", "Anil", "Meena")
		w.closeRide(t)
	}
	r := w.expectRideStatus(t, pr, "failed")
	if got := r.str("fail_reason"); got != "no_driver" {
		t.Errorf("fail_reason %q, want no_driver", got)
	}
	offs := w.rideOffers(t, pr)
	if len(offs) != 3 {
		t.Errorf("%d offers, want 3 rounds: %+v", len(offs), offs)
	}
	if o := offs[len(offs)-1]; o.Status != "closed" || o.Outcome != "no_fit" {
		t.Errorf("last round %+v, want closed / no_fit", o)
	}
	for _, d := range []string{"Suresh", "Anil", "Meena"} {
		if n := w.pushesAbout(t, d, pushR4OneRide, pr); n != 1 {
			t.Errorf("%s: %d round-1 pushes, want 1; %q", d, n, w.pushTextsTo(d))
		}
		if n := w.pushesAbout(t, d, pushR4StillOpen, pr); n != 2 {
			t.Errorf("%s: %d \"Still open\" pushes, want 2 (rounds 2 and 3); %q", d, n, w.pushTextsTo(d))
		}
	}
	w.expectPushes(t, "Priya", pushR4CouldntFind, 1)
	w.closeRide(t)
	if n := len(w.rideOffers(t, pr)); n != 3 {
		t.Errorf("a fourth round opened: %d offers", n)
	}
}

// R4-I4: Suresh interested in round 1 but clashed (temporary ride); that ride
// deleted; Meena interested in round 2 -> round 2 excludes Suresh; Meena picked.
func TestR4_I4_ClashedDriverLeftOutOfLaterRounds(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	tmp := w.coverRide(t, "Suresh", wed18, 8, 0, 9, 30)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o1 := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o1.ID)
	w.closeRide(t)
	if got := w.result(t, o1.ID, "Suresh"); got != "clashed" {
		t.Errorf("Suresh round 1 result %q, want clashed", got)
	}
	o2 := w.latestRideOffer(t, pr)
	if o2.Round != 2 || o2.Status != "open" {
		t.Fatalf("offer %+v, want round 2 open", o2)
	}
	w.expectRecipients(t, o2.ID, "Anil", "Meena")
	w.exec(t, `DELETE FROM rides WHERE id = $1`, tmp)
	w.Push.Reset()
	w.markInterested(t, "Meena", o2.ID)
	r := w.as(t, "Suresh").Do(t, http.MethodPost, pathMarkInterested(o2.ID), nil)
	expectStatus(t, r, http.StatusForbidden, http.StatusNotFound)
	w.closeRide(t)
	w.expectAssigned(t, pr, "Meena", true)
	if got := w.result(t, o2.ID, "Meena"); got != "picked" {
		t.Errorf("Meena result %q, want picked", got)
	}
	if n := w.pushesAbout(t, "Suresh", pushR4StillOpen, pr); n != 0 {
		t.Errorf("Suresh got %d round-2 pushes, want 0", n)
	}
}

// R4-I5: a one-ride offer whose round 1 closes at pickup - 8 min with nobody
// fitting -> no round 2; ride failed.
func TestR4_I5_TooLateForAnotherRound(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.setAt(18, 8, 17)
	w.drvOK(t, "Ravi", pr, actGiveUp, map[string]any{"reason": "vehicle"})
	o := w.expectOneRideOffer(t, pr)
	if !o.ExpiresAt.Equal(at(18, 8, 22)) {
		t.Errorf("offer expires %s, want 08:22", o.ExpiresAt.In(ist))
	}
	if got := w.offerCol(t, o.ID, "reason"); got != "gave_up" {
		t.Errorf("offer reason %q, want gave_up", got)
	}
	w.markInterested(t, "Anil", o.ID) // clashes (Kavya 09:00)
	w.Push.Reset()
	w.setAt(18, 8, 22)
	w.Sweep(t)
	if got := w.result(t, o.ID, "Anil"); got != "clashed" {
		t.Errorf("Anil result %q, want clashed", got)
	}
	if n := len(w.rideOffers(t, pr)); n != 1 {
		t.Errorf("%d offers, want 1 (no round 2 at pickup - 8 min)", n)
	}
	r := w.expectRideStatus(t, pr, "failed")
	if got := r.str("fail_reason"); got != "no_driver" {
		t.Errorf("fail_reason %q, want no_driver", got)
	}
	w.expectNoOpenRideOffer(t, pr)
	w.expectPushes(t, "Priya", pushR4CouldntFind, 1)
}

// R4-I6: leave; Priya skips the Wednesday ride; the offer closes with Suresh
// interested -> pick stops; outcome cancelled; Suresh told; ride stays skipped.
func TestR4_I6_RiderSkipsDuringOffer(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o.ID)
	w.Push.Reset()
	w.skipOK(t, pr)
	w.closeRide(t)
	w.closeRide(t)
	r := w.expectRideStatus(t, pr, "skipped")
	if !r.null("driver_id") {
		t.Errorf("skipped ride has driver %s", w.driverName(t, r.str("driver_id")))
	}
	if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "cancelled" {
		t.Errorf("offer %+v, want closed / cancelled", got)
	}
	if n := len(w.rideOffers(t, pr)); n != 1 {
		t.Errorf("%d offers, want 1 (no new round)", n)
	}
	w.expectPushes(t, "Suresh", pushR4NoLongerNeed, 1)
	w.expectPushes(t, "Suresh", pushR4Covering, 0)
}

// R4-I7: two one-ride offers the same Wednesday morning (Priya 08:30 via
// Ravi's leave; Kavya 09:00 via Anil's give-up -- the spec's "08:40 another
// rider"), Suresh interested in both, both close in one RunOnce -> Suresh gets
// exactly one; the other records him clashed; never both; no overlap error.
func TestR4_I7_OneDriverTwoCoversSameMinute(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Suresh"))
	pr, kv := w.priyaWed(t), w.rideOn(t, "Kavya", wed18)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.drvOK(t, "Anil", kv, actGiveUp, map[string]any{"reason": "personal"})
	op, ok2 := w.expectOneRideOffer(t, pr), w.expectOneRideOffer(t, kv)
	w.markInterested(t, "Suresh", op.ID)
	w.markInterested(t, "Suresh", ok2.ID)
	w.setAt(16, 21, 5)
	w.Sweep(t) // fails the test on a sweep error (e.g. the overlap constraint)

	got := 0
	for _, id := range []string{pr, kv} {
		if w.ride(t, id).str("driver_id") == w.uid("Suresh") {
			got++
		}
	}
	if got != 1 {
		t.Fatalf("Suresh holds %d of the two rides, want exactly 1", got)
	}
	results := []string{w.result(t, op.ID, "Suresh"), w.result(t, ok2.ID, "Suresh")}
	if !(results[0] == "picked" && results[1] == "clashed" || results[0] == "clashed" && results[1] == "picked") {
		t.Errorf("Suresh results %v, want one picked and one clashed", results)
	}
	for _, id := range []string{pr, kv} {
		r := w.ride(t, id)
		if r.str("driver_id") == w.uid("Suresh") {
			continue
		}
		if st := r.str("status"); st != "needs_driver" {
			t.Errorf("other ride %s, want needs_driver (round 2)", st)
		} else if o := w.latestRideOffer(t, id); o.Round != 2 || o.Status != "open" {
			t.Errorf("other ride's offer %+v, want round 2 open", o)
		} else if _, in := w.recipients(t, o.ID)[w.uid("Suresh")]; in {
			t.Errorf("Suresh is a round-2 recipient of the ride he clashed on")
		}
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE driver_id = $1 AND local_date = $2::date
		AND status IN ('assigned','on_the_way')`, w.uid("Suresh"), wed18); n != 1 {
		t.Errorf("Suresh has %d rides on Wed 18, want 1", n)
	}
}

// R4-I8: leave; cancel within the window -> offers closed cancelled; rides back
// to Ravi; Priya told "Ravi is driving you after all".
func TestR4_I8_CancelLeaveBeforeCovers(t *testing.T) {
	w := startR4(t)
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	leaveID, _ := w.leaveAddOK(t, "Ravi", wed18, wed18)
	op := w.expectOneRideOffer(t, pr)
	oa := w.expectOneRideOffer(t, ak)
	w.markInterested(t, "Suresh", op.ID)
	w.setAt(16, 21, 2)
	r := w.leaveCancel(t, "Ravi", leaveID)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	if got := idsUnder(m, "rides_returned"); !contains(got, pr) || !contains(got, ak) {
		t.Errorf("rides_returned %v, want both Wednesday rides", got)
	}
	for _, o := range []offerRow{op, oa} {
		if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "cancelled" {
			t.Errorf("offer %+v, want closed / cancelled", got)
		}
	}
	w.expectAssigned(t, pr, "Ravi", false)
	w.expectAssigned(t, ak, "Ravi", false)
	if n := w.count(t, `SELECT count(*) FROM driver_leave WHERE id = $1 AND cancelled_at IS NOT NULL`, leaveID); n != 1 {
		t.Error("leave not marked cancelled")
	}
	w.setAt(16, 21, 6)
	w.Sweep(t)
	w.expectAssigned(t, pr, "Ravi", false)
	w.expectPushes(t, "Priya", pushR4AfterAll, 1)
	w.expectPushes(t, "Suresh", pushR4Covering, 0)
	if n := len(w.rideOffers(t, pr)); n != 1 {
		t.Errorf("%d offers after cancel, want 1", n)
	}
}

// R4-I9: as I1, then cancel -> Priya's ride stays with Suresh; Ankit's (still
// needs_driver) returns to Ravi.
func TestR4_I9_CancelLeaveAfterCover(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Suresh"))
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	leaveID, _ := w.leaveAddOK(t, "Ravi", wed18, wed18)
	w.markInterested(t, "Suresh", w.expectOneRideOffer(t, pr).ID)
	w.closeRide(t)
	w.expectAssigned(t, pr, "Suresh", true)
	oa := w.latestRideOffer(t, ak) // round 2
	r := w.leaveCancel(t, "Ravi", leaveID)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	if got := idsUnder(m, "rides_covered"); !contains(got, pr) {
		t.Errorf("rides_covered %v, want Priya's ride", got)
	}
	if got := idsUnder(m, "rides_returned"); !contains(got, ak) || contains(got, pr) {
		t.Errorf("rides_returned %v, want only Ankit's ride", got)
	}
	w.expectAssigned(t, pr, "Suresh", true)
	w.expectAssigned(t, ak, "Ravi", false)
	if got := w.offer(t, oa.ID); got.Status != "closed" || got.Outcome != "cancelled" {
		t.Errorf("Ankit's offer %+v, want closed / cancelled", got)
	}
}

// R4-I11: leave on a date beyond the horizon -> the ride is created
// needs_driver with an offer on the day it is generated.
func TestR4_I11_LeaveBeyondHorizon(t *testing.T) {
	w := startR4(t)
	const dec7 = "2026-12-07" // Mon, 21 days ahead (20 days ahead is Ravi's Sunday off)
	_, resp := w.leaveAddOK(t, "Ravi", dec7, dec7)
	if got := idsUnder(resp, "rides"); len(got) != 0 {
		t.Errorf("leave.add affected %v, want no rides (not generated yet)", got)
	}
	w.setAt(22, 2, 0)
	w.Sweep(t)
	if n := w.count(t, `SELECT count(*) FROM rides WHERE local_date = $1::date AND rider_id IN ($2, $3)`,
		dec7, w.uid("Priya"), w.uid("Ankit")); n != 0 {
		t.Fatalf("%d rides on 7 Dec already on 22 Nov", n)
	}
	w.expectAssigned(t, w.rideOn(t, "Priya", "2026-12-04"), "Ravi", false)
	w.setAt(23, 2, 0)
	w.Sweep(t)
	for _, rider := range []string{"Priya", "Ankit"} {
		id := w.rideOn(t, rider, dec7)
		w.expectNeedsDriver(t, id)
		o := w.expectOneRideOffer(t, id)
		if !o.OpenedAt.Equal(at(23, 2, 0)) {
			t.Errorf("%s's 7 Dec offer opened %s, want 23 Nov 02:00", rider, o.OpenedAt.In(ist))
		}
		if got := w.offerCol(t, o.ID, "reason"); got != "leave" {
			t.Errorf("offer reason %q, want leave", got)
		}
		if w.everRecipient(t, id, "Ravi") {
			t.Errorf("Ravi is a recipient of %s's 7 Dec offer", rider)
		}
	}
	w.expectAssigned(t, w.rideOn(t, "Priya", "2026-12-04"), "Ravi", false)
}

// R4-I12: two leaves covering the same day -> second 409 leave_overlaps.
func TestR4_I12_OverlappingLeave(t *testing.T) {
	w := startR4(t)
	w.leaveAddOK(t, "Ravi", wed18, "2026-11-20")
	expectErrorWithState(t, w.leaveAdd(t, "Ravi", "2026-11-20", "2026-11-22"), http.StatusConflict, "leave_overlaps")
	expectError(t, w.leaveAdd(t, "Ravi", "2026-11-17", wed18), http.StatusConflict, "leave_overlaps")
	if n := w.count(t, `SELECT count(*) FROM driver_leave WHERE driver_id = $1`, w.uid("Ravi")); n != 1 {
		t.Errorf("%d leave rows, want 1", n)
	}
	// The day after is free.
	w.leaveAddOK(t, "Ravi", "2026-11-21", "2026-11-21")
}

// R4-I13: Ravi slot.release for Priya's WED -> slot driver null; future
// Wednesday rides needs_driver; one slot offer (15 min); Priya told; Mon/Fri
// untouched.
func TestR4_I13_StopAWeekday(t *testing.T) {
	w := startR4(t)
	wed := w.seriesSlotID(t, w.seriesID, 3)

	pv := w.post(t, "Ravi", pathD4SlotReleasePreview(wed), nil)
	expectStatus(t, pv, http.StatusOK)
	wedRides := w.ridesOfSlot(t, wed, wed18)
	if len(wedRides) != 2 {
		t.Fatalf("Priya has %d Wednesday rides from 18 Nov, want 2", len(wedRides))
	}
	for _, r := range wedRides {
		if !containsString(pv.Body, r.str("id")) {
			t.Errorf("release preview lacks ride %s (%s): %s", r.str("id"), r.str("local_date"), pv.Body)
		}
	}
	if w.slotDriver(t, wed) != w.uid("Ravi") {
		t.Fatal("preview changed the slot")
	}

	r := w.post(t, "Ravi", pathD4SlotRelease(wed), nil)
	expectStatus(t, r, http.StatusOK)
	if d := w.slotDriver(t, wed); d != "" {
		t.Errorf("slot driver %s, want null", w.driverName(t, d))
	}
	for _, x := range w.ridesOfSlot(t, wed, wed18) {
		w.expectNeedsDriver(t, x.str("id"))
		w.expectNoOpenRideOffer(t, x.str("id"))
	}
	o := w.openSlotOffer(t, wed)
	if o.Round != 1 || o.ExpiresAt.Sub(o.OpenedAt) != 15*time.Minute {
		t.Errorf("slot offer %+v, want round 1, 15 minutes", o)
	}
	if got := w.offerCol(t, o.ID, "reason"); got != "slot_released" {
		t.Errorf("slot offer reason %q, want slot_released", got)
	}
	w.expectRecipients(t, o.ID, "Suresh", "Anil", "Meena")
	for _, wd := range []int{1, 5} {
		s := w.seriesSlotID(t, w.seriesID, wd)
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Errorf("weekday %d slot lost Ravi", wd)
		}
		for _, x := range w.ridesOfSlot(t, s, wed18) {
			w.expectAssigned(t, x.str("id"), "Ravi", false)
		}
	}
	w.expectAssigned(t, w.ankitWed(t), "Ravi", false)
	w.Sweep(t)
	w.expectSomePush(t, "Priya", "Wednesday")

	t.Run("regular days no longer list it", func(t *testing.T) {
		rd := w.as(t, "Ravi").Do(t, http.MethodGet, pathD4RegularDays, nil)
		expectStatus(t, rd, http.StatusOK)
		if containsString(rd.Body, wed) {
			t.Errorf("regular_days still lists the released slot: %s", rd.Body)
		}
		if !containsString(rd.Body, w.seriesSlotID(t, w.seriesID, 1)) {
			t.Errorf("regular_days lacks Priya's Monday: %s", rd.Body)
		}
	})
	t.Run("not your slot", func(t *testing.T) {
		expectError(t, w.post(t, "Ravi", pathD4SlotRelease(wed), nil), http.StatusConflict, "not_your_slot")
		mon := w.seriesSlotID(t, w.seriesID, 1)
		expectError(t, w.post(t, "Suresh", pathD4SlotRelease(mon), nil), http.StatusConflict, "not_your_slot")
		expectStatus(t, w.post(t, "Priya", pathD4SlotRelease(mon), nil), http.StatusForbidden)
	})
}

// R4-I14: as I13; Meena interested but has a ride on one Wednesday in the
// next 14 days that clashes -> Meena clashed; the next interested driver tried.
func TestR4_I14_SlotOfferOneClashingDateBlocks(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Meena", "Suresh"))
	wed := w.seriesSlotID(t, w.seriesID, 3)
	w.coverRide(t, "Meena", "2026-11-25", 8, 0, 9, 30)
	expectStatus(t, w.post(t, "Ravi", pathD4SlotRelease(wed), nil), http.StatusOK)
	o := w.openSlotOffer(t, wed)
	w.markInterested(t, "Meena", o.ID)
	w.markInterested(t, "Suresh", o.ID)
	w.Push.Reset()
	w.Advance(t, 15*time.Minute)
	w.Sweep(t)
	if got := w.result(t, o.ID, "Meena"); got != "clashed" {
		t.Errorf("Meena result %q, want clashed", got)
	}
	if got := w.result(t, o.ID, "Suresh"); got != "picked" {
		t.Errorf("Suresh result %q, want picked", got)
	}
	if d := w.slotDriver(t, wed); d != w.uid("Suresh") {
		t.Errorf("slot driver %s, want Suresh", w.driverName(t, d))
	}
	for _, x := range w.ridesOfSlot(t, wed, wed18) {
		w.expectAssigned(t, x.str("id"), "Suresh", false)
	}
	w.expectPushWith(t, "Priya", "Suresh", "Wednesday")
}

// R4-I15: Ravi changes day off SUN -> FRI -> Priya's FRI slot (and Ankit's)
// released with slot offers; day_off = FRI.
func TestR4_I15_ChangeDayOff(t *testing.T) {
	w := startR4(t)
	pFri, aFri := w.seriesSlotID(t, w.seriesID, 5), w.seriesSlotID(t, w.ankitSeries, 5)

	pv := w.post(t, "Ravi", pathD4DayOffPreview, map[string]any{"day_off": 5})
	expectStatus(t, pv, http.StatusOK)
	if !containsString(pv.Body, pFri) || !containsString(pv.Body, aFri) {
		t.Errorf("day-off preview lacks the Friday slots: %s", pv.Body)
	}
	if containsString(pv.Body, w.seriesSlotID(t, w.seriesID, 1)) {
		t.Errorf("day-off preview lists Monday: %s", pv.Body)
	}

	expectStatus(t, w.post(t, "Ravi", pathD4DayOffChange, map[string]any{"day_off": 5}), http.StatusOK)
	var dayOff int
	w.one(t, `SELECT day_off FROM drivers WHERE user_id = $1`, []any{w.uid("Ravi")}, &dayOff)
	if dayOff != 5 {
		t.Errorf("day_off %d, want 5", dayOff)
	}
	for _, s := range []string{pFri, aFri} {
		if d := w.slotDriver(t, s); d != "" {
			t.Errorf("Friday slot %s still has %s", s, w.driverName(t, d))
		}
		o := w.openSlotOffer(t, s)
		if got := w.offerCol(t, o.ID, "reason"); got != "day_off_change" {
			t.Errorf("slot offer reason %q, want day_off_change", got)
		}
		if _, in := w.recipients(t, o.ID)[w.uid("Ravi")]; in {
			t.Error("Ravi is a recipient of his released slot")
		}
		for _, x := range w.ridesOfSlot(t, s, "2026-11-17") {
			w.expectNeedsDriver(t, x.str("id"))
		}
	}
	for _, s := range []string{w.seriesSlotID(t, w.seriesID, 1), w.seriesSlotID(t, w.seriesID, 3),
		w.seriesSlotID(t, w.ankitSeries, 2), w.seriesSlotID(t, w.ankitSeries, 4)} {
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Errorf("slot %s lost Ravi", s)
		}
	}
	w.Sweep(t)
	w.expectSomePush(t, "Priya", "Friday")
	w.expectSomePush(t, "Ankit", "Friday")
}

// R4-I16: Suresh interested; his subscription lapses; close -> Suresh
// ineligible; next driver tried.
func TestR4_I16_PickRechecksEligibility(t *testing.T) {
	w := startR4(t, testkit.WithShuffle("Suresh", "Meena"))
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o.ID)
	w.markInterested(t, "Meena", o.ID)
	w.exec(t, `UPDATE drivers SET subscription_until = '2026-11-15' WHERE user_id = $1`, w.uid("Suresh"))
	w.closeRide(t)
	if got := w.result(t, o.ID, "Suresh"); got != "ineligible" {
		t.Errorf("Suresh result %q, want ineligible", got)
	}
	w.expectAssigned(t, pr, "Meena", true)
	w.expectPushes(t, "Suresh", pushR4Covering, 0)
}

// R4-I17: no other auto drivers; Ravi takes leave -> ride failed at once; no
// rounds; Priya told.
func TestR4_I17_NobodyEligible(t *testing.T) {
	w := startR4(t)
	pr, ak := w.priyaWed(t), w.ankitWed(t)
	w.lapse(t, "Suresh", "Anil", "Meena")
	_, resp := w.leaveAddOK(t, "Ravi", wed18, wed18)
	for _, id := range []string{pr, ak} {
		r := w.expectRideStatus(t, id, "failed")
		if got := r.str("fail_reason"); got != "no_driver" {
			t.Errorf("fail_reason %q, want no_driver", got)
		}
		if n := len(w.rideOffers(t, id)); n != 0 {
			t.Errorf("ride %s has %d offers, want none (no rounds)", id, n)
		}
	}
	_ = resp
	if c := w.leaveRide(t, "Ravi", pr); strOf(c, "cover_status") != "no_cover" {
		t.Errorf("leave.list cover_status %v, want no_cover", c["cover_status"])
	}
	w.Sweep(t)
	w.expectPushes(t, "Priya", pushR4CouldntFind, 1)
}

// R4-I18: an offer marked closing 6 minutes ago with no pick; RunOnce -> the
// pick runs once; one driver assigned.
func TestR4_I18_CrashedSweeper(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	w.markInterested(t, "Suresh", o.ID)
	w.exec(t, `UPDATE offers SET status = 'closing', closing_at = $2 WHERE id = $1`, o.ID, at(16, 21, 5))
	w.setAt(16, 21, 11)
	w.Push.Reset()
	w.Sweep(t)
	w.expectAssigned(t, pr, "Suresh", true)
	if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "assigned" {
		t.Errorf("offer %+v, want closed / assigned", got)
	}
	w.Sweep(t)
	w.expectPushes(t, "Suresh", pushR4Covering, 1)
	if n := w.count(t, `SELECT count(*) FROM offer_recipients WHERE offer_id = $1 AND result = 'picked'`, o.ID); n != 1 {
		t.Errorf("%d picked recipients, want 1", n)
	}
}

// R4-I19: a bike driver calls offer.mark_interested on the auto offer -> 403
// not_a_recipient.
func TestR4_I19_NotARecipient(t *testing.T) {
	w := startR4(t)
	pr := w.priyaWed(t)
	w.leaveAddOK(t, "Ravi", wed18, wed18)
	o := w.expectOneRideOffer(t, pr)
	bike, _ := w.bikeDriver(t)
	expectError(t, w.as(t, bike).Do(t, http.MethodPost, pathMarkInterested(o.ID), nil), http.StatusForbidden, "not_a_recipient")
	// The driver who gave it up isn't a recipient either.
	expectError(t, w.as(t, "Ravi").Do(t, http.MethodPost, pathMarkInterested(o.ID), nil), http.StatusForbidden, "not_a_recipient")
	if w.everRecipient(t, pr, bike) {
		t.Error("the bike driver became a recipient")
	}
}
