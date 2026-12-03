package integration

// R5 edge cases (spec Edge cases table, cutoff boundaries, errors,
// ownership, account and history). Contract: r5_helpers_test.go.

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

// series.end.preview lists every future ride past the cutoff that is
// assigned or needs_driver (never a skipped one), in pickup order, with
// what each choice cancels; it changes nothing.
func TestR5_EndPreview_ListsValidChoices(t *testing.T) {
	w := startR5(t)
	skipped := w.rideID(t, wed25, "outbound")
	w.skipOK(t, skipped)
	now := w.Clock.Now()

	r := w.endPreview(t, "Priya", w.seriesID)
	expectStatus(t, r, http.StatusOK)
	v := anyJSON(t, r)

	var want []string
	for _, x := range w.ridesAfter(t, now.Add(time.Hour)) {
		if st := x.str("status"); st == "assigned" || st == "needs_driver" {
			want = append(want, x.str("id"))
		}
	}
	choices := listUnder(t, v, "choices")
	var got []string
	byID := map[string]map[string]any{}
	for _, e := range choices {
		c, _ := e.(map[string]any)
		got = append(got, strOf(c, "ride_id"))
		byID[strOf(c, "ride_id")] = c
	}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Errorf("choices %v, want %v (pickup order)", got, want)
	}
	if len(got) > 0 && got[0] != w.rideID(t, mon23, "return") {
		t.Errorf("first choice %s, want tonight's 18:30", got[0])
	}
	if contains(got, skipped) {
		t.Errorf("a skipped ride is offered as last ride")
	}

	last, lastAt := w.lastRide(t)
	c := byID[last]
	if c == nil {
		t.Fatalf("Fri 27 18:30 is not a choice")
	}
	if cancels := idsUnder(c, "cancels"); !sameSet(cancels, rideIDs(w.ridesAfter(t, lastAt))) {
		t.Errorf("Fri 27 18:30 cancels %v, want the 8 rides after it", cancels)
	}
	nowOpt, _ := findKey(v, "now")
	nm, _ := nowOpt.(map[string]any)
	var future []string
	for _, x := range w.ridesAfter(t, now) {
		if x.str("id") != skipped {
			future = append(future, x.str("id"))
		}
	}
	if cancels := idsUnder(nm, "cancels"); !sameSet(cancels, future) {
		t.Errorf("End now cancels %v, want every future ride except the rider-skipped one (%d)", cancels, len(future))
	}

	if s := w.seriesJSON(t, w.seriesID); !s.null("ends_on") || s.str("status") != "active" {
		t.Errorf("preview changed the series: %v", s)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND status = 'cancelled'`, w.seriesID); n != 0 {
		t.Errorf("preview cancelled %d rides", n)
	}
}

// Step 3: skipped rides stay skipped (rider skips are not cancelled).
func TestR5_End_RiderSkippedRidesStaySkipped(t *testing.T) {
	w := startR5(t)
	sk := w.rideID(t, wed02, "outbound")
	w.skipOK(t, sk)
	lastAt := w.endI1(t)
	for _, x := range w.ridesAfter(t, lastAt) {
		if x.str("id") == sk {
			if x.str("status") != "skipped" || x.str("skip_reason") != "rider" || x.str("cancel_reason") != "" {
				t.Errorf("rider-skipped Wed 2 Dec is %s / %q / %q, want skipped / rider", x.str("status"),
					x.str("skip_reason"), x.str("cancel_reason"))
			}
			continue
		}
		expectCancelledByEnd(t, x)
	}
}

// Cutoff boundary: at exactly 60 minutes before the chosen last ride the
// end is refused; at 61 minutes it is accepted.
func TestR5_End_CutoffBoundary(t *testing.T) {
	w := startR5(t)
	am := w.rideID(t, mon30, "outbound")
	w.setLocal(t, mon30, 7, 30)
	expectErrorWithState(t, w.end(t, "Priya", w.seriesID, am, ""), http.StatusConflict, "too_close_to_pickup")
	if s := w.seriesJSON(t, w.seriesID); !s.null("ends_on") {
		t.Fatalf("ends_on %q after a refused end", s.str("ends_on"))
	}

	w.setLocal(t, mon30, 7, 29)
	w.endOK(t, am, "")
	if s := w.seriesJSON(t, w.seriesID); s.str("ends_on") != mon30 || s.str("status") != "active" {
		t.Errorf("series %q ends_on %q, want active / %s", s.str("status"), s.str("ends_on"), mon30)
	}
	if x := w.ride(t, am); x.str("status") != "assigned" {
		t.Errorf("the last ride is %s, want assigned", x.str("status"))
	}
	after := w.ridesAfter(t, r3Local(mon30, 8, 30))
	if len(after) != 7 {
		t.Errorf("%d rides after Mon 30 08:30, want 7", len(after))
	}
	for _, x := range after {
		expectCancelledByEnd(t, x)
	}
}

// 422 not_a_future_ride: a past ride, a skipped ride, another series' ride.
// SPEC-AMBIGUITY: a ride whose pickup has passed is "not a future ride"
// (422), not too_close_to_pickup; another series' ride is 422 too (not 403).
func TestR5_End_NotAFutureRide(t *testing.T) {
	w := startR5(t)
	sk := w.rideID(t, wed25, "outbound")
	w.skipOK(t, sk)
	for name, id := range map[string]string{
		"past":    w.rideID(t, mon23, "outbound"),
		"skipped": sk,
		"ankit":   w.rideOn(t, "Ankit", wed25),
	} {
		r := w.end(t, "Priya", w.seriesID, id, "")
		if r.Status != http.StatusUnprocessableEntity {
			t.Errorf("%s: status %d, want 422: %s", name, r.Status, r.Body)
			continue
		}
		expectError(t, r, http.StatusUnprocessableEntity, "not_a_future_ride")
	}
	if s := w.seriesJSON(t, w.seriesID); !s.null("ends_on") || s.str("status") != "active" {
		t.Errorf("series changed: %q / %q", s.str("status"), s.str("ends_on"))
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE status = 'cancelled'`); n != 0 {
		t.Errorf("%d rides cancelled", n)
	}
}

