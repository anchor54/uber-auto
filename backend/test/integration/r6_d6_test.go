package integration

// R6+D6 One-Time Rides: one test per spec scenario (R6-I1..I16; I4 is in
// r6_d6_concurrency_test.go). Contract: r6_d6_helpers_test.go.

import (
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

)

// R6-I1: quote now -> auto fare from the fare rules, auto "min away" from
// Imran, SUV "none nearby".
func TestR6_I1_Quote(t *testing.T) {
	w := startR6(t)
	r := w.quote(t, "Kavya", map[string]any{"pickup": r6Pickup, "drop": r6Drop, "when": "now"})
	expectStatus(t, r, http.StatusOK)
	types := quoteTypes(t, r)
	for _, rt := range []string{"bike", "auto", "cab_hatchback", "cab_sedan", "cab_suv"} {
		q, ok := types[rt]
		if !ok {
			t.Errorf("quote has no %s: %s", rt, r.Body)
			continue
		}
		if got := num(t, q["fare"], rt+" fare"); int(got) != r6Fare(t, rt) {
			t.Errorf("%s fare %v, want %d (fare rules, road = straight x 1.4)", rt, got, r6Fare(t, rt))
		}
	}
	auto := types["auto"]
	// SPEC-AMBIGUITY: Joseph (1 km) is nearer but has the switch off; the
	// nearest *available* driver is Imran.
	if got := num(t, auto["min_away"], "auto min_away"); int(got) != r6Away(t, r6LocImran, "auto") {
		t.Errorf("auto min_away %v, want Imran's %d", got, r6Away(t, r6LocImran, "auto"))
	}
	if nn, _ := auto["none_nearby"].(bool); nn {
		t.Errorf("auto none_nearby true")
	}
	if got := num(t, types["bike"]["min_away"], "bike min_away"); int(got) != r6Away(t, r6LocVijay, "bike") {
		t.Errorf("bike min_away %v, want Vijay's %d", got, r6Away(t, r6LocVijay, "bike"))
	}
	suv := types["cab_suv"]
	if nn, _ := suv["none_nearby"].(bool); !nn || suv["min_away"] != nil {
		t.Errorf("SUV %v, want none_nearby true and min_away null", suv)
	}
	if m := r.Map(t); m["trip_minutes"] != nil && int(num(t, m["trip_minutes"], "trip_minutes")) != r6TripMinutes(t, "auto") {
		t.Errorf("trip_minutes %v, want %d", m["trip_minutes"], r6TripMinutes(t, "auto"))
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE rider_id = $1`, w.uid("Kavya")); n != 0 {
		t.Errorf("a quote saved %d rides", n)
	}
}

// R6-I2: book auto now -> round 1 recipients Imran only (not Salma: wouldn't
// end before 11:40; not Joseph: switch off; not Farhan: beyond 5 km; not the
// bike driver).
func TestR6_I2_RecipientsForNowRide(t *testing.T) {
	w := startR6(t)
	id, obj := w.bookOK(t, "Kavya", r6NowBody("auto"))
	if strOf(obj, "status") != "needs_driver" {
		t.Errorf("book returned status %q, want needs_driver", strOf(obj, "status"))
	}
	r := w.ride(t, id)
	checks := map[string]string{"kind": "one_time", "status": "needs_driver", "booked_for": "now", "vehicle_type": "auto",
		"rider_id": w.uid("Kavya"), "local_date": r6Today, "pickup_label": r6Pickup.Label, "drop_label": r6Drop.Label}
	for k, want := range checks {
		if got := r.str(k); got != want {
			t.Errorf("rides.%s = %q, want %q", k, got, want)
		}
	}
	if !r.null("series_id") || !r.null("slot_id") || !r.null("driver_id") {
		t.Errorf("one-time ride has series %q slot %q driver %q, want none", r.str("series_id"), r.str("slot_id"), r.str("driver_id"))
	}
	if r.str("fare_snapshot") != fmt.Sprint(r6Fare(t, "auto")) {
		t.Errorf("fare_snapshot %s, want %d", r.str("fare_snapshot"), r6Fare(t, "auto"))
	}
	if r.str("trip_minutes") != fmt.Sprint(r6TripMinutes(t, "auto")) {
		t.Errorf("trip_minutes %s, want %d", r.str("trip_minutes"), r6TripMinutes(t, "auto"))
	}
	if w.eventsFor(t, id) == 0 {
		t.Errorf("no events row for the booking")
	}
	o := w.liveOffer(t, id)
	w.expectNowRound(t, o, 1, 5)
	if o.Status != "open" || !o.OpenedAt.Equal(r6Tue(11, 10, 0)) {
		t.Errorf("offer %+v, want open from 11:10:00", o)
	}
	w.expectRecipients(t, o.ID, "Imran")
	w.expectOutbox(t, "Imran", id, 1, pushR6RideNow, fmt.Sprintf("₹%d", r6Fare(t, "auto")))
	for _, n := range []string{"Salma", "Joseph", "Farhan", "Vijay"} {
		w.expectOutbox(t, n, id, 0, pushR6RideNow)
	}
}

// R6-I3: Imran interested; at 11:10:31 Kavya's ride.get runs the pick ->
// on_the_way with Imran, pickup_at = now + travel (HLD: no PIN); pushes to both.
func TestR6_I3_PickOnRead(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.Clock.Set(r6Tue(11, 10, 5))
	w.markInterested(t, "Imran", o.ID)
	w.Clock.Set(r6Tue(11, 10, 31))
	got := w.getRide(t, "Kavya", id)

	if strOf(got, "status") != "on_the_way" {
		t.Fatalf("ride.get status %q, want on_the_way (the pick runs inside the call)", strOf(got, "status"))
	}
	r := w.expectNowAssigned(t, id, "Imran", r6LocImran, r6Tue(11, 10, 31))
	// HLD: no PIN step for now (one-time rides too): no PIN is checked.
	if d, _ := got["driver"].(map[string]any); d == nil || !strings.HasPrefix(strOf(d, "name"), "Imran") {
		t.Errorf("ride.get driver %v, want Imran", got["driver"])
	}
	if _, ok := got["eta_minutes"]; !ok {
		t.Errorf("ride.get has no eta_minutes")
	}
	if off := w.offersOf(t, id)[0]; off.Status != "closed" || off.Outcome != "assigned" {
		t.Errorf("offer %+v, want closed / assigned", off)
	}
	if res := w.result(t, o.ID, "Imran"); res != "picked" {
		t.Errorf("Imran's result %q, want picked", res)
	}
	if !w.oneTimeOn(t, "Imran") {
		t.Errorf("Imran's switch went off at the pick; it stays as it was")
	}
	away := fmt.Sprintf("%d min away", int(r.time(t, "pickup_at").Sub(r6Tue(11, 10, 31)).Round(time.Minute).Minutes()))
	w.expectOutbox(t, "Kavya", id, 1, pushR6ImranAway, pushR6MinAway) // HLD: no PIN in the push
	if w.outboxCount(t, "Kavya", id, away) == 0 {
		// SPEC-AMBIGUITY: the minutes in the push are the driver's travel.
		t.Logf("Kavya's push doesn't say %q (rounding)", away)
	}
	w.expectOutbox(t, "Imran", id, 1, pushR6GotIt, pushR6HeadTo)
	w.Sweep(t)
	w.expectPushes(t, "Kavya", pushR6ImranAway, 1)
	w.expectPushes(t, "Imran", pushR6GotIt, 1)
}

// pickedNowRide runs R6-I3's steps and returns the ride, on its way with Imran.
func (w *r6world) pickedNowRide(t *testing.T) string {
	t.Helper()
	id := w.bookNow(t)
	w.markInterested(t, "Imran", w.liveOffer(t, id).ID)
	w.Advance(t, 31*time.Second)
	if st := strOf(w.getRide(t, "Kavya", id), "status"); st != "on_the_way" {
		t.Fatalf("ride %s is %s after the pick, want on_the_way", id, st)
	}
	return id
}

// R6-I5: nobody interested -> round 2 at 8 km adds Farhan, round 3 at 12 km;
// after round 3 the ride fails (no_driver) and Kavya is told.
func TestR6_I5_RoundsWiden(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o1 := w.liveOffer(t, id)
	w.expectRecipients(t, o1.ID, "Imran")

	w.Clock.Set(r6Tue(11, 10, 31))
	w.getRide(t, "Kavya", id) // pick on read: no interest -> round 2
	if o := w.offersOf(t, id)[0]; o.Status != "closed" || o.Outcome != "no_fit" {
		t.Errorf("round 1 %+v, want closed / no_fit", o)
	}
	o2 := w.liveOffer(t, id)
	w.expectNowRound(t, o2, 2, 8)
	w.expectRecipients(t, o2.ID, "Imran", "Farhan")
	w.expectOutbox(t, "Farhan", id, 1, pushR6RideNow)

	w.Clock.Set(r6Tue(11, 11, 2))
	w.Sweep(t) // the sweeper closes round 2 as a fallback
	o3 := w.liveOffer(t, id)
	w.expectNowRound(t, o3, 3, 12)
	w.expectRecipients(t, o3.ID, "Imran", "Farhan")

	w.Clock.Set(r6Tue(11, 11, 33))
	got := w.getRide(t, "Kavya", id)
	if strOf(got, "status") != "failed" {
		t.Errorf("ride.get status %q, want failed", strOf(got, "status"))
	}
	r := w.ride(t, id)
	if r.str("status") != "failed" || r.str("fail_reason") != "no_driver" || !r.null("driver_id") {
		t.Errorf("ride %s / %s / %q, want failed / no_driver / no driver", r.str("status"), r.str("fail_reason"), r.str("driver_id"))
	}
	w.expectNoLiveOffer(t, id)
	if n := len(w.offersOf(t, id)); n != 3 {
		t.Errorf("%d rounds, want 3", n)
	}
	w.expectOutbox(t, "Kavya", id, 1, pushR6NoAuto)
}

// R6-I6: interest at 11:10:32, after the window -> 409 offer_closed.
func TestR6_I6_LateInterest(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.Clock.Set(r6Tue(11, 10, 32))
	r := w.as(t, "Imran").Do(t, http.MethodPost, pathMarkInterested(o.ID), nil)
	expectErrorWithState(t, r, http.StatusConflict, "offer_closed")
	if rec := w.recipients(t, o.ID)[w.uid("Imran")]; rec.Interested {
		t.Errorf("late interest was recorded")
	}
	if r := w.ride(t, id); r.str("driver_id") == w.uid("Imran") {
		t.Errorf("Imran got the ride with late interest")
	}
}

// R6-I7: cancel at 11:10:10 -> cancelled, offer closed cancelled, no pick at
// 11:10:30.
func TestR6_I7_CancelWhileSearching(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.Clock.Set(r6Tue(11, 10, 5))
	w.markInterested(t, "Imran", o.ID)
	w.Clock.Set(r6Tue(11, 10, 10))
	events := w.eventsFor(t, id)
	r := w.cancel(t, "Kavya", id, nil)
	expectStatus(t, r, http.StatusOK)
	if st := strOf(rideObjOf(t, r), "status"); st != "cancelled" {
		t.Errorf("cancel returned %q, want cancelled", st)
	}
	if off := w.offersOf(t, id)[0]; off.Status != "closed" || off.Outcome != "cancelled" {
		t.Errorf("offer %+v, want closed / cancelled", off)
	}
	if w.eventsFor(t, id) <= events {
		t.Errorf("no events row for the cancel")
	}

	w.Clock.Set(r6Tue(11, 10, 31))
	w.getRide(t, "Kavya", id)
	w.Sweep(t)
	rr := w.ride(t, id)
	if rr.str("status") != "cancelled" || !rr.null("driver_id") {
		t.Errorf("ride %s with %q, want cancelled with no driver", rr.str("status"), rr.str("driver_id"))
	}
	if n := w.pickedCount(t, id); n != 0 {
		t.Errorf("%d picks after the cancel", n)
	}
	if n := len(w.offersOf(t, id)); n != 1 {
		t.Errorf("%d offers, want 1 (no new round)", n)
	}
	w.expectOutbox(t, "Imran", id, 0, pushR6GotIt)
}

// R6-I8: cancel after the pick, before arrival -> cancelled, Imran pushed, his
// busy window free again.
func TestR6_I8_CancelAfterPick(t *testing.T) {
	w := startR6(t)
	id := w.pickedNowRide(t)
	before := w.ride(t, id)
	from, to := before.time(t, "pickup_at"), before.time(t, "busy_until")
	r := w.cancel(t, "Kavya", id, nil)
	expectStatus(t, r, http.StatusOK)
	rr := w.ride(t, id)
	if rr.str("status") != "cancelled" {
		t.Errorf("ride %s, want cancelled", rr.str("status"))
	}
	w.expectOutbox(t, "Imran", id, 1, pushR6Cancelled)
	if n := w.activeRidesOverlapping(t, "Imran", from, to); n != 0 {
		t.Errorf("Imran still holds %d rides in %s-%s", n, from.In(ist), to.In(ist))
	}
	// Free again: he can take another now-ride.
	w.sendLocation(t, "Imran", r6LocImran)
	id2 := w.bookNow(t)
	w.markInterested(t, "Imran", w.liveOffer(t, id2).ID)
	w.Advance(t, 31*time.Second)
	w.getRide(t, "Kavya", id2)
	if r := w.ride(t, id2); r.str("status") != "on_the_way" || r.str("driver_id") != w.uid("Imran") {
		t.Errorf("second ride %s with %s, want on_the_way with Imran", r.str("status"), w.driverName(t, r.str("driver_id")))
	}
}

// R6-I9: arrived, start (HLD: no PIN), complete, both payment marks -> same states
// and fields as a regular ride; Kavya sees the "make it weekly" card data.
func TestR6_I9_FullRide(t *testing.T) {
	w := startR6(t)
	id := w.pickedNowRide(t)

	w.Advance(t, 6*time.Minute)
	w.drvOK(t, "Imran", id, actArrived, nil)
	w.Advance(t, time.Minute)
	// HLD: no PIN step for now, one-time rides too: start takes {} as in R2.
	w.drvOK(t, "Imran", id, actStart, nil)
	w.Advance(t, 22*time.Minute)
	w.drvOK(t, "Imran", id, actEnd, nil)
	w.drvOK(t, "Imran", id, actPayment, map[string]any{"mark": "upi"})
	r := w.as(t, "Kavya").Do(t, http.MethodPost, pathRideRiderPaid(id), map[string]any{"mark": "upi"})
	expectStatus(t, r, http.StatusOK)
	r = w.as(t, "Kavya").Do(t, http.MethodPost, pathRideRate(id), map[string]any{"stars": 5, "tags": []string{"on_time"}})
	expectStatus(t, r, http.StatusOK)

	rr := w.ride(t, id)
	if rr.str("status") != "completed" {
		t.Errorf("status %s, want completed", rr.str("status"))
	}
	for _, col := range []string{"arrived_at", "picked_up_at", "completed_at"} {
		if rr.null(col) {
			t.Errorf("rides.%s not set", col)
		}
	}
	if rr.str("driver_paid_mark") != "upi" || rr.str("rider_paid_mark") != "upi" || rr.str("rider_stars") != "5" {
		t.Errorf("marks %q / %q, stars %q", rr.str("driver_paid_mark"), rr.str("rider_paid_mark"), rr.str("rider_stars"))
	}
	w.expectOutbox(t, "Kavya", id, -1, pushR2Completed)

	got := w.getRide(t, "Kavya", id)
	if strOf(got, "payment_status") != "paid" || strOf(got, "kind") != "one_time" {
		t.Errorf("ride.get payment_status %q kind %q, want paid / one_time", strOf(got, "payment_status"), strOf(got, "kind"))
	}
	// SPEC-AMBIGUITY: the card's data is not named in the spec; contract:
	// "make_it_weekly": {"pickup", "drop", "ride_type", "local_pickup_time"}.
	mw, _ := got["make_it_weekly"].(map[string]any)
	if mw == nil {
		t.Fatalf("ride.get has no make_it_weekly: %v", got)
	}
	if p, _ := mw["pickup"].(map[string]any); strOf(p, "label") != r6Pickup.Label {
		t.Errorf("make_it_weekly pickup %v", mw["pickup"])
	}
	if d, _ := mw["drop"].(map[string]any); strOf(d, "label") != r6Drop.Label {
		t.Errorf("make_it_weekly drop %v", mw["drop"])
	}
	if strOf(mw, "ride_type") != "auto" {
		t.Errorf("make_it_weekly ride_type %v", mw["ride_type"])
	}
	if want := rr.time(t, "pickup_at").In(ist).Format("15:04"); strOf(mw, "local_pickup_time") != want {
		t.Errorf("make_it_weekly local_pickup_time %v, want %s", mw["local_pickup_time"], want)
	}
}

// R6-I10: Imran interested, then (same minute) On my way for a regular ride
// at 11:25 -> at the pick he is on_the_way: recorded clashed; switch off.
func TestR6_I10_RegularRideWins(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	o := w.liveOffer(t, id)
	w.markInterested(t, "Imran", o.ID)
	// Things changed: his regular ride now starts at 11:25 (set directly).
	reg := w.r6RegularRide(t, "Imran", r6Today)
	w.exec(t, `UPDATE rides SET pickup_at = $2, drop_at = $2::timestamptz + interval '51 minutes',
		busy_until = $2::timestamptz + interval '61 minutes' WHERE id = $1`, reg, r6Tue(11, 25, 0))
	w.Clock.Set(r6Tue(11, 10, 20))
	w.drvOK(t, "Imran", reg, actOnMyWay, nil)
	if w.oneTimeOn(t, "Imran") {
		t.Errorf("On my way for a regular ride didn't switch one-time rides off")
	}
	w.Clock.Set(r6Tue(11, 10, 31))
	w.getRide(t, "Kavya", id)
	if res := w.result(t, o.ID, "Imran"); res != "clashed" {
		t.Errorf("Imran's result %q, want clashed", res)
	}
	r := w.ride(t, id)
	if r.str("driver_id") == w.uid("Imran") || r.str("status") == "on_the_way" {
		t.Errorf("ride %s with %s; Imran must not get it", r.str("status"), w.driverName(t, r.str("driver_id")))
	}
	if r := w.ride(t, reg); r.str("status") != "on_the_way" || r.str("driver_id") != w.uid("Imran") {
		t.Errorf("Imran's regular ride %s, want still on_the_way with him", r.str("status"))
	}
	if w.oneTimeOn(t, "Imran") {
		t.Errorf("one_time_on true after the pick, want false")
	}
}

// R6-I11: a now-ride and a cover ride both close in one sweep with Imran
// interested in both -> he gets one; the other records him clashed.
// SPEC-AMBIGUITY: the spec's cover ride is "for 11:30"; the seed's nearest
// regular ride is Salma's 11:40 (Ankit), so she gives that up.
func TestR6_I11_TwoPicksOneDriver(t *testing.T) {
	w := startR6(t)
	cover := w.r6RegularRide(t, "Salma", r6Today)
	w.drvOK(t, "Salma", cover, actGiveUp, map[string]any{"reason": "vehicle"})
	oc := w.offersOf(t, cover)
	if len(oc) != 1 || oc[0].Status != "open" {
		t.Fatalf("cover offers %+v, want one open", oc)
	}
	coverOffer := oc[0]

	w.Clock.Set(coverOffer.ExpiresAt.Add(-30 * time.Second)) // both windows end together
	w.sendLocation(t, "Imran", r6LocImran)
	now := w.bookNow(t)
	nowOffer := w.liveOffer(t, now)
	w.markInterested(t, "Imran", coverOffer.ID)
	w.markInterested(t, "Imran", nowOffer.ID)

	w.Clock.Set(coverOffer.ExpiresAt.Add(time.Second))
	w.Sweep(t)

	gotCover := w.ride(t, cover).str("driver_id") == w.uid("Imran")
	gotNow := w.ride(t, now).str("driver_id") == w.uid("Imran")
	if gotCover == gotNow {
		t.Fatalf("Imran has cover=%v now=%v, want exactly one", gotCover, gotNow)
	}
	if gotNow {
		w.expectNowAssigned(t, now, "Imran", r6LocImran, coverOffer.ExpiresAt.Add(time.Second))
		if res := w.result(t, coverOffer.ID, "Imran"); res != "clashed" {
			t.Errorf("cover offer: Imran %q, want clashed", res)
		}
	} else {
		if r := w.ride(t, cover); r.str("status") != "assigned" {
			t.Errorf("cover ride %s, want assigned", r.str("status"))
		}
		if res := w.result(t, nowOffer.ID, "Imran"); res != "clashed" {
			t.Errorf("now offer: Imran %q, want clashed", res)
		}
	}
}

// R6-I12: book Sat 09:00 on Thu 19:00; Farhan interested; close after 5 min ->
// assigned to Farhan at Sat 09:00; the Fri 20:00 reminder includes it; on Sat
// with no On my way at 08:45 it goes to a one-ride offer.
func TestR6_I12_LaterRide(t *testing.T) {
	w := startR6(t)
	w.Clock.Set(r6Day(26, 19, 0, 0))
	w.Sweep(t)
	w.resetOutbox(t)
	sat := r6Day(28, 9, 0, 0)
	id, obj := w.bookOK(t, "Kavya", r6LaterBody("auto", sat))
	if strOf(obj, "status") != "needs_driver" {
		t.Errorf("book status %q, want needs_driver", strOf(obj, "status"))
	}
	r := w.ride(t, id)
	if r.str("booked_for") != "later" || r.str("kind") != "one_time" || !r.time(t, "pickup_at").Equal(sat) || r.str("local_date") != "2026-11-28" {
		t.Errorf("ride %v, want later one_time at Sat 09:00", r)
	}
	o := w.liveOffer(t, id)
	if o.Kind != "ride" || o.Round != 1 || o.WindowSeconds != 300 || o.ExpiresAt.Sub(o.OpenedAt) != 5*time.Minute || o.RadiusKm != nil {
		t.Errorf("offer %+v, want kind ride, round 1, 300 s, no radius", o)
	}
	rec := w.recipients(t, o.ID)
	// No switch, location or radius rules: Joseph (switch off) and Farhan
	// (7 km) are recipients; the bike driver is not.
	for _, n := range []string{"Joseph", "Farhan"} {
		if _, ok := rec[w.uid(n)]; !ok {
			t.Errorf("%s is not a recipient of the later ride", n)
		}
	}
	if _, ok := rec[w.uid("Vijay")]; ok {
		t.Errorf("bike driver Vijay is a recipient")
	}
	w.expectOutbox(t, "Joseph", id, 1, pushR6OneTime)

	w.markInterested(t, "Farhan", o.ID)
	w.Advance(t, 5*time.Minute)
	w.Sweep(t)
	r = w.ride(t, id)
	if r.str("status") != "assigned" || r.str("driver_id") != w.uid("Farhan") || !r.time(t, "pickup_at").Equal(sat) {
		t.Fatalf("ride %s with %s at %s, want assigned to Farhan at Sat 09:00", r.str("status"),
			w.driverName(t, r.str("driver_id")), r.time(t, "pickup_at").In(ist))
	}
	w.expectOutbox(t, "Kavya", id, 1, pushR6FarhanPicks)
	w.expectOutbox(t, "Farhan", id, 1, pushR6YoullPick)

	w.Clock.Set(r6Day(27, 20, 0, 0))
	w.Sweep(t)
	found := false
	for _, m := range w.Push.To("Farhan") {
		if strings.Contains(m.Title+" "+m.Body, pushR2Tomorrow) && strings.Contains(m.Data["ride_ids"], id) {
			found = true
		}
	}
	if !found {
		t.Errorf("Farhan's Fri 20:00 reminder doesn't include the ride; pushes %q", w.pushTextsTo("Farhan"))
	}
	if w.ride(t, id).null("reminder_sent_at") {
		t.Errorf("reminder_sent_at not set")
	}

	w.Clock.Set(r6Day(28, 8, 45, 0))
	w.Sweep(t)
	r = w.ride(t, id)
	if r.str("status") != "needs_driver" || !r.null("driver_id") {
		t.Errorf("at 08:45 ride %s with %q, want needs_driver with no driver", r.str("status"), r.str("driver_id"))
	}
	o2 := w.liveOffer(t, id)
	if o2.Kind != "ride" || o2.Round != 1 || o2.ID == o.ID {
		t.Errorf("08:45 offer %+v, want a new one-ride offer, round 1", o2)
	}
	if _, ok := w.recipients(t, o2.ID)[w.uid("Farhan")]; ok {
		t.Errorf("Farhan (who didn't start) is a recipient of the new offer")
	}
}

// R6-I13: 40 minutes ahead and 8 days ahead -> both 422 bad_time.
func TestR6_I13_LaterRideBounds(t *testing.T) {
	w := startR6(t)
	for _, at := range []time.Time{r6Tue(11, 50, 0), r6Day(24+8, 11, 10, 0)} {
		expectError(t, w.book(t, "Kavya", r6LaterBody("auto", at)), http.StatusUnprocessableEntity, "bad_time")
		q := w.quote(t, "Kavya", map[string]any{"pickup": r6Pickup, "drop": r6Drop, "when": "later", "pickup_at": at.UTC().Format(time.RFC3339)})
		expectError(t, q, http.StatusUnprocessableEntity, "bad_time")
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE rider_id = $1`, w.uid("Kavya")); n != 0 {
		t.Errorf("%d rides saved", n)
	}
}

