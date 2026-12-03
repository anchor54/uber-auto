package integration

// R6+D6 driver-side tests (TestD6_I..) and edge cases: switch off, outside
// the booking window, driver not opted in, clashes with series rides, leave
// and day off, cancel cutoff, ownership. Contract: r6_d6_helpers_test.go.

import (
	"net/http"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// ---------------------------------------------------------------- D6 -------

// D6.0: switch on -> "requests stop at" before the next regular ride; a driver
// free all day has none; off and on again are saved.
func TestD6_I1_SwitchAndRequestsStopAt(t *testing.T) {
	w := startR6(t)
	r := w.setSwitch(t, "Imran", true)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)
	if on, _ := m["open"].(bool); !on {
		t.Errorf("switch response %s, want open true", r.Body)
	}
	// SPEC-AMBIGUITY: how "requests stop at" is worked out isn't given; it
	// must be after now and before his 17:30 pickup.
	s, _ := m["requests_stop_at"].(string)
	stop, err := time.Parse(time.RFC3339Nano, s)
	if err != nil {
		t.Fatalf("requests_stop_at %q: %v", s, err)
	}
	if !stop.After(r6Tue(11, 10, 0)) || !stop.Before(r6Tue(17, 30, 0)) {
		t.Errorf("requests_stop_at %s, want between now and 17:30", stop.In(ist))
	}
	r = w.setSwitch(t, "Farhan", true)
	expectStatus(t, r, http.StatusOK)
	if v := r.Map(t)["requests_stop_at"]; v != nil {
		t.Errorf("Farhan (free all day) requests_stop_at %v, want null", v)
	}

	expectStatus(t, w.setSwitch(t, "Imran", false), http.StatusOK)
	if w.oneTimeOn(t, "Imran") {
		t.Errorf("switch off not saved")
	}
	w.Advance(t, time.Minute)
	expectStatus(t, w.setSwitch(t, "Joseph", true), http.StatusOK)
	if !w.oneTimeOn(t, "Joseph") {
		t.Errorf("Joseph's switch on not saved")
	}
	var at time.Time
	w.one(t, `SELECT one_time_on_at FROM drivers WHERE user_id = $1`, []any{w.uid("Joseph")}, &at)
	if !at.Equal(r6Tue(11, 11, 0)) {
		t.Errorf("one_time_on_at %s, want 11:11", at.In(ist))
	}
	g := w.as(t, "Imran").Do(t, http.MethodGet, pathR6Switch, nil)
	expectStatus(t, g, http.StatusOK)
	if on, _ := g.Map(t)["open"].(bool); on {
		t.Errorf("GET switch %s, want open false", g.Body)
	}
}

// D6.0: a lapsed driver can't switch on (409 not_eligible); a rider gets 403.
func TestD6_I2_SwitchNotEligible(t *testing.T) {
	w := startR6(t)
	w.exec(t, `UPDATE drivers SET subscription_until = '2026-11-01' WHERE user_id = $1`, w.uid("Joseph"))
	expectError(t, w.setSwitch(t, "Joseph", true), http.StatusConflict, "not_eligible")
	if w.oneTimeOn(t, "Joseph") {
		t.Errorf("lapsed driver switched on")
	}
	expectError(t, w.setSwitch(t, "Kavya", true), http.StatusForbidden, "drivers_only")
	expectError(t, w.book(t, "Imran", r6NowBody("auto")), http.StatusForbidden, "riders_only")
}