// End now while a ride is on the way: that ride is kept (and can be
// finished), every later ride is cancelled, the series ends at once.
func TestR5_End_WhileRideOnTheWay(t *testing.T) {
	w := startR5(t)
	am := w.rideID(t, mon30, "outbound")
	w.setLocal(t, mon30, 7, 45)
	w.drvOK(t, "Ravi", am, actOnMyWay, nil)
	w.setLocal(t, mon30, 7, 46)

	w.endOK(t, "", "")

	if x := w.ride(t, am); x.str("status") != "on_the_way" || x.str("cancel_reason") != "" {
		t.Errorf("on-the-way ride is %s / %q, want kept on_the_way", x.str("status"), x.str("cancel_reason"))
	}
	for _, x := range w.ridesAfter(t, r3Local(mon30, 8, 30)) {
		expectCancelledByEnd(t, x)
	}
	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Errorf("series %s, want ended", st)
	}
	w.setLocal(t, mon30, 8, 29)
	w.drvOK(t, "Ravi", am, actArrived, nil)
	w.setLocal(t, mon30, 8, 31)
	w.drvOK(t, "Ravi", am, actStart, nil)
	w.setLocal(t, mon30, 9, 22)
	w.drvOK(t, "Ravi", am, actEnd, nil)
	if x := w.ride(t, am); x.str("status") != "completed" {
		t.Errorf("kept ride %s after end, want completed", x.str("status"))
	}
}