// R6-I14: book now twice -> 409 active_one_time_exists (searching, and on the way).
func TestR6_I14_OneNowRideAtATime(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	expectError(t, w.book(t, "Kavya", r6NowBody("auto")), http.StatusConflict, "active_one_time_exists")
	w.markInterested(t, "Imran", w.liveOffer(t, id).ID)
	w.Advance(t, 31*time.Second)
	w.getRide(t, "Kavya", id)
	expectError(t, w.book(t, "Kavya", r6NowBody("bike")), http.StatusConflict, "active_one_time_exists")
	if n := w.count(t, `SELECT count(*) FROM rides WHERE rider_id = $1`, w.uid("Kavya")); n != 1 {
		t.Errorf("%d rides, want 1", n)
	}
	// Once cancelled, a new now-ride is fine.
	expectStatus(t, w.cancel(t, "Kavya", id, nil), http.StatusOK)
	w.bookOK(t, "Kavya", r6NowBody("bike"))
}

// R6-I15: Imran's last location 11 minutes old; RunOnce -> one_time_on false,
// push sent.
func TestR6_I15_SwitchTurnsItselfOff(t *testing.T) {
	w := startR6(t)
	w.Clock.Set(r6Tue(11, 12, 0))
	w.sendLocation(t, "Salma", r6LocSalma) // 9 minutes old at 11:21 -> stays on
	w.Clock.Set(r6Tue(11, 20, 45))         // Imran's 11:09:45 location: 11 min old
	w.Sweep(t)
	if w.oneTimeOn(t, "Imran") {
		t.Errorf("Imran's switch still on")
	}
	if !w.oneTimeOn(t, "Salma") {
		t.Errorf("Salma's switch went off with a 9-minute-old location")
	}
	w.expectPushes(t, "Imran", pushR6SwitchOff, 1)
	w.expectPushes(t, "Salma", pushR6SwitchOff, 0)
	w.Sweep(t)
	w.expectPushes(t, "Imran", pushR6SwitchOff, 1) // once
}