// D6.1: the request card: listed in Requests, 30-second ring, fare.
func TestD6_I3_RequestCardNow(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.Advance(t, 10*time.Second)
	l := w.as(t, "Imran").Do(t, http.MethodGet, pathOffers, nil)
	expectStatus(t, l, http.StatusOK)
	if findObj(anyJSON(t, l), o.ID) == nil {
		t.Errorf("Imran's Requests don't list the now-ride offer: %s", l.Body)
	}
	g := w.as(t, "Imran").Do(t, http.MethodGet, pathOffer(o.ID), nil)
	expectStatus(t, g, http.StatusOK)
	m := g.Map(t)
	if strOf(m, "kind") != "ride" || strOf(m, "ride_id") != id || strOf(m, "status") != "open" {
		t.Errorf("offer.get %s", g.Body)
	}
	if sl := num(t, m["seconds_left"], "seconds_left"); sl != 20 {
		t.Errorf("seconds_left %v, want 20", sl)
	}
	if cr, _ := m["can_respond"].(bool); !cr {
		t.Errorf("can_respond false while the ring runs")
	}
	if ws, ok := m["window_seconds"]; !ok || num(t, ws, "window_seconds") != 30 {
		t.Errorf("window_seconds %v, want 30", ws)
	}
	// Joseph (switch off) never sees it: 404 like any offer not received.
	expectStatus(t, w.as(t, "Joseph").Do(t, http.MethodGet, pathOffer(o.ID), nil), http.StatusNotFound)
}

// Pick on read from the driver side: offer.get after the window runs the pick.
func TestD6_I4_PickOnOfferRead(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.markInterested(t, "Imran", o.ID)
	w.Clock.Set(r6Tue(11, 10, 31))
	g := w.as(t, "Imran").Do(t, http.MethodGet, pathOffer(o.ID), nil)
	expectStatus(t, g, http.StatusOK)
	w.expectNowAssigned(t, id, "Imran", r6LocImran, r6Tue(11, 10, 31))
	if res := strOf(g.Map(t), "result"); res != "picked" {
		t.Errorf("offer.get result %q, want picked (the pick ran in the call)", res)
	}
}

// Drivers not opted in, and of another type, can't say they're interested.
func TestD6_I5_NotARecipient(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	for _, n := range []string{"Joseph", "Vijay", "Salma", "Farhan"} {
		r := w.as(t, n).Do(t, http.MethodPost, pathMarkInterested(o.ID), nil)
		expectError(t, r, http.StatusForbidden, "not_a_recipient")
	}
	expectStatus(t, w.as(t, "Imran").Do(t, http.MethodPost, pathDismiss(o.ID), nil), http.StatusNoContent)
	if rec := w.recipients(t, o.ID)[w.uid("Imran")]; !rec.Dismissed {
		t.Errorf("Not for me not recorded")
	}
}

// D6.1b: a later ride is a card on Requests for drivers with the switch off.
func TestD6_I6_LaterRideCard(t *testing.T) {
	w := startR6(t)
	id, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(15, 0, 0)))
	o := w.liveOffer(t, id)
	l := w.as(t, "Joseph").Do(t, http.MethodGet, pathOffers, nil)
	expectStatus(t, l, http.StatusOK)
	card := findObj(anyJSON(t, l), o.ID)
	if card == nil {
		t.Fatalf("Joseph's Requests don't list the later ride: %s", l.Body)
	}
	if strOf(card, "kind") != "ride" || strOf(card, "ride_id") != id {
		t.Errorf("card %v", card)
	}
	if sl := num(t, card["seconds_left"], "seconds_left"); sl != 300 {
		t.Errorf("seconds_left %v, want 300", sl)
	}
	l = w.as(t, "Vijay").Do(t, http.MethodGet, pathOffers, nil)
	expectStatus(t, l, http.StatusOK)
	if findObj(anyJSON(t, l), o.ID) != nil {
		t.Errorf("bike driver sees the auto ride")
	}
}

// ride.location while the switch is on, with no ride: 204, location saved.
func TestD6_I7_LocationWhileSwitchOn(t *testing.T) {
	w := startR6(t)
	w.Advance(t, 30*time.Second)
	p := r6LocJoseph
	w.sendLocation(t, "Imran", p)
	var lat, lng float64
	var at time.Time
	w.one(t, `SELECT lat, lng, recorded_at FROM driver_locations WHERE driver_id = $1`, []any{w.uid("Imran")}, &lat, &lng, &at)
	if lat != p.Lat || lng != p.Lng || !at.Equal(r6Tue(11, 10, 30)) {
		t.Errorf("location (%v, %v) at %s", lat, lng, at.In(ist))
	}
}

