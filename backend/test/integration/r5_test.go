package integration

// R5 "Account and Cancelling": one test per spec Integration tests row
// (R5-I1 .. R5-I16; R5-I10 is in r5_concurrency_test.go).
// Contract: r5_helpers_test.go. Seed: testkit.WithSeed("r5").

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"
)

// lastRide is R5-I1's chosen last ride: Fri 27 Nov 18:30 (return).
func (w *r5world) lastRide(t *testing.T) (string, time.Time) {
	t.Helper()
	id := w.rideID(t, fri27, "return")
	at := w.ride(t, id).time(t, "pickup_at")
	if !at.Equal(r3Local(fri27, 18, 30)) {
		t.Fatalf("Fri 27 Nov return ride picks up at %s, want 18:30", at.In(ist))
	}
	return id, at
}

// endI1 runs R5-I1's step and returns the last ride's pickup time.
func (w *r5world) endI1(t *testing.T) time.Time {
	t.Helper()
	id, at := w.lastRide(t)
	w.endOK(t, id, reasonWFH)
	return at
}

// R5-I1: series.end with last ride Fri 27 Nov 18:30, reason "working from
// home" -> ends_on = 27 Nov; every ride after it cancelled (series_ended);
// rides up to it unchanged; series still active; Ravi's push; one events row.
func TestR5_I1_EndWithLastRide(t *testing.T) {
	w := startR5(t)
	before := w.snapshot(t)
	events := w.eventsFor(t, w.seriesID)
	last, lastAt := w.lastRide(t)

	resp := w.endOK(t, last, reasonWFH)

	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "active" || s.str("ends_on") != fri27 || s.str("end_reason") != reasonWFH || !s.null("ended_at") {
		t.Errorf("series status %q ends_on %q end_reason %q ended_at %q; want active / %s / %s / null",
			s.str("status"), s.str("ends_on"), s.str("end_reason"), s.str("ended_at"), fri27, reasonWFH)
	}
	if v, _ := findKey(resp, "ends_on"); v != fri27 {
		t.Errorf("response ends_on %v, want %s: %v", v, fri27, resp)
	}
	if v, _ := findKey(resp, "status"); v != "active" {
		t.Errorf("response series status %v, want active", v)
	}

	after := w.ridesAfter(t, lastAt)
	if len(after) != 8 { // Mon 30, Wed 2, Fri 4, Mon 7: two each
		t.Errorf("%d rides after Fri 27 18:30, want 8 (rows kept)", len(after))
	}
	for _, r := range after {
		expectCancelledByEnd(t, r)
	}
	if got := idsUnder(resp, "rides_cancelled"); !sameSet(got, rideIDs(after)) {
		t.Errorf("rides_cancelled %v, want %v", got, rideIDs(after))
	}
	for _, r := range w.priyaRides(t) {
		if r.time(t, "pickup_at").After(lastAt) {
			continue
		}
		b := before[r.str("id")]
		if r.str("status") != b.str("status") || r.str("driver_id") != b.str("driver_id") || r.str("cancel_reason") != "" {
			t.Errorf("ride %s (%s) changed: %s/%s -> %s/%s cancel_reason %q", r.str("id"), r.str("local_date"),
				b.str("status"), b.str("driver_id"), r.str("status"), r.str("driver_id"), r.str("cancel_reason"))
		}
	}

	w.expectOutbox(t, "Ravi", 1, "Priya's last ride with you is Fri 27 Nov, 18:30", "Mon/Wed/Fri", "08:30 and 18:30", pushR5FreeFrom)
	w.expectOutbox(t, "Ravi", 1, "Priya")
	if got := w.outbox(t, "Priya"); len(got) != 0 {
		t.Errorf("Priya was told %q; the rider gets no push for her own end", got)
	}
	if got := w.eventsFor(t, w.seriesID) - events; got != 1 {
		t.Errorf("%d new events rows for the series, want 1", got)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND status = 'cancelled'`, w.ankitSeries); n != 0 {
		t.Errorf("%d of Ankit's rides cancelled", n)
	}
}

// R5-I2: continue I1; clock 28 Nov 00:01; RunOnce twice -> ended, ended_at
// set, slots inactive with driver_id kept; the second run changes nothing;
// generation creates no rides after 27 Nov.
func TestR5_I2_SeriesEndsAtMidnightOnce(t *testing.T) {
	w := startR5(t)
	lastAt := w.endI1(t)
	cancelled := rideIDs(w.ridesAfter(t, lastAt))

	// A sweep before the end (window to 9 Dec) generates nothing past ends_on
	// and does not bring cancelled rides back.
	w.setLocal(t, wed25, 2, 0)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "active" {
		t.Errorf("series %s on 25 Nov, want active until 27 Nov", st)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date > $2::date`, w.seriesID, mon07); n != 0 {
		t.Errorf("generation created %d rides after 7 Dec for a series ending 27 Nov", n)
	}
	for _, r := range w.ridesAfter(t, lastAt) {
		expectCancelledByEnd(t, r)
	}

	w.markOutbox(t)
	w.setLocal(t, sat28, 0, 1)
	w.Sweep(t)

	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "ended" {
		t.Fatalf("series %q after the 28 Nov 00:01 sweep, want ended", s.str("status"))
	}
	if s.null("ended_at") {
		t.Errorf("ended_at not set")
	} else if e := s.time(t, "ended_at"); e.Before(r3Local(sat28, 0, 0)) || e.After(r3Local(sat28, 0, 1)) {
		t.Errorf("ended_at %s, want 28 Nov 00:00-00:01 IST", e.In(ist))
	}
	if s.str("ends_on") != fri27 || s.str("end_reason") != reasonWFH {
		t.Errorf("ends_on %q end_reason %q, want kept", s.str("ends_on"), s.str("end_reason"))
	}
	w.expectSlotsInactiveKept(t, nil)
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date > $2::date AND status <> 'cancelled'`,
		w.seriesID, fri27); n != 0 {
		t.Errorf("%d live rides after 27 Nov", n)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date > $2::date`, w.seriesID, fri27); n != len(cancelled) {
		t.Errorf("%d ride rows after 27 Nov, want %d (generation must create none)", n, len(cancelled))
	}
	if n := w.outboxCount(t, "Priya", "ended"); n != 0 {
		t.Errorf("Priya got %d pushes about the end; spec: none", n)
	}

	s1 := mustJSON(t, w.seriesJSON(t, w.seriesID))
	sl1 := mustJSON(t, w.slots(t, w.seriesID))
	ev1 := w.eventsFor(t, w.seriesID)
	n1 := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1`, w.seriesID)
	w.Advance(t, time.Minute)
	w.Sweep(t)
	if s2 := mustJSON(t, w.seriesJSON(t, w.seriesID)); string(s2) != string(s1) {
		t.Errorf("second run changed the series:\n%s\n%s", s1, s2)
	}
	if sl2 := mustJSON(t, w.slots(t, w.seriesID)); string(sl2) != string(sl1) {
		t.Errorf("second run changed the slots")
	}
	if ev2 := w.eventsFor(t, w.seriesID); ev2 != ev1 {
		t.Errorf("second run wrote %d events for the series", ev2-ev1)
	}
	if n2 := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1`, w.seriesID); n2 != n1 {
		t.Errorf("second run created %d rides", n2-n1)
	}
}