// Edge: the driver taps On my way for a ride that was just cancelled -> 409
// and the ride is gone from Today.
// SPEC-AMBIGUITY: End now cancels a ride less than 1 hour away (R5-I10
// relies on it); the 1-hour cutoff applies to the chosen last ride only.
func TestR5_OnMyWayAfterEndNow(t *testing.T) {
	w := startR5(t)
	am := w.rideID(t, mon30, "outbound")
	w.setLocal(t, mon30, 7, 31)
	w.endOK(t, "", "")
	expectCancelledByEnd(t, w.ride(t, am))

	r := w.drv(t, "Ravi", am, actOnMyWay, nil)
	expectStatus(t, r, http.StatusConflict)
	if x := w.ride(t, am); x.str("status") != "cancelled" || !x.null("on_the_way_at") {
		t.Errorf("ride %s on_the_way_at %q, want cancelled and never on the way", x.str("status"), x.str("on_the_way_at"))
	}
	s := w.get(t, "Ravi", pathDrvRunFrom(mon30, 1))
	expectStatus(t, s, http.StatusOK)
	if findObj(anyJSON(t, s), am) != nil {
		t.Errorf("the cancelled ride is still on Ravi's Today: %s", s.Body)
	}
}

// Ending during a running pause: allowed; the pause ends with the series;
// paused rides become cancelled; the rider's own skips stay skipped.
func TestR5_End_DuringRunningPause(t *testing.T) {
	w := startR5(t)
	w.pauseOK(t, wed25, mon30) // paused Wed 25 and Fri 27
	sk := w.rideID(t, wed02, "outbound")
	w.skipOK(t, sk)
	w.setLocal(t, wed25, 0, 1)
	w.Sweep(t)
	if st := w.seriesStatus(t, w.seriesID); st != "paused" {
		t.Fatalf("series %s on Wed 25, want paused", st)
	}
	w.setLocal(t, wed25, 10, 0)
	now := w.Clock.Now()
	pastPaused := w.rideID(t, wed25, "outbound")
	w.markOutbox(t)

	w.endOK(t, "", "something_else")

	if st := w.seriesStatus(t, w.seriesID); st != "ended" {
		t.Errorf("series %s, want ended", st)
	}
	for _, x := range w.ridesAfter(t, now) {
		if x.str("id") == sk {
			if x.str("status") != "skipped" || x.str("skip_reason") != "rider" {
				t.Errorf("rider skip is %s / %q, want skipped / rider", x.str("status"), x.str("skip_reason"))
			}
			continue
		}
		expectCancelledByEnd(t, x) // paused Wed 25 18:30, Fri 27, and Mon 30 on
	}
	if x := w.ride(t, pastPaused); x.str("status") != "skipped" {
		t.Errorf("this morning's paused ride is %s, want skipped (past)", x.str("status"))
	}
	for _, p := range w.pauses(t) {
		if !p.Cancelled && !p.EndedEarly {
			t.Errorf("pause %+v still open after the series ended", p)
		}
	}
	w.expectSlotsInactiveKept(t, nil)
	w.expectOutbox(t, "Ravi", 1, pushR5Ended)
}

// HLD: ending closes the series' open slot offer too; interested drivers are told.
// SPEC-AMBIGUITY: the spec's copy is for one-ride offers; slot offers use
// the same "The rider no longer needs this ride." here.
func TestR5_End_ClosesOpenSlotOffer(t *testing.T) {
	w := startR5(t)
	slot := w.slotID(t, 3, "outbound")
	expectStatus(t, w.post(t, "Ravi", pathD4SlotRelease(slot), nil), http.StatusOK)
	o := w.openSlotOffer(t, slot)
	w.markInterested(t, "Suresh", o.ID)
	now := w.Clock.Now()
	w.markOutbox(t)

	w.endOK(t, "", "")

	if got := w.offer(t, o.ID); got.Status != "closed" || got.Outcome != "cancelled" {
		t.Errorf("slot offer %s / %s, want closed / cancelled", got.Status, got.Outcome)
	}
	w.expectOutbox(t, "Suresh", 1, pushR5NoLonger)
	for _, x := range w.ridesAfter(t, now) {
		expectCancelledByEnd(t, x)
	}
	if n := w.count(t, `SELECT count(*) FROM offers WHERE series_id = $1 AND status IN ('open', 'closing')`, w.seriesID); n != 0 {
		t.Errorf("%d offers of the series still open", n)
	}
	if n := w.count(t, `SELECT count(*) FROM offers o JOIN rides r ON r.id = o.ride_id
		WHERE r.series_id = $1 AND o.status IN ('open', 'closing')`, w.seriesID); n != 0 {
		t.Errorf("%d one-ride offers of the series still open", n)
	}
	w.expectOutbox(t, "Ravi", 1, pushR5Ended)
}

