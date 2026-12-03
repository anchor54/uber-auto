package integration

// R3 "Skip, Change and Pause": one test per scenario of the spec's
// Integration tests table (R3-I1 .. R3-I21; I20 is in r3_concurrency_test.go).
// Contract and helpers: r3_helpers_test.go.
//
// Seed (WithSeed("r3")): Priya's S-17 (auto, Mon/Wed/Fri 08:30 outbound,
// 18:30 return, 51 min) with Ravi on all six slots; Ravi drives Ankit 09:50
// every weekday from Whitefield; Suresh, Anil, Meena live auto drivers. Clock
// Mon 16 Nov 10:00 IST, rides generated to 30 Nov.
//
// SPEC-AMBIGUITY: the spec says Ankit's 09:50 pickup is "14 min from Priya's
// drop-off", but with 14 minutes the R3-I4 change to 08:45 would not fit
// (09:36 drop-off + 14 + 10 = 10:00 > 09:50). The seed (and PROGRESS.md's
// ruling) puts Ankit's pickup at the same Whitefield point as Priya's
// drop-off, so travel between them is 0 min: 08:30 and 08:45 fit, 09:30 does
// not (10:21 + 10 > 09:50). The tests follow the seed and the I4 expectation.

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

// R3-I1: Skip Wed 18 Nov 08:30 -> ride skipped, rider_changed, skip_reason =
// rider; Ravi's push; the 18:30 return untouched.
func TestR3_I1_SkipOneRide(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	ret := w.rideID(t, "2026-11-18", "return")
	before := w.eventsFor(t, id)

	r := w.skip(t, "Priya", id)
	expectStatus(t, r, http.StatusOK)
	if o := findObj(anyJSON(t, r), id); o == nil || strOf(o, "status") != "skipped" {
		t.Errorf("skip response does not show the ride skipped: %s", r.Body)
	}
	w.Sweep(t)

	got := w.expectRideStatus(t, id, "skipped")
	expectRiderChanged(t, got, true)
	expectSkipReason(t, got, "rider")
	w.expectRideTime(t, got, "pickup_at", r3Local("2026-11-18", 8, 30))
	if n := w.eventsFor(t, id) - before; n < 1 {
		t.Error("no events row for the skip")
	}

	w.expectPushes(t, "Ravi", pushR3Skipped, 1)
	w.expectPushWith(t, "Ravi", "Priya skipped Wed 18 Nov", "08:30")
	if n := len(w.Push.To("Ravi")); n != 1 {
		t.Errorf("Ravi got %d pushes, want exactly one: %q", n, w.pushTextsTo("Ravi"))
	}

	t.Run("return untouched", func(t *testing.T) {
		x := w.expectRide(t, ret, "assigned", "Ravi", r3Local("2026-11-18", 18, 30))
		expectRiderChanged(t, x, false)
		expectSkipReason(t, x, "")
	})
	t.Run("other dates untouched", func(t *testing.T) {
		w.expectRide(t, w.rideID(t, "2026-11-20", "outbound"), "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-11-25", "outbound"), "assigned", "Ravi", r3Local("2026-11-25", 8, 30))
	})
	t.Run("no offer for a skipped ride", func(t *testing.T) {
		if n := len(w.rideOffers(t, id)); n != 0 {
			t.Errorf("%d offers for a skipped ride", n)
		}
	})
}

// R3-I2: Clock Wed 07:31; skip the 08:30 -> 409 too_close_to_pickup; ride
// unchanged. Boundary: at exactly 07:30:00 (60 min) refused; 07:29:59 allowed.
func TestR3_I2_SkipCutoff(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	pickup := r3Local("2026-11-18", 8, 30)

	refused := func(t *testing.T, now time.Time) {
		t.Helper()
		w.Clock.Set(now)
		r := w.skip(t, "Priya", id)
		expectErrorWithState(t, r, http.StatusConflict, "too_close_to_pickup")
		if !strings.Contains(string(r.Body), id) {
			t.Errorf("too_close_to_pickup does not list the ride %s: %s", id, r.Body)
		}
		x := w.expectRide(t, id, "assigned", "Ravi", pickup)
		expectRiderChanged(t, x, false)
		expectSkipReason(t, x, "")
	}
	t.Run("07:31 refused", func(t *testing.T) { refused(t, r3Local("2026-11-18", 7, 31)) })
	t.Run("exactly 60 minutes refused", func(t *testing.T) { refused(t, pickup.Add(-time.Hour)) })

	w.Sweep(t)
	w.expectNoPushes(t, "Ravi")

	t.Run("07:29:59 allowed", func(t *testing.T) {
		w.Clock.Set(pickup.Add(-time.Hour - time.Second))
		expectStatus(t, w.skip(t, "Priya", id), http.StatusOK)
		w.expectRideStatus(t, id, "skipped")
	})
}

// R3-I3: Clock Wed 06:50; change 08:30 -> 07:45 -> 409 too_close_to_pickup
// (cutoff is 1 hour before the earlier time, 06:45). Boundary at 06:45:00
// refused, 06:44:59 allowed.
func TestR3_I3_CutoffUsesEarlierTime(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	old := r3Local("2026-11-18", 8, 30)

	w.setLocal(t, "2026-11-18", 6, 50)
	expectErrorWithState(t, w.changePreview(t, "Priya", id, "07:45"), http.StatusConflict, "too_close_to_pickup")
	expectErrorWithState(t, w.change(t, "Priya", id, "07:45", true), http.StatusConflict, "too_close_to_pickup")
	x := w.expectRide(t, id, "assigned", "Ravi", old)
	expectRiderChanged(t, x, false)

	t.Run("exactly 60 minutes before the new time refused", func(t *testing.T) {
		w.setLocal(t, "2026-11-18", 6, 45)
		expectErrorWithState(t, w.change(t, "Priya", id, "07:45", true), http.StatusConflict, "too_close_to_pickup")
		w.expectRide(t, id, "assigned", "Ravi", old)
	})
	t.Run("06:44:59 allowed", func(t *testing.T) {
		w.Clock.Set(r3Local("2026-11-18", 6, 45).Add(-time.Second))
		expectStatus(t, w.change(t, "Priya", id, "07:45", false), http.StatusOK)
		x := w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 7, 45))
		expectRiderChanged(t, x, true)
	})
	t.Run("a later new time uses the old pickup's cutoff", func(t *testing.T) {
		// Fri 20 Nov 08:30 -> 08:45 at 07:31: the earlier time is 08:30, so refused.
		fri := w.rideID(t, "2026-11-20", "outbound")
		w.setLocal(t, "2026-11-20", 7, 31)
		expectErrorWithState(t, w.change(t, "Priya", fri, "08:45", true), http.StatusConflict, "too_close_to_pickup")
		w.expectRide(t, fri, "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
	})
}