// D6.2: after a paid one-time ride, today's count and amount received.
// SPEC-AMBIGUITY: no endpoint is named for D6.2's "One-time rides today {n} ·
// ₹{amount} received"; contract: GET /v1/driver/one-time-requests "today".
func TestD6_I8_RideCompleteSummary(t *testing.T) {
	w := startR6(t)
	id := w.pickedNowRide(t)
	w.Advance(t, 6*time.Minute)
	w.drvOK(t, "Imran", id, actArrived, nil)
	w.drvOK(t, "Imran", id, actStart, nil) // HLD: no PIN step
	w.Advance(t, 22*time.Minute)
	w.drvOK(t, "Imran", id, actEnd, nil)
	w.drvOK(t, "Imran", id, actPayment, map[string]any{"mark": "cash"})
	g := w.as(t, "Imran").Do(t, http.MethodGet, pathR6Switch, nil)
	expectStatus(t, g, http.StatusOK)
	today, _ := g.Map(t)["today"].(map[string]any)
	if today == nil || num(t, today["count"], "count") != 1 || int(num(t, today["received"], "received")) != r6Fare(t, "auto") {
		t.Errorf("today %v, want count 1, received %d", today, r6Fare(t, "auto"))
	}
}

// ---------------------------------------------------------------- edges ----

// A later quote hides "min away" and never says none nearby.
func TestR6_QuoteLater(t *testing.T) {
	w := startR6(t)
	r := w.quote(t, "Kavya", map[string]any{"pickup": r6Pickup, "drop": r6Drop, "when": "later",
		"pickup_at": r6Tue(15, 0, 0).UTC().Format(time.RFC3339)})
	expectStatus(t, r, http.StatusOK)
	for rt, q := range quoteTypes(t, r) {
		if q["min_away"] != nil {
			t.Errorf("%s min_away %v for a later ride, want null", rt, q["min_away"])
		}
		if nn, _ := q["none_nearby"].(bool); nn {
			t.Errorf("%s none_nearby for a later ride", rt)
		}
	}
}

// A type with no available driver can't be booked now; later it can.
func TestR6_BookNoneNearby(t *testing.T) {
	w := startR6(t)
	expectError(t, w.book(t, "Kavya", r6NowBody("cab_suv")), http.StatusConflict, "none_nearby")
	if n := w.count(t, `SELECT count(*) FROM rides WHERE rider_id = $1`, w.uid("Kavya")); n != 0 {
		t.Errorf("%d rides saved", n)
	}
	w.bookOK(t, "Kavya", r6LaterBody("cab_suv", r6Tue(15, 0, 0)))
}

// Locations over 2 minutes old: nobody is a recipient (none nearby); a fresh
// location brings Imran back.
func TestR6_StaleLocationNotRecipient(t *testing.T) {
	w := startR6(t)
	w.Clock.Set(r6Tue(11, 11, 50)) // every seeded location is 2m05s old
	expectError(t, w.book(t, "Kavya", r6NowBody("auto")), http.StatusConflict, "none_nearby")
	w.sendLocation(t, "Imran", r6LocImran)
	id := w.bookNow(t)
	w.expectRecipients(t, w.liveOffer(t, id).ID, "Imran")
}

// The driver's own switch: Imran off -> not a recipient (Farhan, beyond 5 km,
// comes in at round 2 only).
func TestR6_SwitchOffNotRecipient(t *testing.T) {
	w := startR6(t)
	expectStatus(t, w.setSwitch(t, "Imran", false), http.StatusOK)
	expectStatus(t, w.setSwitch(t, "Farhan", false), http.StatusOK)
	r := w.book(t, "Kavya", r6NowBody("auto"))
	// SPEC-AMBIGUITY: Salma is switched on and fresh but can't fit before
	// 11:40; whether that is "none nearby" (409) or a ride with an empty round
	// isn't said. Either way Imran must not be asked.
	if r.Status == http.StatusConflict {
		expectError(t, r, http.StatusConflict, "none_nearby")
		return
	}
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	id := strOf(rideObjOf(t, r), "id")
	if _, ok := w.recipients(t, w.offersOf(t, id)[0].ID)[w.uid("Imran")]; ok {
		t.Errorf("Imran (switch off) is a recipient")
	}
}