// R5-I3: series.end with now -> every future ride cancelled; series ended at once.
func TestR5_I3_EndNow(t *testing.T) {
	w := startR5(t)
	now := w.Clock.Now()
	past := w.rideID(t, mon23, "outbound") // 08:30 today, already past
	events := w.eventsFor(t, w.seriesID)

	resp := w.endOK(t, "", "too_expensive")

	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "ended" || s.null("ended_at") {
		t.Fatalf("series %q ended_at %q, want ended at once", s.str("status"), s.str("ended_at"))
	}
	if e := s.time(t, "ended_at"); !e.Equal(now) {
		t.Errorf("ended_at %s, want %s", e.In(ist), now.In(ist))
	}
	if s.str("end_reason") != "too_expensive" {
		t.Errorf("end_reason %q, want too_expensive", s.str("end_reason"))
	}
	if v, _ := findKey(resp, "status"); v != "ended" {
		t.Errorf("response status %v, want ended", v)
	}
	future := w.ridesAfter(t, now)
	if len(future) != 13 { // Mon 23 18:30, then two a day on Wed 25 .. Mon 7 Dec (6 days)
		t.Errorf("%d future rides, want 13", len(future))
	}
	for _, r := range future {
		expectCancelledByEnd(t, r)
	}
	if got := idsUnder(resp, "rides_cancelled"); !sameSet(got, rideIDs(future)) {
		t.Errorf("rides_cancelled %v, want %v", got, rideIDs(future))
	}
	if r := w.ride(t, past); r.str("status") != "assigned" || r.str("cancel_reason") != "" {
		t.Errorf("this morning's (past) ride is %s / %q, want untouched", r.str("status"), r.str("cancel_reason"))
	}
	w.expectSlotsInactiveKept(t, nil)
	w.expectOutbox(t, "Ravi", 1, pushR5Ended)
	w.expectOutbox(t, "Ravi", 0, pushR5LastRide)
	if got := w.outbox(t, "Priya"); len(got) != 0 {
		t.Errorf("Priya was told %q", got)
	}
	if got := w.eventsFor(t, w.seriesID) - events; got != 1 {
		t.Errorf("%d new events rows for the series, want 1", got)
	}

	// Generation ignores the ended series.
	n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1`, w.seriesID)
	w.setLocal(t, "2026-11-25", 2, 0)
	w.Sweep(t)
	if n2 := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1`, w.seriesID); n2 != n {
		t.Errorf("generation created %d rides for an ended series", n2-n)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND pickup_at > $2 AND status <> 'cancelled'`,
		w.seriesID, now); n != 0 {
		t.Errorf("%d future rides not cancelled after a sweep", n)
	}
}

// R5-I4: clock Mon 07:40; choose Mon 08:30 as last ride -> 409 too_close_to_pickup.
func TestR5_I4_CutoffOnTheLastRide(t *testing.T) {
	w := startR5(t)
	w.setLocal(t, mon30, 7, 40)
	before := w.snapshot(t)
	id := w.rideID(t, mon30, "outbound")

	r := w.end(t, "Priya", w.seriesID, id, reasonWFH)
	expectErrorWithState(t, r, http.StatusConflict, "too_close_to_pickup")

	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "active" || !s.null("ends_on") || !s.null("ended_at") {
		t.Errorf("series %q ends_on %q ended_at %q, want unchanged", s.str("status"), s.str("ends_on"), s.str("ended_at"))
	}
	for _, x := range w.priyaRides(t) {
		if b := before[x.str("id")]; x.str("status") != b.str("status") {
			t.Errorf("ride %s changed %s -> %s", x.str("local_date"), b.str("status"), x.str("status"))
		}
	}
	if got := w.outbox(t, "Ravi"); len(got) != 0 {
		t.Errorf("Ravi was told %q", got)
	}
}

// R5-I5: continue I1 on Tue; series.keep -> ends_on null; cancelled rides
// back to assigned with Ravi; Ravi's "keeping" push.
func TestR5_I5_KeepMyCommute(t *testing.T) {
	w := startR5(t)
	lastAt := w.endI1(t)
	cancelled := rideIDs(w.ridesAfter(t, lastAt))
	w.setLocal(t, "2026-11-24", 10, 0)
	w.markOutbox(t)
	events := w.eventsFor(t, w.seriesID)

	r := w.keep(t, "Priya", w.seriesID)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)

	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "active" || !s.null("ends_on") || !s.null("ended_at") {
		t.Errorf("series %q ends_on %q ended_at %q, want active with no end", s.str("status"), s.str("ends_on"), s.str("ended_at"))
	}
	for _, id := range cancelled {
		x := w.expectRide(t, id, "assigned", "Ravi", time.Time{})
		if x.str("cancel_reason") != "" {
			t.Errorf("ride %s still has cancel_reason %q", x.str("local_date"), x.str("cancel_reason"))
		}
	}
	if got := idsUnder(m, "rides_restored"); !sameSet(got, cancelled) {
		t.Errorf("rides_restored %v, want %v", got, cancelled)
	}
	if got := idsUnder(m, "rides_offered"); len(got) != 0 {
		t.Errorf("rides_offered %v, want none", got)
	}
	for _, s := range w.slots(t, w.seriesID) {
		if !s.Active || s.DriverID != w.uid("Ravi") {
			t.Errorf("slot %+v, want active with Ravi", s)
		}
	}
	w.expectOutbox(t, "Ravi", 1, pushR5Keeping, "Mon/Wed/Fri", pushR5Continue)
	if got := w.eventsFor(t, w.seriesID) - events; got < 1 {
		t.Errorf("keep wrote no events row for the series")
	}
}

// R5-I6: continue I1; give Ravi a cover ride Mon 30 Nov 08:20; series.keep
// -> Mon 30 Nov 08:30 needs_driver with a one-ride offer to Suresh and
// Meena; the other rides assigned to Ravi.
func TestR5_I6_KeepAfterDriverFilledTheTime(t *testing.T) {
	w := startR5(t)
	lastAt := w.endI1(t)
	cancelled := rideIDs(w.ridesAfter(t, lastAt))
	w.setLocal(t, "2026-11-24", 10, 0)
	cover := w.coverRide(t, "Ravi", mon30, 8, 20, 9, 21)
	clash := w.rideID(t, mon30, "outbound")
	w.markOutbox(t)

	r := w.keep(t, "Priya", w.seriesID)
	expectStatus(t, r, http.StatusOK)
	m := r.Map(t)

	w.expectNeedsDriver(t, clash)
	if x := w.ride(t, clash); x.str("cancel_reason") != "" {
		t.Errorf("Mon 30 08:30 cancel_reason %q, want cleared", x.str("cancel_reason"))
	}
	o := w.expectOneRideOffer(t, clash)
	w.expectRecipients(t, o.ID, "Suresh", "Meena")
	for _, id := range cancelled {
		if id != clash {
			w.expectRide(t, id, "assigned", "Ravi", time.Time{})
		}
	}
	if got := idsUnder(m, "rides_offered"); !sameSet(got, []string{clash}) {
		t.Errorf("rides_offered %v, want [%s]", got, clash)
	}
	if got := idsUnder(m, "rides_restored"); len(got) != len(cancelled)-1 || contains(got, clash) {
		t.Errorf("rides_restored %v, want the %d others", got, len(cancelled)-1)
	}
	w.expectRide(t, cover, "assigned", "Ravi", time.Time{})

	g := w.get(t, "Priya", pathR6Ride(clash))
	expectStatus(t, g, http.StatusOK)
	if lbl := strOf(rideObjOf(t, g), "state_label"); !strings.Contains(lbl, "Finding another driver") {
		t.Errorf("Mon 30 08:30 state_label %q, want \"Finding another driver\"", lbl)
	}
	w.expectOutbox(t, "Ravi", 1, pushR5Keeping)
	w.expectOutbox(t, "Suresh", -1, pushR4OneRide)
	w.expectOutbox(t, "Meena", -1, pushR4OneRide)
}

// R5-I7: continue I2; series.keep -> 409 already_ended.
func TestR5_I7_KeepAfterItEnded(t *testing.T) {
	w := startR5(t)
	lastAt := w.endI1(t)
	w.setLocal(t, sat28, 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Fatalf("series %s, want ended", st)
	}
	w.markOutbox(t)

	r := w.keep(t, "Priya", w.seriesID)
	expectErrorWithState(t, r, http.StatusConflict, "already_ended")

	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Errorf("series %s after a refused keep", st)
	}
	for _, x := range w.ridesAfter(t, lastAt) {
		expectCancelledByEnd(t, x)
	}
	if got := w.outbox(t, "Ravi"); len(got) != 0 {
		t.Errorf("Ravi was told %q", got)
	}
}

// R5-I8: Ravi takes leave Mon 30 Nov (ride needs_driver, offer open, Suresh
// interested); Priya ends with last ride Fri 27 Nov -> offer outcome
// cancelled; Suresh's "no longer needs" push; ride cancelled.
func TestR5_I8_EndClosesOpenOffers(t *testing.T) {
	w := startR5(t)
	w.leaveAddOK(t, "Ravi", mon30, mon30)
	am, pm := w.rideID(t, mon30, "outbound"), w.rideID(t, mon30, "return")
	w.expectNeedsDriver(t, am)
	oAM := w.expectOneRideOffer(t, am)
	oPM := w.expectOneRideOffer(t, pm)
	w.markInterested(t, "Suresh", oAM.ID)
	ankitMon := w.rideOn(t, "Ankit", mon30)
	oAnkit := w.expectOneRideOffer(t, ankitMon)
	w.markOutbox(t)

	w.endI1(t)

	for _, o := range []offerRow{oAM, oPM} {
		if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "cancelled" {
			t.Errorf("offer %s: %s / %s, want closed / cancelled", o.ID, got.Status, got.Outcome)
		}
	}
	expectCancelledByEnd(t, w.ride(t, am))
	expectCancelledByEnd(t, w.ride(t, pm))
	w.expectOutbox(t, "Suresh", 1, pushR5NoLonger)
	w.expectOutbox(t, "Meena", 0, pushR5NoLonger)
	if got := w.offer(t, oAnkit.ID); got.Status != "open" {
		t.Errorf("Ankit's Mon 30 offer %s, want still open", got.Status)
	}
	w.expectNoOpenRideOffer(t, am)
	w.expectNoOpenRideOffer(t, pm)
}

// R5-I9: pause 30 Nov - 6 Dec; end with last ride Fri 27 Nov -> paused
// rides after 27 Nov cancelled; on 28 Nov series ended and the pause closed.
func TestR5_I9_EndDuringAPause(t *testing.T) {
	w := startR5(t)
	w.pauseOK(t, mon30, mon07) // back on Mon 7 Dec
	am := w.rideID(t, mon30, "outbound")
	if x := w.ride(t, am); x.str("status") != "skipped" || x.str("skip_reason") != "pause" {
		t.Fatalf("Mon 30 08:30 is %s / %q after the pause, want skipped / pause", x.str("status"), x.str("skip_reason"))
	}

	lastAt := w.endI1(t)

	after := w.ridesAfter(t, lastAt)
	if len(after) != 8 {
		t.Errorf("%d rides after 27 Nov, want 8", len(after))
	}
	for _, x := range after { // paused ones and Mon 7 Dec's
		expectCancelledByEnd(t, x)
	}

	w.setLocal(t, sat28, 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Errorf("series %s on 28 Nov, want ended", st)
	}
	ps := w.pauses(t)
	if len(ps) == 0 {
		t.Fatal("no series_pauses row")
	}
	for _, p := range ps {
		if !p.Cancelled && !p.EndedEarly {
			t.Errorf("pause %+v still open after the series ended", p)
		}
	}
	w.expectSlotsInactiveKept(t, nil)
}

// R5-I11: give the WED slots to Suresh; end now -> Ravi and Suresh both
// locked and both pushed (each once).
func TestR5_I11_DifferentDriversPerWeekday(t *testing.T) {
	w := startR5(t)
	now := w.Clock.Now()
	w.exec(t, `UPDATE series_slots SET driver_id = $2 WHERE series_id = $1 AND weekday = 3`, w.seriesID, w.uid("Suresh"))
	w.exec(t, `UPDATE rides SET driver_id = $2, version = version + 1 WHERE series_id = $1
		AND extract(isodow FROM local_date) = 3 AND pickup_at > $3`, w.seriesID, w.uid("Suresh"), now)

	w.endOK(t, "", "")

	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Errorf("series %s, want ended", st)
	}
	for _, x := range w.ridesAfter(t, now) {
		expectCancelledByEnd(t, x)
	}
	w.expectOutbox(t, "Ravi", 1, pushR5Ended)
	w.expectOutbox(t, "Suresh", 1, pushR5Ended)
	w.expectOutbox(t, "Ravi", 1, "Priya")
	w.expectOutbox(t, "Suresh", 1, "Priya")
	w.expectSlotsInactiveKept(t, map[int]string{3: "Suresh"})
}

// R5-I12: series.end on a series still finding_driver -> 409 wrong_status.
func TestR5_I12_WrongState(t *testing.T) {
	w := startR5(t)
	kid, _ := w.createSeries(t, "Kavya", priyaReq())
	if st := w.seriesStatus(t, kid); st != "finding_driver" {
		t.Fatalf("Kavya's new series %s, want finding_driver", st)
	}
	off := w.openOffer(t, kid)

	expectErrorWithState(t, w.end(t, "Kavya", kid, "", ""), http.StatusConflict, "wrong_status")
	expectErrorWithState(t, w.endPreview(t, "Kavya", kid), http.StatusConflict, "wrong_status")

	if st := w.seriesStatus(t, kid); st != "finding_driver" {
		t.Errorf("series %s after a refused end", st)
	}
	if got := w.offer(t, off.ID); got.Status != "open" {
		t.Errorf("request offer %s, want still open", got.Status)
	}
}

// R5-I13: complete two rides; mark one upi; on day 8 try to mark the other
// -> history shows one marked, one "Not marked"; the late mark 409 too_late.
func TestR5_I13_RideHistoryAndPaidMarks(t *testing.T) {
	w := startR5(t)
	r1 := w.rideID(t, mon23, "return")    // Mon 23 18:30
	r2 := w.rideID(t, wed25, "outbound")  // Wed 25 08:30
	future := w.rideID(t, fri27, "outbound")
	w.complete(t, "Ravi", r1)
	// Marks can be changed within 7 days.
	w.setLocal(t, "2026-11-24", 10, 0)
	expectStatus(t, w.markPaid(t, "Priya", r1, "cash"), http.StatusOK)
	w.complete(t, "Ravi", r2)
	w.setLocal(t, "2026-11-26", 10, 0)
	expectStatus(t, w.markPaid(t, "Priya", r1, "upi"), http.StatusOK)
	expectErrorWithState(t, w.markPaid(t, "Priya", future, "upi"), http.StatusConflict, "not_completed")

	// Day 8 after Wed 25.
	w.setLocal(t, "2026-12-03", 10, 0)
	expectErrorWithState(t, w.markPaid(t, "Priya", r2, "upi"), http.StatusConflict, "too_late")
	if x := w.ride(t, r1); x.str("rider_paid_mark") != "upi" {
		t.Errorf("Mon 23 rider_paid_mark %q, want upi", x.str("rider_paid_mark"))
	}
	if x := w.ride(t, r2); !x.null("rider_paid_mark") {
		t.Errorf("Wed 25 rider_paid_mark %q, want none", x.str("rider_paid_mark"))
	}

	h := w.get(t, "Priya", pathR5History("2026-11"))
	expectStatus(t, h, http.StatusOK)
	v := anyJSON(t, h)
	rows := listUnder(t, v, "rides")
	pos := map[string]int{}
	for i, e := range rows {
		x, _ := e.(map[string]any)
		id := strOf(x, "id")
		pos[id] = i
		switch id {
		case r1:
			if pm, _ := x["paid_mark"].(string); pm != "upi" {
				t.Errorf("history Mon 23 18:30 paid_mark %v, want upi", x["paid_mark"])
			}
			if strOf(x, "outcome") != "completed" {
				t.Errorf("history Mon 23 outcome %q, want completed", strOf(x, "outcome"))
			}
			if !strings.Contains(string(mustJSON(t, x)), "Ravi") {
				t.Errorf("history row has no driver Ravi: %v", x)
			}
		case r2:
			if x["paid_mark"] != nil {
				t.Errorf("history Wed 25 paid_mark %v, want null (Not marked)", x["paid_mark"])
			}
			if strOf(x, "outcome") != "completed" {
				t.Errorf("history Wed 25 outcome %q, want completed", strOf(x, "outcome"))
			}
		}
		if strOf(x, "status") == "cancelled" || strOf(x, "outcome") == "cancelled" {
			t.Errorf("history lists a cancelled ride: %v", x)
		}
	}
	i1, ok1 := pos[r1]
	i2, ok2 := pos[r2]
	if !ok1 || !ok2 {
		t.Fatalf("history is missing a completed ride: %s", h.Body)
	}
	if i2 > i1 {
		t.Errorf("history not newest first: Wed 25 at %d, Mon 23 at %d", i2, i1)
	}
	fare := num(t, w.ride(t, r1)["fare_snapshot"], "fare_snapshot")
	if got, ok := findKey(v, "paid_amount"); !ok || num(t, got, "paid_amount") != fare {
		t.Errorf("summary paid_amount %v, want %v", got, fare)
	}
	if got, ok := findKey(v, "not_marked"); !ok || num(t, got, "not_marked") < 1 {
		t.Errorf("summary not_marked %v, want at least 1", got)
	}
}

// R5-I14: change to cash -> series.usual_payment = cash; Ravi's next
// rides.schedule shows cash.
func TestR5_I14_UsualPayment(t *testing.T) {
	w := startR5(t)
	r := w.post(t, "Priya", pathR5UsualPayment(w.seriesID), map[string]any{"usual_payment": "cash"})
	expectStatus(t, r, http.StatusOK)
	if v, _ := findKey(anyJSON(t, r), "usual_payment"); v != "cash" {
		t.Errorf("response usual_payment %v, want cash", v)
	}
	if got := w.series(t, w.seriesID).UsualPayment; got != "cash" {
		t.Errorf("series.usual_payment %q, want cash", got)
	}
	if got := w.series(t, w.ankitSeries).UsualPayment; got != "upi" {
		t.Errorf("Ankit's usual_payment %q, want upi", got)
	}
	ride := w.rideID(t, wed25, "outbound")
	s := w.get(t, "Ravi", pathDrvRunFrom(wed25, 1))
	expectStatus(t, s, http.StatusOK)
	o := findObj(anyJSON(t, s), ride)
	if o == nil {
		t.Fatalf("Ravi's run for 25 Nov has no Priya ride: %s", s.Body)
	}
	if got := strOf(o, "usual_payment"); got != "cash" {
		t.Errorf("Ravi's ride card usual_payment %q, want cash", got)
	}
}

// R5-I15: another rider calls series.end on S-17 -> 403.
func TestR5_I15_Ownership(t *testing.T) {
	w := startR5(t)
	last, _ := w.lastRide(t)
	r := w.end(t, "Ankit", w.seriesID, last, "")
	expectStatus(t, r, http.StatusForbidden)
	expectStatus(t, w.end(t, "Ankit", w.seriesID, "", ""), http.StatusForbidden)
	s := w.seriesJSON(t, w.seriesID)
	if s.str("status") != "active" || !s.null("ends_on") {
		t.Errorf("series %q ends_on %q after another rider's end", s.str("status"), s.str("ends_on"))
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND status = 'cancelled'`, w.seriesID); n != 0 {
		t.Errorf("%d rides cancelled", n)
	}
	if got := w.outbox(t, "Ravi"); len(got) != 0 {
		t.Errorf("Ravi was told %q", got)
	}
}