// R3-I4: Change Wed 18 Nov to 08:45 -> preview fits; ride pickup_at 03:15 UTC,
// busy_until moved, still Ravi; Ravi's push.
func TestR3_I4_OneDateChangeFits(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	want := time.Date(2026, 11, 18, 3, 15, 0, 0, time.UTC)

	p := w.changePreview(t, "Priya", id, "08:45")
	expectStatus(t, p, http.StatusOK)
	if !fitsOf(t, p) {
		t.Errorf("preview 08:45 fits = false, want true: %s", p.Body)
	}
	if got := timeOf(t, p, "pickup_at"); !got.Equal(want) {
		t.Errorf("preview pickup_at %s, want %s", got.UTC(), want)
	}
	// The preview changes nothing.
	w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))

	before := w.eventsFor(t, id)
	expectStatus(t, w.change(t, "Priya", id, "08:45", false), http.StatusOK)
	w.Sweep(t)

	x := w.expectRide(t, id, "assigned", "Ravi", want)
	w.expectRideTime(t, x, "drop_at", want.Add(51*time.Minute))
	expectRiderChanged(t, x, true)
	if n := len(w.rideOffers(t, id)); n != 0 {
		t.Errorf("%d offers for a change that fits", n)
	}
	if n := w.eventsFor(t, id) - before; n < 1 {
		t.Error("no events row for the change")
	}
	w.expectPushWith(t, "Ravi", "Priya moved Wed 18 Nov to 08:45")
	w.expectPushes(t, "Ravi", pushR3Moved, 1)
	if n := len(w.Push.To("Ravi")); n != 1 {
		t.Errorf("Ravi got %d pushes, want one: %q", n, w.pushTextsTo("Ravi"))
	}
	// The slot and the next Wednesday are untouched.
	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" || s.DriverID != w.uid("Ravi") {
		t.Errorf("WED slot %+v, want 08:30 with Ravi", s)
	}
	w.expectRide(t, w.rideID(t, "2026-11-25", "outbound"), "assigned", "Ravi", r3Local("2026-11-25", 8, 30))
}

// R3-I5: Preview Wed 18 Nov 09:30 -> fits = false; change without confirm ->
// 409 needs_confirmation; with confirm -> ride 09:30, needs_driver, no
// driver, one-ride offer to Suresh, Anil, Meena (not Ravi); Friday still
// Ravi; both pushes.
func TestR3_I5_OneDateChangeDoesNotFit(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")
	newPickup := r3Local("2026-11-18", 9, 30)

	p := w.changePreview(t, "Priya", id, "09:30")
	expectStatus(t, p, http.StatusOK)
	if fitsOf(t, p) {
		t.Errorf("preview 09:30 fits = true, want false: %s", p.Body)
	}
	if v, _ := findKey(anyJSON(t, p), "reason"); v == nil || v == "" {
		t.Errorf("preview that doesn't fit has no reason: %s", p.Body)
	}
	if got := timeOf(t, p, "pickup_at"); !got.Equal(newPickup) {
		t.Errorf("preview pickup_at %s, want %s", got.In(ist), newPickup)
	}

	t.Run("without confirm", func(t *testing.T) {
		expectError(t, w.change(t, "Priya", id, "09:30", false), http.StatusConflict, "needs_confirmation")
		x := w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
		expectRiderChanged(t, x, false)
		if n := len(w.rideOffers(t, id)); n != 0 {
			t.Errorf("%d offers after an unconfirmed change", n)
		}
	})

	w.Push.Reset()
	expectStatus(t, w.change(t, "Priya", id, "09:30", true), http.StatusOK)
	w.Sweep(t)

	x := w.expectRide(t, id, "needs_driver", "", newPickup)
	expectRiderChanged(t, x, true)
	off := w.expectOneRideOffer(t, id)
	if !off.ExpiresAt.Equal(r3Local("2026-11-16", 10, 5)) {
		t.Errorf("offer expires %s, want 10:05", off.ExpiresAt.In(ist))
	}
	w.expectRecipients(t, off.ID, "Suresh", "Anil", "Meena")
	for _, d := range []string{"Suresh", "Anil", "Meena"} {
		if len(w.Push.To(d)) == 0 {
			t.Errorf("%s got no offer push", d)
		}
	}

	t.Run("pushes", func(t *testing.T) {
		w.expectPushes(t, "Ravi", pushR3DoesntFit, 1)
		w.expectSomePush(t, "Ravi", "09:30")
		w.expectSomePush(t, "Priya", pushR3Finding)
		w.expectPushWith(t, "Priya", pushR3Finding, "18 Nov", "09:30")
	})
	t.Run("the next occurrence stays with Ravi", func(t *testing.T) {
		w.expectRide(t, w.rideID(t, "2026-11-20", "outbound"), "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-11-25", "outbound"), "assigned", "Ravi", r3Local("2026-11-25", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-11-18", "return"), "assigned", "Ravi", r3Local("2026-11-18", 18, 30))
		if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" || s.DriverID != w.uid("Ravi") {
			t.Errorf("WED slot %+v, want 08:30 with Ravi", s)
		}
		if n := len(w.slotOffers(t, w.slotID(t, 3, "outbound"))); n != 0 {
			t.Errorf("%d slot offers for a one-date change", n)
		}
	})
}