// A cover driver holding a later ride is told "{rider} has ended their
// commute. Your {day} ride is cancelled."; the next round's offer closes.
func TestR5_End_CoverDriverHoldingLaterRide(t *testing.T) {
	w := startR5(t)
	w.leaveAddOK(t, "Ravi", mon30, mon30)
	am, pm := w.rideID(t, mon30, "outbound"), w.rideID(t, mon30, "return")
	w.markInterested(t, "Suresh", w.expectOneRideOffer(t, am).ID)
	w.closeRide(t)
	w.expectAssigned(t, am, "Suresh", true)
	w.markOutbox(t)

	w.endI1(t)

	expectCancelledByEnd(t, w.ride(t, am))
	expectCancelledByEnd(t, w.ride(t, pm))
	w.expectOutbox(t, "Suresh", 1, pushR5Ended, pushR5RideCancel)
	w.expectOutbox(t, "Suresh", 1, "Mon")
	w.expectOutbox(t, "Ravi", 1, pushR5LastRide)
	w.expectNoOpenRideOffer(t, pm)
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date > $2::date AND status = 'assigned'`,
		w.seriesID, fri27); n != 0 {
		t.Errorf("%d rides still assigned after the end", n)
	}
}

// series.keep with no end scheduled -> 409 no_end_scheduled.
func TestR5_Keep_NoEndScheduled(t *testing.T) {
	w := startR5(t)
	expectErrorWithState(t, w.keep(t, "Priya", w.seriesID), http.StatusConflict, "no_end_scheduled")
	if got := w.outbox(t, "Ravi"); len(got) != 0 {
		t.Errorf("Ravi was told %q", got)
	}
}

// "Keep my commute" is offered until the last ride starts.
// SPEC-AMBIGUITY: once the last ride is picked up, keep is 409 already_ended.
func TestR5_Keep_AfterLastRideStarted(t *testing.T) {
	w := startR5(t)
	last, lastAt := w.lastRide(t)
	w.endOK(t, last, "")
	w.Clock.Set(lastAt.Add(-20 * time.Minute))
	w.drvOK(t, "Ravi", last, actOnMyWay, nil)
	w.Clock.Set(lastAt.Add(-time.Minute))
	w.drvOK(t, "Ravi", last, actArrived, nil)
	w.Clock.Set(lastAt.Add(time.Minute))
	w.drvOK(t, "Ravi", last, actStart, nil)

	expectErrorWithState(t, w.keep(t, "Priya", w.seriesID), http.StatusConflict, "already_ended")
	if s := w.seriesJSON(t, w.seriesID); s.str("ends_on") != fri27 {
		t.Errorf("ends_on %q after a refused keep, want %s", s.str("ends_on"), fri27)
	}
	for _, x := range w.ridesAfter(t, lastAt) {
		expectCancelledByEnd(t, x)
	}
}

// A no_driver_found series can be ended (no rides, no drivers to tell).
func TestR5_End_NoDriverFound(t *testing.T) {
	w := startR5(t)
	kid, _ := w.createSeries(t, "Kavya", priyaReq())
	for i := 0; i < 3; i++ {
		w.closeWindow(t)
	}
	if st := w.seriesStatus(t, kid); st != "no_driver_found" {
		t.Fatalf("Kavya's series %s, want no_driver_found", st)
	}
	r := w.end(t, "Kavya", kid, "", "")
	expectStatus(t, r, http.StatusOK)
	s := w.seriesJSON(t, kid)
	if s.str("status") != "ended" || s.null("ended_at") {
		t.Errorf("series %q ended_at %q, want ended", s.str("status"), s.str("ended_at"))
	}
}

// Ending an ended series -> 409 wrong_status.
func TestR5_End_AlreadyEnded(t *testing.T) {
	w := startR5(t)
	w.endOK(t, "", "")
	w.markOutbox(t)
	expectErrorWithState(t, w.end(t, "Priya", w.seriesID, "", ""), http.StatusConflict, "wrong_status")
	expectErrorWithState(t, w.endPreview(t, "Priya", w.seriesID), http.StatusConflict, "wrong_status")
	if got := w.outbox(t, "Ravi"); len(got) != 0 {
		t.Errorf("Ravi was told again: %q", got)
	}
}

// series.set_usual_payment: 422 for an unknown method, 409 ended.
func TestR5_UsualPayment_Errors(t *testing.T) {
	w := startR5(t)
	expectError(t, w.post(t, "Priya", pathR5UsualPayment(w.seriesID), map[string]any{"usual_payment": "card"}),
		http.StatusUnprocessableEntity, "bad_payment_method")
	w.endOK(t, "", "")
	expectErrorWithState(t, w.post(t, "Priya", pathR5UsualPayment(w.seriesID), map[string]any{"usual_payment": "cash"}),
		http.StatusConflict, "ended")
	if got := w.series(t, w.seriesID).UsualPayment; got != "upi" {
		t.Errorf("usual_payment %q, want upi", got)
	}
}

// Ownership on every R5 endpoint: another rider 403; a driver 403.
func TestR5_Ownership_EveryEndpoint(t *testing.T) {
	w := startR5(t)
	ride := w.rideID(t, mon23, "return")
	w.complete(t, "Ravi", ride)
	last, _ := w.lastRide(t)
	calls := map[string]func(who string) int{
		"end.preview": func(who string) int { return w.endPreview(t, who, w.seriesID).Status },
		"end":         func(who string) int { return w.end(t, who, w.seriesID, last, "").Status },
		"keep":        func(who string) int { return w.keep(t, who, w.seriesID).Status },
		"usual_payment": func(who string) int {
			return w.post(t, who, pathR5UsualPayment(w.seriesID), map[string]any{"usual_payment": "cash"}).Status
		},
		"rider_paid": func(who string) int { return w.markPaid(t, who, ride, "upi").Status },
	}
	for name, call := range calls {
		for _, who := range []string{"Ankit", "Ravi"} {
			if got := call(who); got != http.StatusForbidden {
				t.Errorf("%s as %s: %d, want 403", name, who, got)
			}
		}
	}
	if s := w.seriesJSON(t, w.seriesID); s.str("status") != "active" || !s.null("ends_on") || s.str("usual_payment") != "upi" {
		t.Errorf("series changed by others: %v", s)
	}
	if x := w.ride(t, ride); !x.null("rider_paid_mark") {
		t.Errorf("Priya's ride marked paid by someone else")
	}
	h := w.get(t, "Ankit", pathR5History("2026-11"))
	expectStatus(t, h, http.StatusOK)
	if findObj(anyJSON(t, h), ride) != nil {
		t.Errorf("Ankit's history lists Priya's ride")
	}
	expectStatus(t, w.get(t, "Ravi", pathR5Account), http.StatusForbidden)
}

// R5.1: name, phone, one card per series newest first with status chips;
// ended series under "Past" for 30 days.
func TestR5_Account_CardsAndPast(t *testing.T) {
	w := startR5(t)
	req := priyaReq()
	req.Slots = slotsAt("10:00", 6) // a Saturday class
	nid, _ := w.createSeries(t, "Priya", req)

	account := func() map[string]any {
		r := w.get(t, "Priya", pathR5Account)
		expectStatus(t, r, http.StatusOK)
		return r.Map(t)
	}
	chip := func(c map[string]any) string { return strOf(c, "chip") }

	m := account()
	if strOf(m, "name") != "Priya Sharma" {
		t.Errorf("name %q, want Priya Sharma", strOf(m, "name"))
	}
	var phone string
	w.one(t, `SELECT phone FROM users WHERE id = $1`, []any{w.uid("Priya")}, &phone)
	if strOf(m, "phone") != phone {
		t.Errorf("phone %q, want %q", strOf(m, "phone"), phone)
	}
	cards := cardsUnder(t, m, "series")
	if len(cards) != 2 || strOf(cards[0], "id") != nid || strOf(cards[1], "id") != w.seriesID {
		t.Fatalf("series cards %v, want [new, S-17] (newest first)", cards)
	}
	if c := cards[1]; !strings.Contains(chip(c), "Active") || strOf(c, "vehicle_type") != "auto" ||
		!strings.Contains(string(mustJSON(t, c)), "Ravi") {
		t.Errorf("S-17 card %v, want Active, auto, paid to Ravi", c)
	}
	if !strings.Contains(chip(cards[0]), "Finding your driver") {
		t.Errorf("new series chip %q, want \"Finding your driver\"", chip(cards[0]))
	}
	if _, ok := findKey(m["month"], "not_marked"); !ok {
		t.Errorf("account has no month.not_marked: %v", m["month"])
	}
	if _, ok := findKey(m["month"], "rides"); !ok {
		t.Errorf("account has no month.rides: %v", m["month"])
	}

	w.endI1(t)
	if c := cardByID(cardsUnder(t, account(), "series"), w.seriesID); c == nil || !strings.Contains(chip(c), "Ends") ||
		!strings.Contains(chip(c), "Fri 27 Nov") {
		t.Errorf("S-17 card %v, want chip \"Ends Fri 27 Nov\"", c)
	}
	expectStatus(t, w.keep(t, "Priya", w.seriesID), http.StatusOK)
	if c := cardByID(cardsUnder(t, account(), "series"), w.seriesID); c == nil || !strings.Contains(chip(c), "Active") {
		t.Errorf("S-17 card after keep %v, want Active", c)
	}

	w.endOK(t, "", "")
	m = account()
	if cardByID(cardsUnder(t, m, "series"), w.seriesID) != nil {
		t.Errorf("ended series still under \"series\"")
	}
	if c := cardByID(cardsUnder(t, m, "past"), w.seriesID); c == nil || !strings.Contains(chip(c), "Ended") ||
		!strings.Contains(chip(c), "23 Nov") {
		t.Errorf("past card %v, want \"Ended 23 Nov\"", c)
	}

	w.setLocal(t, "2026-12-24", 10, 0) // 31 days later; sessions may have lapsed
	r := w.SignIn(t, "Priya").Do(t, http.MethodGet, pathR5Account, nil)
	expectStatus(t, r, http.StatusOK)
	if cardByID(cardsUnder(t, r.Map(t), "past"), w.seriesID) != nil {
		t.Errorf("series ended 31 days ago still under Past")
	}
}

// rides.history: this month and the 5 before; older or malformed -> 422 bad_month.
func TestR5_History_BadMonth(t *testing.T) {
	w := startR5(t)
	w.setLocal(t, "2026-12-03", 10, 0)
	for _, ok := range []string{"2026-12", "2026-07"} {
		expectStatus(t, w.get(t, "Priya", pathR5History(ok)), http.StatusOK)
	}
	for _, bad := range []string{"2026-06", "2026-13", "nov"} {
		expectError(t, w.get(t, "Priya", pathR5History(bad)), http.StatusUnprocessableEntity, "bad_month")
	}
}

// auth.sign_out removes only the caller's device.
// SPEC-AMBIGUITY: the device is named by its fcm_token in the body.
func TestR5_SignOut_OnlyOwnDevice(t *testing.T) {
	w := startR5(t)
	expectStatus(t, w.as(t, "Ravi").Do(t, http.MethodPut, pathR5Devices, map[string]any{"fcm_token": "fcm-ravi", "platform": "android"}),
		http.StatusNoContent, http.StatusOK)
	expectStatus(t, w.post(t, "Priya", pathR5SignOut, map[string]any{"fcm_token": "fcm-ravi"}), http.StatusNoContent)
	if n := w.count(t, `SELECT count(*) FROM devices WHERE fcm_token = 'fcm-ravi' AND user_id = $1`, w.uid("Ravi")); n != 1 {
		t.Errorf("Priya's sign-out removed Ravi's device")
	}
}