// R5-I16: auth.sign_out; then trigger a ride push to Priya -> device token
// removed; the outbox row is recorded as "no device".
func TestR5_I16_SignOut(t *testing.T) {
	w := startR5(t)
	const tok = "fcm-priya-r5"
	expectStatus(t, w.as(t, "Priya").Do(t, http.MethodPut, pathR5Devices, map[string]any{"fcm_token": tok, "platform": "android"}),
		http.StatusNoContent, http.StatusOK)
	if n := w.count(t, `SELECT count(*) FROM devices WHERE fcm_token = $1 AND user_id = $2`, tok, w.uid("Priya")); n != 1 {
		t.Fatalf("device not registered")
	}

	expectStatus(t, w.post(t, "Priya", pathR5SignOut, map[string]any{"fcm_token": tok}), http.StatusNoContent)
	if n := w.count(t, `SELECT count(*) FROM devices WHERE user_id = $1`, w.uid("Priya")); n != 0 {
		t.Errorf("Priya still has %d devices after signing out", n)
	}

	// A ride push: Ravi sets off for tonight's 18:30.
	ride := w.rideID(t, mon23, "return")
	w.markOutbox(t)
	w.setLocal(t, mon23, 17, 50)
	w.drvOK(t, "Ravi", ride, actOnMyWay, nil)
	w.Sweep(t)

	var js string
	w.one(t, `SELECT row_to_json(o)::text FROM notification_outbox o WHERE user_id = $1 AND seq > $2
		AND payload::text ILIKE '%on his way%' ORDER BY seq LIMIT 1`, []any{w.uid("Priya"), w.since}, &js)
	m := r2Ride{}
	if err := json.Unmarshal([]byte(js), &m); err != nil {
		t.Fatal(err)
	}
	if m.null("sent_at") {
		t.Errorf("outbox row not processed: %s", js)
	}
	if got := m.str("outcome"); got != "no_device" {
		t.Errorf("outbox outcome %q, want no_device: %s", got, js)
	}
	// Rides are unaffected.
	if x := w.ride(t, w.rideID(t, "2026-11-25", "outbound")); x.str("status") != "assigned" {
		t.Errorf("Wed 25 ride %s after sign-out, want assigned", x.str("status"))
	}
}