// R3-I6: Every Wednesday -> 08:15 (fits) -> slot 08:15; every future
// Wednesday ride moved except any rider_changed one; Ravi still on the slot.
func TestR3_I6_WeekdayChangeFits(t *testing.T) {
	w := startR3(t)
	slotID := w.slotID(t, 3, "outbound")

	p := w.slotsPreview(t, "Priya", []int{3}, "outbound", "08:15")
	expectStatus(t, p, http.StatusOK)
	res := weekdayResults(t, p)[3]
	if res == nil {
		t.Fatalf("preview has no result for Wednesday: %s", p.Body)
	}
	if fits, _ := res["fits"].(bool); !fits {
		t.Errorf("Wednesday 08:15 fits = %v, want true: %v", res["fits"], res)
	}
	if got := strOf(res, "first_date"); got != "2026-11-18" {
		t.Errorf("first_date %q, want 2026-11-18", got)
	}
	if got := strOf(res, "local_pickup_time"); !strings.HasPrefix(got, "08:15") {
		t.Errorf("preview local_pickup_time %q, want 08:15", got)
	}
	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" {
		t.Errorf("preview changed the slot to %s", s.PickupTime)
	}

	r := w.slotsChange(t, "Priya", []int{3}, "outbound", "08:15", false)
	expectStatus(t, r, http.StatusOK)
	w.Sweep(t)

	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:15" || s.DriverID != w.uid("Ravi") {
		t.Errorf("WED outbound slot %+v, want 08:15 with Ravi", s)
	}
	for _, d := range []string{"2026-11-18", "2026-11-25"} {
		x := w.expectRide(t, w.rideID(t, d, "outbound"), "assigned", "Ravi", r3Local(d, 8, 15))
		expectRiderChanged(t, x, false)
	}
	if n := len(w.slotOffers(t, slotID)); n != 0 {
		t.Errorf("%d slot offers for a change that fits", n)
	}
	if n := w.eventsMentioning(t, slotID, "08:15") + w.eventsMentioning(t, w.seriesID, "08:15"); n < 1 {
		t.Error("no events row with the slot's new time")
	}

	t.Run("other slots untouched", func(t *testing.T) {
		if s := w.slot(t, 3, "return"); s.PickupTime != "18:30" || s.DriverID != w.uid("Ravi") {
			t.Errorf("WED return slot %+v, want 18:30 with Ravi", s)
		}
		w.expectRide(t, w.rideID(t, "2026-11-18", "return"), "assigned", "Ravi", r3Local("2026-11-18", 18, 30))
		for _, d := range []string{"2026-11-20", "2026-11-23"} {
			w.expectRide(t, w.rideID(t, d, "outbound"), "assigned", "Ravi", r3Local(d, 8, 30))
		}
	})
	t.Run("Ravi's push", func(t *testing.T) {
		w.expectPushWith(t, "Ravi", "Priya now goes at 08:15 every Wednesday")
		w.expectPushes(t, "Ravi", pushR3NowGoes, 1)
	})
	t.Run("later generation uses the new time", func(t *testing.T) {
		w.setLocal(t, "2026-11-19", 2, 0) // horizon reaches Wed 2 Dec
		w.Sweep(t)
		w.expectRide(t, w.rideID(t, "2026-12-02", "outbound"), "assigned", "Ravi", r3Local("2026-12-02", 8, 15))
	})
}

// R3-I7: Change Wed 25 Nov to 08:45 by itself, then every Wednesday -> 08:15
// -> 25 Nov stays 08:45; others 08:15.
func TestR3_I7_WeekdayChangeKeepsHandChangedDates(t *testing.T) {
	w := startR3(t)
	d25 := w.rideID(t, "2026-11-25", "outbound")
	expectStatus(t, w.change(t, "Priya", d25, "08:45", false), http.StatusOK)

	expectStatus(t, w.slotsChange(t, "Priya", []int{3}, "outbound", "08:15", false), http.StatusOK)

	x := w.expectRide(t, d25, "assigned", "Ravi", r3Local("2026-11-25", 8, 45))
	expectRiderChanged(t, x, true)
	w.expectRide(t, w.rideID(t, "2026-11-18", "outbound"), "assigned", "Ravi", r3Local("2026-11-18", 8, 15))
	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:15" {
		t.Errorf("WED slot %s, want 08:15", s.PickupTime)
	}
	// Generation later leaves the hand-changed row alone.
	w.setLocal(t, "2026-11-19", 2, 0)
	w.Sweep(t)
	w.expectRide(t, d25, "assigned", "Ravi", r3Local("2026-11-25", 8, 45))
	w.expectRide(t, w.rideID(t, "2026-12-02", "outbound"), "assigned", "Ravi", r3Local("2026-12-02", 8, 15))
}

// wedTo0930 runs R3-I8's confirmed change and returns the WED outbound slot.
func (w *r3world) wedTo0930(t *testing.T) string {
	t.Helper()
	expectStatus(t, w.slotsChange(t, "Priya", []int{3}, "outbound", "09:30", true), http.StatusOK)
	w.Sweep(t)
	return w.slotID(t, 3, "outbound")
}