// Booking window boundaries: exactly 1 hour and exactly 7 days are fine; just
// outside and off the 5-minute step are 422 bad_time.
func TestR6_BookingWindowBoundaries(t *testing.T) {
	w := startR6(t)
	w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(12, 10, 0)))
	w.bookOK(t, "Kavya", r6LaterBody("auto", r6Day(31, 11, 10, 0))) // 1 Dec, 7 days
	for _, at := range []time.Time{r6Tue(12, 5, 0), r6Day(31, 11, 15, 0)} {
		expectError(t, w.book(t, "Kavya", r6LaterBody("auto", at)), http.StatusUnprocessableEntity, "bad_time")
	}
	// SPEC-AMBIGUITY: "in 5-minute steps" read as a rule the server enforces.
	expectError(t, w.book(t, "Kavya", r6LaterBody("auto", r6Tue(14, 3, 0))), http.StatusUnprocessableEntity, "bad_time")
}

// Later rides don't count as the active now-ride; a rider's regular ride at
// the same time is allowed.
func TestR6_LaterAndRegularAllowed(t *testing.T) {
	w := startR6(t)
	w.bookNow(t)
	w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(15, 0, 0)))
	w.bookOK(t, "Priya", r6LaterBody("auto", r6Tue(17, 30, 0))) // Priya's regular 17:30
}

// A later ride clashing with the driver's series ride: Imran (17:30 regular)
// is tried first and clashes; Farhan gets it; Imran is told it went elsewhere.
func TestR6_LaterRideClashesWithSeriesRide(t *testing.T) {
	w := startR6(t, testkit.WithShuffle("Imran", "Farhan"))
	id, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(17, 15, 0)))
	o := w.liveOffer(t, id)
	w.markInterested(t, "Imran", o.ID)
	w.markInterested(t, "Farhan", o.ID)
	w.Advance(t, 5*time.Minute)
	w.Sweep(t)
	if r := w.ride(t, id); r.str("status") != "assigned" || r.str("driver_id") != w.uid("Farhan") {
		t.Errorf("ride %s with %s, want assigned to Farhan", r.str("status"), w.driverName(t, r.str("driver_id")))
	}
	if res := w.result(t, o.ID, "Imran"); res != "clashed" {
		t.Errorf("Imran %q, want clashed", res)
	}
	if res := w.result(t, o.ID, "Farhan"); res != "picked" {
		t.Errorf("Farhan %q, want picked", res)
	}
	w.expectOutbox(t, "Imran", id, 1, pushR6WentOther)
	if r := w.ride(t, w.r6RegularRide(t, "Imran", r6Today)); r.str("status") != "assigned" || !r.time(t, "pickup_at").Equal(r6Tue(17, 30, 0)) {
		t.Errorf("Imran's regular ride moved: %v", r)
	}
}

// Later-ride recipients leave out drivers on leave or their day off that date
// (R4 ruling); the pick would treat them as clashes.
func TestR6_LaterRideSkipsLeaveAndDayOff(t *testing.T) {
	w := startR6(t)
	r := w.as(t, "Farhan").Do(t, http.MethodPost, pathD4Leave, leaveBody("2026-11-28", "2026-11-28"))
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	w.exec(t, `UPDATE drivers SET day_off = 6, day_off_set = true WHERE user_id = $1`, w.uid("Joseph"))
	id, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Day(28, 9, 0, 0)))
	o := w.liveOffer(t, id)
	rec := w.recipients(t, o.ID)
	for _, n := range []string{"Farhan", "Joseph"} {
		if _, ok := rec[w.uid(n)]; ok {
			t.Errorf("%s (leave / day off on Sat) is a recipient", n)
		}
	}
	if _, ok := rec[w.uid("Salma")]; !ok {
		t.Errorf("Salma is not a recipient")
	}
}

// Later ride: nobody interested in 3 rounds -> failed, Kavya told days ahead.
func TestR6_LaterRideNoDriverFails(t *testing.T) {
	w := startR6(t)
	id, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Day(28, 9, 0, 0)))
	for i := 0; i < 3; i++ {
		w.Advance(t, 5*time.Minute)
		w.Sweep(t)
	}
	r := w.ride(t, id)
	if r.str("status") != "failed" || r.str("fail_reason") != "no_driver" {
		t.Errorf("ride %s / %s, want failed / no_driver", r.str("status"), r.str("fail_reason"))
	}
	if n := len(w.offersOf(t, id)); n != 3 {
		t.Errorf("%d rounds, want 3", n)
	}
	w.expectOutbox(t, "Kavya", id, 1, pushR6NoLater)
}