// R6-I16: continue I5; one_time.retry -> new ride and round-1 offer with the
// same details; the failed ride unchanged.
func TestR6_I16_RetryAfterFailure(t *testing.T) {
	w := startR6(t)
	id := w.bookNow(t)
	w.failNowRide(t, id)
	failed := w.ride(t, id)

	r := w.as(t, "Kavya").Do(t, http.MethodPost, pathR6Retry(id), map[string]any{})
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	nid := strOf(rideObjOf(t, r), "id")
	if nid == "" || nid == id {
		t.Fatalf("retry returned ride %q, want a new ride", nid)
	}
	n := w.ride(t, nid)
	for _, k := range []string{"kind", "booked_for", "vehicle_type", "pickup_lat", "pickup_lng", "pickup_label",
		"drop_lat", "drop_lng", "drop_label", "fare_snapshot", "rider_id", "trip_minutes"} {
		if n.str(k) != failed.str(k) {
			t.Errorf("new ride %s = %q, failed ride had %q", k, n.str(k), failed.str(k))
		}
	}
	if n.str("status") != "needs_driver" {
		t.Errorf("new ride %s, want needs_driver", n.str("status"))
	}
	o := w.liveOffer(t, nid)
	w.expectNowRound(t, o, 1, 5)
	w.expectRecipients(t, o.ID, "Imran")
	after := w.ride(t, id)
	if after.str("status") != "failed" || after.str("version") != failed.str("version") || after.str("fail_reason") != "no_driver" {
		t.Errorf("failed ride changed: %v", after)
	}
	expectError(t, w.as(t, "Kavya").Do(t, http.MethodPost, pathR6Retry(nid), map[string]any{}), http.StatusConflict, "not_failed")
}