// R3-I8: Every Wednesday -> 09:30, confirmed -> WED outbound slot driver_id
// null; every future Wednesday outbound ride needs_driver; one slot offer
// (15 min); Mon/Fri and the Wednesday return still Ravi.
func TestR3_I8_WeekdayChangeDoesNotFit(t *testing.T) {
	w := startR3(t)
	slotID := w.slotID(t, 3, "outbound")

	p := w.slotsPreview(t, "Priya", []int{3}, "outbound", "09:30")
	expectStatus(t, p, http.StatusOK)
	res := weekdayResults(t, p)[3]
	if res == nil {
		t.Fatalf("preview has no result for Wednesday: %s", p.Body)
	}
	if fits, ok := res["fits"].(bool); !ok || fits {
		t.Errorf("Wednesday 09:30 fits = %v, want false", res["fits"])
	}
	if strOf(res, "reason") == "" {
		t.Errorf("no reason for a weekday that doesn't fit: %v", res)
	}
	if got := strOf(res, "first_date"); got != "2026-11-18" {
		t.Errorf("first_date %q, want 2026-11-18", got)
	}

	t.Run("without confirm", func(t *testing.T) {
		expectError(t, w.slotsChange(t, "Priya", []int{3}, "outbound", "09:30", false), http.StatusConflict, "needs_confirmation")
		if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" || s.DriverID != w.uid("Ravi") {
			t.Errorf("WED slot %+v after an unconfirmed change, want 08:30 with Ravi", s)
		}
		if n := len(w.slotOffers(t, slotID)); n != 0 {
			t.Errorf("%d slot offers after an unconfirmed change", n)
		}
	})

	w.Push.Reset()
	w.wedTo0930(t)

	if s := w.slot(t, 3, "outbound"); s.PickupTime != "09:30" || s.DriverID != "" {
		t.Errorf("WED outbound slot %+v, want 09:30 with no driver", s)
	}
	for _, d := range []string{"2026-11-18", "2026-11-25"} {
		id := w.rideID(t, d, "outbound")
		x := w.expectRide(t, id, "needs_driver", "", r3Local(d, 9, 30))
		expectRiderChanged(t, x, false)
		// No one-ride offer while the slot offer runs.
		w.expectNoOpenRideOffer(t, id)
	}
	offs := w.slotOffers(t, slotID)
	if len(offs) != 1 {
		t.Fatalf("%d slot offers, want 1: %+v", len(offs), offs)
	}
	if o := offs[0]; o.Status != "open" || o.Round != 1 || !o.OpenedAt.Equal(r3Local("2026-11-16", 10, 0)) ||
		!o.ExpiresAt.Equal(r3Local("2026-11-16", 10, 15)) {
		t.Errorf("slot offer %+v, want open, round 1, 10:00 to 10:15", o)
	}
	// SPEC-AMBIGUITY: whether the old driver is a recipient of the slot
	// offer is not said ("the old driver can say they're interested like
	// anyone else" only for a later change back); only the others are checked.
	rec := w.recipients(t, offs[0].ID)
	for _, d := range []string{"Suresh", "Anil", "Meena"} {
		if _, ok := rec[w.uid(d)]; !ok {
			t.Errorf("%s is not a recipient of the slot offer", d)
		}
	}
	if n := w.eventsMentioning(t, slotID, "09:30") + w.eventsMentioning(t, w.seriesID, "09:30"); n < 1 {
		t.Error("no events row with the slot's new time")
	}

	t.Run("everything else stays with Ravi", func(t *testing.T) {
		for _, s := range w.slots(t, w.seriesID) {
			if s.Weekday == 3 && s.Direction == "outbound" {
				continue
			}
			if s.DriverID != w.uid("Ravi") {
				t.Errorf("slot %+v lost Ravi", s)
			}
		}
		w.expectRide(t, w.rideID(t, "2026-11-18", "return"), "assigned", "Ravi", r3Local("2026-11-18", 18, 30))
		w.expectRide(t, w.rideID(t, "2026-11-20", "outbound"), "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-11-23", "outbound"), "assigned", "Ravi", r3Local("2026-11-23", 8, 30))
	})
	t.Run("pushes", func(t *testing.T) {
		w.expectSomePush(t, "Ravi", pushR3DoesntFit)
		w.expectSomePush(t, "Priya", pushR3Finding)
	})
}