// Cancel cutoff for later rides: under 1 hour -> 409 too_close_to_pickup;
// earlier -> cancelled and the driver told.
func TestR6_CancelCutoffLaterRide(t *testing.T) {
	w := startR6(t)
	a, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(14, 0, 0)))
	b, _ := w.bookOK(t, "Kavya", r6LaterBody("auto", r6Tue(15, 0, 0)))
	w.markInterested(t, "Joseph", w.liveOffer(t, a).ID)
	w.markInterested(t, "Farhan", w.liveOffer(t, b).ID)
	w.Advance(t, 5*time.Minute)
	w.Sweep(t)
	if w.ride(t, b).str("driver_id") != w.uid("Farhan") || w.ride(t, a).str("driver_id") != w.uid("Joseph") {
		t.Fatalf("set-up picks failed: a %v, b %v", w.ride(t, a), w.ride(t, b))
	}
	w.Clock.Set(r6Tue(13, 30, 0))
	expectErrorWithState(t, w.cancel(t, "Kavya", a, nil), http.StatusConflict, "too_close_to_pickup")
	if w.ride(t, a).str("status") != "assigned" {
		t.Errorf("ride a changed after a refused cancel")
	}
	expectStatus(t, w.cancel(t, "Kavya", b, nil), http.StatusOK)
	if r := w.ride(t, b); r.str("status") != "cancelled" {
		t.Errorf("ride b %s, want cancelled", r.str("status"))
	}
	w.expectOutbox(t, "Farhan", b, 1, pushR6Cancelled)
}

// After the driver arrives, cancelling needs a reason; the driver is told.
func TestR6_CancelAfterArrivalNeedsReason(t *testing.T) {
	w := startR6(t)
	id := w.pickedNowRide(t)
	w.Advance(t, 6*time.Minute)
	w.drvOK(t, "Imran", id, actArrived, nil)
	expectError(t, w.cancel(t, "Kavya", id, nil), http.StatusUnprocessableEntity, "reason_required")
	expectStatus(t, w.cancel(t, "Kavya", id, map[string]any{"reason": "changed_plans"}), http.StatusOK)
	r := w.ride(t, id)
	if r.str("status") != "cancelled" || r.str("cancel_reason") == "" {
		t.Errorf("ride %s reason %q, want cancelled with the reason", r.str("status"), r.str("cancel_reason"))
	}
	w.expectOutbox(t, "Imran", id, 1, pushR6Cancelled)
}

// A failed ride can't be cancelled: 409 wrong_status.
func TestR6_CancelWrongStatus(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	w.failNowRide(t, id)
	expectErrorWithState(t, w.cancel(t, "Kavya", id, nil), http.StatusConflict, "wrong_status")
}

// Ownership: another rider can't read or cancel the ride.
func TestR6_Ownership(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	expectError(t, w.as(t, "Priya").Do(t, http.MethodGet, pathR6Ride(id), nil), http.StatusForbidden, "forbidden")
	expectError(t, w.cancel(t, "Priya", id, nil), http.StatusForbidden, "forbidden")
	expectError(t, w.as(t, "Priya").Do(t, http.MethodPost, pathR6Retry(id), map[string]any{}), http.StatusForbidden, "forbidden")
	if w.ride(t, id).str("status") != "needs_driver" {
		t.Errorf("another rider changed the ride")
	}
}

// The rider closes the app: the sweeper closes the window and the result
// arrives as a push.
func TestR6_SweeperFallbackPick(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	w.markInterested(t, "Imran", w.liveOffer(t, id).ID)
	w.Clock.Set(r6Tue(11, 11, 0))
	w.Sweep(t)
	w.expectNowAssigned(t, id, "Imran", r6LocImran, r6Tue(11, 11, 0))
	w.expectPushes(t, "Kavya", pushR6ImranAway, 1)
}