// R3-I9: Continue I8: Suresh interested; clock +15 min; RunOnce -> slot and
// all its future rides -> Suresh; Priya and Suresh told; Ravi gets nothing
// more.
func TestR3_I9_SlotOfferFindsDriver(t *testing.T) {
	w := startR3(t)
	slotID := w.wedTo0930(t)
	off := w.slotOffers(t, slotID)
	if len(off) != 1 {
		t.Fatalf("%d slot offers, want 1", len(off))
	}
	w.Push.Reset()

	w.markInterested(t, "Suresh", off[0].ID)
	w.Advance(t, 15*time.Minute)
	w.Sweep(t)

	if s := w.slot(t, 3, "outbound"); s.DriverID != w.uid("Suresh") || s.PickupTime != "09:30" {
		t.Errorf("WED outbound slot %+v, want 09:30 with Suresh", s)
	}
	for _, d := range []string{"2026-11-18", "2026-11-25"} {
		id := w.rideID(t, d, "outbound")
		w.expectRide(t, id, "assigned", "Suresh", r3Local(d, 9, 30))
		w.expectNoOpenRideOffer(t, id)
	}
	if o := w.slotOffers(t, slotID)[0]; o.Status != "closed" || o.Outcome != "assigned" {
		t.Errorf("slot offer %+v, want closed / assigned", o)
	}
	if got := w.result(t, off[0].ID, "Suresh"); got != "picked" {
		t.Errorf("Suresh's result %q, want picked", got)
	}
	if len(w.Push.To("Suresh")) == 0 {
		t.Error("Suresh was not told")
	}
	w.expectSomePush(t, "Priya", "Suresh")
	w.expectNoPushes(t, "Ravi")

	t.Run("other slots still Ravi", func(t *testing.T) {
		if s := w.slot(t, 3, "return"); s.DriverID != w.uid("Ravi") {
			t.Errorf("WED return slot lost Ravi: %+v", s)
		}
		w.expectRide(t, w.rideID(t, "2026-11-20", "outbound"), "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
	})
	t.Run("generation gives new Wednesdays to Suresh", func(t *testing.T) {
		w.setLocal(t, "2026-11-19", 2, 0)
		w.Sweep(t)
		w.expectRide(t, w.rideID(t, "2026-12-02", "outbound"), "assigned", "Suresh", r3Local("2026-12-02", 9, 30))
	})
}

// R3-I10: Continue I8 with no interest; three rounds -> slot stays without
// driver; each ride needs_driver with its own one-ride offer; Priya's "No
// regular driver for Wednesdays yet" push.
func TestR3_I10_SlotOfferFindsNobody(t *testing.T) {
	w := startR3(t)
	slotID := w.wedTo0930(t)
	w.Push.Reset()

	for i := 0; i < 3; i++ {
		w.Advance(t, 15*time.Minute)
		w.Sweep(t)
	}

	if s := w.slot(t, 3, "outbound"); s.DriverID != "" || s.PickupTime != "09:30" {
		t.Errorf("WED outbound slot %+v, want 09:30 with no driver", s)
	}
	offs := w.slotOffers(t, slotID)
	if len(offs) != 3 {
		t.Fatalf("%d slot offer rounds, want 3: %+v", len(offs), offs)
	}
	for i, o := range offs {
		if o.Round != i+1 || o.Status != "closed" || o.ExpiresAt.Sub(o.OpenedAt) != 15*time.Minute {
			t.Errorf("slot offer %d: %+v, want round %d, closed, 15-minute window", i, o, i+1)
		}
	}
	if o := offs[2]; o.Outcome != "no_fit" {
		t.Errorf("last round outcome %q, want no_fit", o.Outcome)
	}
	for _, d := range []string{"2026-11-18", "2026-11-25"} {
		id := w.rideID(t, d, "outbound")
		w.expectRide(t, id, "needs_driver", "", r3Local(d, 9, 30))
		off := w.expectOneRideOffer(t, id)
		rec := w.recipients(t, off.ID)
		if _, ok := rec[w.uid("Suresh")]; !ok {
			t.Errorf("ride %s: Suresh is not offered the ride", d)
		}
	}
	w.expectPushes(t, "Priya", pushR3NoRegularWed, 1)
	if w.slot(t, 3, "return").DriverID != w.uid("Ravi") {
		t.Error("WED return slot lost Ravi")
	}
}

// R3-I11: Mon and Fri -> 09:30 in one call, confirmed -> both slots
// cleared, two slot offers; Ravi locked once; Wednesday untouched.
func TestR3_I11_SeveralWeekdaysAtOnce(t *testing.T) {
	w := startR3(t)

	p := w.slotsPreview(t, "Priya", []int{1, 5}, "outbound", "09:30")
	expectStatus(t, p, http.StatusOK)
	res := weekdayResults(t, p)
	for _, wd := range []int{1, 5} {
		if res[wd] == nil {
			t.Fatalf("preview has no result for weekday %d: %s", wd, p.Body)
		}
		if fits, _ := res[wd]["fits"].(bool); fits {
			t.Errorf("weekday %d 09:30 fits, want not", wd)
		}
	}
	if got := strOf(res[5], "first_date"); got != "2026-11-20" {
		t.Errorf("Friday first_date %q, want 2026-11-20", got)
	}
	if got := strOf(res[1], "first_date"); got != "2026-11-23" {
		t.Errorf("Monday first_date %q, want 2026-11-23", got)
	}

	r := w.slotsChange(t, "Priya", []int{1, 5}, "outbound", "09:30", true)
	expectStatus(t, r, http.StatusOK)
	if got := weekdayResults(t, r); got[1] == nil || got[5] == nil {
		t.Errorf("change response lacks Monday or Friday: %s", r.Body)
	}
	w.Sweep(t)

	// "Ravi locked once" is internal (lock order); the test checks the result
	// is consistent and that the call didn't deadlock or fail.
	for _, wd := range []int{1, 5} {
		s := w.slot(t, wd, "outbound")
		if s.DriverID != "" || s.PickupTime != "09:30" {
			t.Errorf("weekday %d outbound slot %+v, want 09:30 with no driver", wd, s)
		}
		offs := w.slotOffers(t, w.slotID(t, wd, "outbound"))
		if len(offs) != 1 || offs[0].Status != "open" || offs[0].Round != 1 {
			t.Errorf("weekday %d slot offers %+v, want one open round 1", wd, offs)
		}
	}
	for _, d := range []string{"2026-11-20", "2026-11-23", "2026-11-27", "2026-11-30"} {
		w.expectRide(t, w.rideID(t, d, "outbound"), "needs_driver", "", r3Local(d, 9, 30))
	}
	t.Run("Wednesday and returns untouched", func(t *testing.T) {
		if s := w.slot(t, 3, "outbound"); s.DriverID != w.uid("Ravi") || s.PickupTime != "08:30" {
			t.Errorf("WED slot %+v, want 08:30 with Ravi", s)
		}
		for _, wd := range []int{1, 3, 5} {
			if s := w.slot(t, wd, "return"); s.DriverID != w.uid("Ravi") {
				t.Errorf("return slot %d lost Ravi", wd)
			}
		}
		for _, d := range []string{"2026-11-18", "2026-11-25"} {
			w.expectRide(t, w.rideID(t, d, "outbound"), "assigned", "Ravi", r3Local(d, 8, 30))
		}
		w.expectRide(t, w.rideID(t, "2026-11-20", "return"), "assigned", "Ravi", r3Local("2026-11-20", 18, 30))
	})
	w.expectSomePush(t, "Ravi", pushR3DoesntFit)
}

// R3-I12: Skip Fri 20 Nov, then undo -> back to assigned with Ravi.
func TestR3_I12_UndoSkip(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-20", "outbound")
	w.skipOK(t, id)
	w.Sweep(t)
	w.Push.Reset()

	p := w.unskipPreview(t, "Priya", id)
	expectStatus(t, p, http.StatusOK)
	if !fitsOf(t, p) {
		t.Errorf("unskip preview fits = false, want true: %s", p.Body)
	}
	if v, _ := findKey(anyJSON(t, p), "driver"); v == nil || !strings.Contains(string(p.Body), "Ravi") {
		t.Errorf("unskip preview does not name Ravi: %s", p.Body)
	}

	r := w.unskip(t, "Priya", id, false)
	expectStatus(t, r, http.StatusOK)
	if st := strOf(rideObjOf(t, r), "status"); st != "assigned" {
		t.Errorf("unskip returned status %q, want assigned", st)
	}
	w.Sweep(t)
	x := w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
	expectSkipReason(t, x, "")
	if n := len(w.rideOffers(t, id)); n != 0 {
		t.Errorf("%d offers after an undo that fits", n)
	}
	w.expectPushWith(t, "Ravi", "Priya is riding again on Fri 20 Nov", "08:30")
	w.expectPushes(t, "Ravi", pushR3RidingAgain, 1)

	t.Run("undo again", func(t *testing.T) {
		expectError(t, w.unskip(t, "Priya", id, false), http.StatusConflict, "not_rider_skipped")
	})
}

// R3-I13: Skip Fri 20 Nov; insert a cover ride for Ravi Fri 08:20-09:10;
// undo without, then with confirm -> 409 needs_confirmation; then
// needs_driver and a one-ride offer.
func TestR3_I13_UndoSkipNoLongerFits(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-20", "outbound")
	w.skipOK(t, id)
	cover := w.coverRide(t, "Ravi", "2026-11-20", 8, 20, 9, 10)
	w.Sweep(t)
	w.Push.Reset()

	p := w.unskipPreview(t, "Priya", id)
	expectStatus(t, p, http.StatusOK)
	if fitsOf(t, p) {
		t.Errorf("unskip preview fits = true with Ravi's cover ride, want false: %s", p.Body)
	}

	expectError(t, w.unskip(t, "Priya", id, false), http.StatusConflict, "needs_confirmation")
	x := w.expectRideStatus(t, id, "skipped")
	expectSkipReason(t, x, "rider")

	expectStatus(t, w.unskip(t, "Priya", id, true), http.StatusOK)
	w.Sweep(t)
	w.expectRide(t, id, "needs_driver", "", r3Local("2026-11-20", 8, 30))
	off := w.expectOneRideOffer(t, id)
	w.expectRecipients(t, off.ID, "Suresh", "Anil", "Meena")
	w.expectRide(t, cover, "assigned", "Ravi", time.Time{})
	w.expectSomePush(t, "Priya", pushR3Finding)
	// The Friday slot keeps Ravi; the next Friday is his.
	if s := w.slot(t, 5, "outbound"); s.DriverID != w.uid("Ravi") {
		t.Errorf("FRI slot lost Ravi: %+v", s)
	}
	w.expectRide(t, w.rideID(t, "2026-11-27", "outbound"), "assigned", "Ravi", r3Local("2026-11-27", 8, 30))
}

// R3-I14: Pause from Mon 23 Nov, back on Mon 7 Dec -> every ride 23 Nov-6 Dec
// skipped, skip_reason = pause; rows created early beyond the 14-day
// horizon; Ravi keeps every slot; Ravi's push.
func TestR3_I14_Pause(t *testing.T) {
	w := startR3(t)
	before18 := w.rideID(t, "2026-11-20", "outbound")

	m := w.pauseOK(t, "2026-11-23", "2026-12-07")
	if n := countOf(t, m, "rides_skipped"); n != 12 {
		t.Errorf("rides_skipped %d, want 12 (6 days x 2 directions)", n)
	}
	w.Sweep(t)

	rides := w.priyaRidesBetween(t, "2026-11-23", "2026-12-07")
	if len(rides) != 12 {
		t.Errorf("%d rides 23 Nov-6 Dec, want 12 (rows for 2 and 4 Dec created early)", len(rides))
	}
	dates := map[string]int{}
	for _, r := range rides {
		dates[r.str("local_date")]++
		if r.str("status") != "skipped" {
			t.Errorf("%s ride %s, want skipped", r.str("local_date"), r.str("status"))
		}
		expectSkipReason(t, r, "pause")
		// A pause doesn't change rides' drivers.
		if d := r.str("driver_id"); d != "" && d != w.uid("Ravi") {
			t.Errorf("%s ride has driver %s, want Ravi (or none)", r.str("local_date"), w.driverName(t, d))
		}
	}
	for _, d := range []string{"2026-11-23", "2026-11-25", "2026-11-27", "2026-11-30", "2026-12-02", "2026-12-04"} {
		if dates[d] != 2 {
			t.Errorf("%s: %d rides, want 2", d, dates[d])
		}
	}
	t.Run("early rows have the slot times", func(t *testing.T) {
		for _, dir := range []string{"outbound", "return"} {
			id := w.rideID(t, "2026-12-04", dir)
			hh := 8
			if dir == "return" {
				hh = 18
			}
			w.expectRideTime(t, w.ride(t, id), "pickup_at", r3Local("2026-12-04", hh, 30))
		}
		if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date >= '2026-12-07'`, w.seriesID); n != 0 {
			t.Errorf("%d rides on or after back-on created early", n)
		}
	})
	t.Run("outside the range untouched", func(t *testing.T) {
		w.expectRide(t, before18, "assigned", "Ravi", r3Local("2026-11-20", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-11-20", "return"), "assigned", "Ravi", r3Local("2026-11-20", 18, 30))
		if n := w.count(t, `SELECT count(*) FROM rides WHERE rider_id = $1 AND status <> 'assigned'`, w.uid("Ankit")); n != 0 {
			t.Errorf("%d of Ankit's rides changed by Priya's pause", n)
		}
	})
	t.Run("Ravi keeps every slot", func(t *testing.T) {
		for _, s := range w.slots(t, w.seriesID) {
			if s.DriverID != w.uid("Ravi") {
				t.Errorf("slot %+v lost Ravi", s)
			}
		}
	})
	t.Run("pause row and status", func(t *testing.T) {
		ps := w.pauses(t)
		if len(ps) != 1 || ps[0].From != "2026-11-23" || ps[0].BackOn != "2026-12-07" || ps[0].Cancelled || ps[0].EndedEarly {
			t.Errorf("series_pauses %+v, want one 2026-11-23 .. 2026-12-07", ps)
		}
		if st := w.seriesStatus(t, w.seriesID); st != "active" {
			t.Errorf("series %s before the pause starts, want active", st)
		}
		if n := w.eventsMentioning(t, w.seriesID, "pause"); n < 1 {
			t.Error("no pause event for the series")
		}
	})
	t.Run("Ravi's push", func(t *testing.T) {
		w.expectPushes(t, "Ravi", pushR3Paused, 1)
		w.expectPushWith(t, "Ravi", pushR3Paused, "23 Nov")
	})
}

// R3-I15: Clock Mon 23 Nov 00:01, RunOnce; clock Mon 7 Dec 00:01, RunOnce
// (twice) -> series paused, then active; no change on the repeat.
func TestR3_I15_PauseStatusBySweeper(t *testing.T) {
	w := startR3(t)
	w.pauseOK(t, "2026-11-23", "2026-12-07")

	w.setLocal(t, "2026-11-22", 23, 59)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "active" {
		t.Errorf("series %s the night before, want active", st)
	}

	w.setLocal(t, "2026-11-23", 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "paused" {
		t.Fatalf("series %s at 23 Nov 00:01, want paused", st)
	}
	v := w.series(t, w.seriesID).Version
	w.Sweep(t)
	if st, v2 := w.seriesStatus(t, w.seriesID), w.series(t, w.seriesID).Version; st != "paused" || v2 != v {
		t.Errorf("repeat changed the series: %s v%d (was v%d)", st, v2, v)
	}

	t.Run("generation continues while paused", func(t *testing.T) {
		// At 23 Nov the horizon reaches 7 Dec (back on): booked with Ravi.
		w.expectRide(t, w.rideID(t, "2026-12-07", "outbound"), "assigned", "Ravi", r3Local("2026-12-07", 8, 30))
	})

	w.setLocal(t, "2026-12-07", 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "active" {
		t.Fatalf("series %s at 7 Dec 00:01, want active", st)
	}
	v = w.series(t, w.seriesID).Version
	ev := w.eventsFor(t, w.seriesID)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "active" {
		t.Errorf("series %s after the repeat, want active", st)
	}
	if v2 := w.series(t, w.seriesID).Version; v2 != v {
		t.Errorf("repeat bumped the series version %d -> %d", v, v2)
	}
	if n := w.eventsFor(t, w.seriesID); n != ev {
		t.Errorf("repeat wrote %d series events", n-ev)
	}
	t.Run("rides after back on are generated booked", func(t *testing.T) {
		w.expectRide(t, w.rideID(t, "2026-12-09", "outbound"), "assigned", "Ravi", r3Local("2026-12-09", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-12-21", "return"), "assigned", "Ravi", r3Local("2026-12-21", 18, 30))
	})
}

// R3-I16: Pause far ahead; move the clock so generation reaches it -> new rows
// created skipped with skip_reason = pause; existing rows untouched.
func TestR3_I16_GenerationInsideAPause(t *testing.T) {
	t.Run("rows created early by the pause are left alone", func(t *testing.T) {
		w := startR3(t)
		w.pauseOK(t, "2026-12-14", "2026-12-21")
		type snap struct{ status, updated, pickup string }
		before := map[string]snap{}
		for _, r := range w.priyaRidesBetween(t, "2026-12-14", "2026-12-21") {
			before[r.str("id")] = snap{r.str("status"), r.str("updated_at"), r.str("pickup_at")}
			expectSkipReason(t, r, "pause")
		}
		if len(before) != 6 {
			t.Fatalf("%d rows created early for 14-18 Dec, want 6", len(before))
		}

		w.setLocal(t, "2026-12-07", 2, 0) // horizon reaches 21 Dec
		w.Sweep(t)

		after := w.priyaRidesBetween(t, "2026-12-14", "2026-12-21")
		if len(after) != 6 {
			t.Errorf("%d rows for 14-18 Dec after generation, want the same 6", len(after))
		}
		for _, r := range after {
			b, ok := before[r.str("id")]
			if !ok {
				t.Errorf("new row %s on %s; generation must leave existing rows", r.str("id"), r.str("local_date"))
				continue
			}
			if (snap{r.str("status"), r.str("updated_at"), r.str("pickup_at")}) != b {
				t.Errorf("row %s changed by generation: %v", r.str("id"), r)
			}
		}
		w.expectRide(t, w.rideID(t, "2026-12-11", "outbound"), "assigned", "Ravi", r3Local("2026-12-11", 8, 30))
		w.expectRide(t, w.rideID(t, "2026-12-21", "outbound"), "assigned", "Ravi", r3Local("2026-12-21", 8, 30))
	})

	t.Run("generation creates pause dates skipped", func(t *testing.T) {
		w := startR3(t)
		// SPEC-AMBIGUITY: the pause API creates every row of the range early,
		// so the generation path is exercised with a series_pauses row written
		// directly (spec Table changes columns).
		w.exec(t, `INSERT INTO series_pauses (series_id, from_date, back_on, created_at)
			VALUES ($1, '2026-12-14', '2026-12-21', now())`, w.seriesID)
		w.setLocal(t, "2026-12-07", 2, 0)
		w.Sweep(t)
		got := w.priyaRidesBetween(t, "2026-12-14", "2026-12-21")
		if len(got) != 6 {
			t.Fatalf("%d rows for 14-18 Dec, want 6", len(got))
		}
		for _, r := range got {
			if r.str("status") != "skipped" {
				t.Errorf("%s generated %s inside a pause, want skipped", r.str("local_date"), r.str("status"))
			}
			expectSkipReason(t, r, "pause")
		}
		w.expectRide(t, w.rideID(t, "2026-12-11", "return"), "assigned", "Ravi", r3Local("2026-12-11", 18, 30))
		w.expectRide(t, w.rideID(t, "2026-12-21", "outbound"), "assigned", "Ravi", r3Local("2026-12-21", 8, 30))
	})
}

// duringPause pauses 23 Nov - back on 7 Dec and moves into the pause (Tue 24
// Nov 10:00, after the midnight sweep).
func (w *r3world) duringPause(t *testing.T) {
	t.Helper()
	w.pauseOK(t, "2026-11-23", "2026-12-07")
	w.setLocal(t, "2026-11-24", 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "paused" {
		t.Errorf("series %s on 24 Nov, want paused", st)
	}
	w.setLocal(t, "2026-11-24", 10, 0)
	w.Push.Reset()
}

// R3-I17: During the pause, end with back-on Mon 30 Nov -> rides from 30 Nov
// back to assigned with Ravi; earlier dates stay skipped.
func TestR3_I17_EndPauseEarly(t *testing.T) {
	w := startR3(t)
	w.duringPause(t)

	r := w.endPause(t, "Priya", "2026-11-30")
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	if n := countOf(t, m, "rides_restored"); n != 6 {
		t.Errorf("rides_restored %d, want 6 (30 Nov, 2 Dec, 4 Dec x 2)", n)
	}
	if n := countOf(t, m, "rides_offered"); n != 0 {
		t.Errorf("rides_offered %d, want 0", n)
	}
	w.Sweep(t)

	for _, d := range []string{"2026-11-30", "2026-12-02", "2026-12-04"} {
		x := w.expectRide(t, w.rideID(t, d, "outbound"), "assigned", "Ravi", r3Local(d, 8, 30))
		expectSkipReason(t, x, "")
		w.expectRide(t, w.rideID(t, d, "return"), "assigned", "Ravi", r3Local(d, 18, 30))
	}
	for _, d := range []string{"2026-11-25", "2026-11-27"} {
		for _, dir := range []string{"outbound", "return"} {
			x := w.expectRideStatus(t, w.rideID(t, d, dir), "skipped")
			expectSkipReason(t, x, "pause")
		}
	}
	ps := w.pauses(t)
	if len(ps) != 1 || ps[0].BackOn != "2026-11-30" || !ps[0].EndedEarly {
		t.Errorf("series_pauses %+v, want back_on 2026-11-30 and ended_early_at set", ps)
	}
	w.expectPushWith(t, "Ravi", pushR3Back, "30 Nov")

	t.Run("active again on the new back-on date", func(t *testing.T) {
		w.setLocal(t, "2026-11-30", 0, 1)
		w.Sweep(t)
		if st := w.seriesStatus(t, w.seriesID); st != "active" {
			t.Errorf("series %s on 30 Nov, want active", st)
		}
	})
}

// R3-I18: As I17 but give Ravi a cover ride Mon 30 Nov 08:20 first -> that
// ride needs_driver with an offer; the rest assigned.
func TestR3_I18_EndPauseEarlyWithClash(t *testing.T) {
	w := startR3(t)
	w.duringPause(t)
	w.coverRide(t, "Ravi", "2026-11-30", 8, 20, 9, 10)

	r := w.endPause(t, "Priya", "2026-11-30")
	expectStatus(t, r, http.StatusOK) // no needs_confirmation: no warning
	m := r.Map(t)
	if n := countOf(t, m, "rides_restored"); n != 5 {
		t.Errorf("rides_restored %d, want 5", n)
	}
	if n := countOf(t, m, "rides_offered"); n != 1 {
		t.Errorf("rides_offered %d, want 1", n)
	}
	w.Sweep(t)

	id := w.rideID(t, "2026-11-30", "outbound")
	w.expectRide(t, id, "needs_driver", "", r3Local("2026-11-30", 8, 30))
	off := w.expectOneRideOffer(t, id)
	w.expectRecipients(t, off.ID, "Suresh", "Anil", "Meena")
	w.expectRide(t, w.rideID(t, "2026-11-30", "return"), "assigned", "Ravi", r3Local("2026-11-30", 18, 30))
	for _, d := range []string{"2026-12-02", "2026-12-04"} {
		w.expectRide(t, w.rideID(t, d, "outbound"), "assigned", "Ravi", r3Local(d, 8, 30))
	}
	if s := w.slot(t, 1, "outbound"); s.DriverID != w.uid("Ravi") {
		t.Errorf("MON slot lost Ravi: %+v", s)
	}
	w.expectSomePush(t, "Priya", pushR3Finding)
}

// R3-I19: Pause; pause again; cancel; pause again -> second call 409
// pause_exists; cancel restores all rides; third call works.
func TestR3_I19_OnePauseAtATimeAndCancel(t *testing.T) {
	w := startR3(t)
	// A rider skip inside the range stays a rider skip through it all.
	own := w.rideID(t, "2026-11-25", "outbound")
	w.skipOK(t, own)

	w.pauseOK(t, "2026-11-23", "2026-12-07")
	expectErrorWithState(t, w.pause(t, "Priya", "2026-12-14", "2026-12-21"), http.StatusConflict, "pause_exists")
	if n := len(w.pauses(t)); n != 1 {
		t.Errorf("%d pauses after the refused one, want 1", n)
	}

	r := w.cancelPause(t, "Priya")
	expectStatus(t, r, http.StatusNoContent)
	for _, x := range w.priyaRidesBetween(t, "2026-11-23", "2026-12-07") {
		if x.str("id") == own {
			continue
		}
		if x.str("status") != "assigned" || x.str("driver_id") != w.uid("Ravi") {
			t.Errorf("%s ride %s / %s after cancel, want assigned to Ravi", x.str("local_date"), x.str("status"),
				w.driverName(t, x.str("driver_id")))
		}
		expectSkipReason(t, x, "")
	}
	// SPEC-AMBIGUITY: the spec doesn't say what a pause does to a ride the
	// rider had already skipped; it must stay skipped after the cancel.
	x := w.expectRideStatus(t, own, "skipped")
	expectSkipReason(t, x, "rider")
	ps := w.pauses(t)
	if len(ps) != 1 || !ps[0].Cancelled {
		t.Errorf("series_pauses %+v, want the pause cancelled", ps)
	}

	w.pauseOK(t, "2026-11-23", "2026-12-07")
	for _, x := range w.priyaRidesBetween(t, "2026-11-23", "2026-12-07") {
		if x.str("status") != "skipped" {
			t.Errorf("%s ride %s after the new pause, want skipped", x.str("local_date"), x.str("status"))
		}
	}
	if n := len(w.pauses(t)); n != 2 {
		t.Errorf("%d series_pauses rows, want 2 (cancelled + new)", n)
	}
}

// R3-I21: Another rider skips Priya's ride -> 403. Every R3 endpoint refuses
// another rider and a driver.
func TestR3_I21_Ownership(t *testing.T) {
	w := startR3(t)
	id := w.rideID(t, "2026-11-18", "outbound")

	expectStatus(t, w.skip(t, "Ankit", id), http.StatusForbidden)
	w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))

	for _, who := range []string{"Ankit", "Ravi"} {
		t.Run(who, func(t *testing.T) {
			expectStatus(t, w.skip(t, who, id), http.StatusForbidden)
			expectStatus(t, w.changePreview(t, who, id, "08:45"), http.StatusForbidden)
			expectStatus(t, w.change(t, who, id, "08:45", true), http.StatusForbidden)
			expectStatus(t, w.unskipPreview(t, who, id), http.StatusForbidden)
			expectStatus(t, w.unskip(t, who, id, true), http.StatusForbidden)
			expectStatus(t, w.slotsPreview(t, who, []int{3}, "outbound", "08:15"), http.StatusForbidden)
			expectStatus(t, w.slotsChange(t, who, []int{3}, "outbound", "08:15", true), http.StatusForbidden)
			expectStatus(t, w.pause(t, who, "2026-11-23", "2026-12-07"), http.StatusForbidden)
			expectStatus(t, w.endPause(t, who, "2026-11-30"), http.StatusForbidden)
			expectStatus(t, w.cancelPause(t, who), http.StatusForbidden)
			expectStatus(t, w.as(t, who).Do(t, http.MethodGet, pathR3Schedule(w.seriesID, "2026-11"), nil), http.StatusForbidden)
		})
	}
	x := w.expectRide(t, id, "assigned", "Ravi", r3Local("2026-11-18", 8, 30))
	expectRiderChanged(t, x, false)
	if s := w.slot(t, 3, "outbound"); s.PickupTime != "08:30" {
		t.Errorf("WED slot changed by another user: %+v", s)
	}
	if n := len(w.pauses(t)); n != 0 {
		t.Errorf("%d pauses created by another user", n)
	}
}
