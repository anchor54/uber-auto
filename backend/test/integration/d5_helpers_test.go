package integration

// Helpers for the D5 "Subscription Renewal" integration tests (d5_*_test.go).
//
// ============================================================================
// CONTRACT FOR THE IMPLEMENTER (paths and JSON chosen by the D5 test writer)
// ============================================================================
//
// Paths (the spec names operations only; D1's paths are extended):
//   subscription.get        GET  /v1/driver/plan            (D1 plans.get, extended)
//   driver.claim_payment    POST /v1/driver/payments        {"period_start":"2026-12-01"}
//   earnings.month          GET  /v1/driver/earnings?month=2026-12
//   ride.driver_paid        POST /v1/driver/rides/{id}/payment {"mark":"upi"|"cash"|"not_paid"} (R2/D3)
//   admin.confirm_payment   POST /v1/admin/payments/{id}/confirm
//   admin.reject_payment    POST /v1/admin/payments/{id}/reject {"reason"}
//   driver.get              GET  /v1/driver   ("status": "paused" while paused, "eligible")
//   offers.list             GET  /v1/offers   (403 not_eligible unless live and paid)
//   Sweeper tasks run inside RunOnce (env.Sweep / env.Sweeper.RunOnce).
//
// GET /v1/driver/plan for a live or paused driver (top-level keys):
//   { "plan": {...}, "monthly_price": 1199,
//     "state": "paid" | "due" | "claimed" | "paused",
//     "subscription_until": "2026-11-30",
//     "due_date": "2026-12-01",       // first day after subscription_until
//     "grace_end": "2026-12-04",      // due_date + 3 days (pay by 23:59 that day)
//     "hold_until": null | "2026-12-11",
//     "latest_claim": <payment> | null, ... D1's keys stay }
//   state: "paused" while drivers.status = paused; else "claimed" while a claim
//   for the due month (or the next month) waits; else "due" from 3 days before
//   due_date (the 28th for a December due date) on; else "paid".
//
// POST /v1/driver/payments for a renewal: 201 the payment (claimed), amount =
//   the full monthly price (1199 for auto), period_end = the month's last day.
//   Live AND paused drivers may claim. 409 already_claimed (state = that
//   payment) for a second claimed-or-confirmed claim of the month; 409 not_due
//   more than 4 days before the month starts (December: from 27 Nov 00:00;
//   January: from 28 Dec 00:00); 409 wrong_status for other driver statuses.
//   Admin push "Ravi Kumar says they've paid ₹1199".
//
// GET /v1/driver/earnings?month=YYYY-MM (top-level keys):
//   { "month": "2026-12", "total": <upi+cash amount>, "upi": <amount>,
//     "cash": <amount>, "commission": 0, "not_paid": <amount>,
//     "not_paid_count": <rides>, "unpaid_rides": [ <ride> ... ],
//     "regular_riders": [ { "rider_id", "name", "fare", ... } ] }
//   Completed rides of the month (local date) of this driver, by
//   driver_paid_mark; no mark counts as not paid. 422 bad_month.
//
// Seed testkit.WithSeed("d5") (after seed.Config):
//   - admin "Admin"; riders Priya, Ankit, Kavya (Kavya has no series);
//   - auto drivers ONLY Ravi, Suresh, Meena (no Anil; a bike driver is fine):
//     Ravi live, subscription_until 2026-11-30, no day off; Suresh and Meena
//     live, subscription_until 2026-12-31 WITH a confirmed subscription_payments
//     row for 2026-12-01..2026-12-31 (so reminders skip them), no series, no
//     day off;
//   - Priya's active series Koramangala -> Whitefield Mon/Wed/Fri 08:30 and
//     Ankit's Whitefield -> Indiranagar weekdays 09:50, Ravi on every slot
//     (as seed.R2);
//   - no December payment for Ravi.
//   startD5 sets the clock to Fri 27 Nov 2026 09:00 IST and runs one sweep,
//   which generates rides to 11 Dec (14 days ahead).
//
// DB: drivers.paused_at (timestamptz), drivers.hold_until (date);
// subscription_reminders(driver_id, period_start, kind 'before_due'|'due'|
// 'last_day'); events with entity_id = driver user id and
// data.new_status = 'paused' / 'live' on each status change. Pushes are read
// from notification_outbox (sent or not), payload {"title","body","data"}.
//
// Push copy (₹ amounts without a thousands separator, dates "5 Dec"):
//   28th  "Your December fee of ₹1199 is due on 1 Dec…"
//   1st   "Your December fee of ₹1199 is due. Pay by … 4 Dec … to keep getting requests."
//   3rd   "1 day left to pay your December fee."
//   pause driver "Your account is paused. Your riders are held for you until … 11 Dec …"
//   pause rider  "Ravi isn't available from … 5 Dec …. We're finding you drivers for your rides."
//   release rider "We're finding you a new regular driver for Mon, Wed and Fri."
//                 (weekdays as short names joined with ", " and " and ")
//   release driver "Your riders have been offered to other drivers."
//   confirm  "Payment received. You're paid till 31 Dec." / reactivation
//            "Your account is active again."
//   reject   "We couldn't find your payment. Open the app to try again."
//
// Assumptions marked SPEC-AMBIGUITY in the tests:
//   - one-ride offers for rides in the hold use the R4 rules (5 min, 3 rounds,
//     recipients live+paid auto drivers not on leave/day off);
//   - the release's slot offers do NOT exclude the paused driver
//     (exclude_driver_id null): "he finds new riders on Requests like anyone".
// ============================================================================

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// ---------------------------------------------------------------- paths ----

const (
	pathD5Plan     = "/v1/driver/plan"
	pathD5Payments = "/v1/driver/payments"
	pathD5Driver   = "/v1/driver"
)

func pathD5Earnings(month string) string { return "/v1/driver/earnings?month=" + month }

// ---------------------------------------------------------------- copy -----

const (
	pushD5BeforeDue    = "Your December fee of ₹1199 is due on 1 Dec"
	pushD5Due          = "Your December fee of ₹1199 is due. Pay by "
	pushD5DueTail      = "to keep getting requests."
	pushD5LastDay      = "1 day left to pay your December fee."
	pushD5Paused       = "Your account is paused. Your riders are held for you until "
	pushD5RiderAway    = "Ravi isn't available from "
	pushD5RiderAwayEnd = "We're finding you drivers for your rides."
	pushD5NewRegular   = "We're finding you a new regular driver for "
	pushD5Offered      = "Your riders have been offered to other drivers."
	pushD5Received     = "Payment received. You're paid till "
	pushD5ActiveAgain  = "Your account is active again."
	pushD5Rejected     = "We couldn't find your payment. Open the app to try again."
	pushD5AdminClaim   = "Ravi Kumar says they've paid ₹1199"
	d5Price            = 1199.0
)

// Weekday lists in the release push.
const (
	d5PriyaDays = "Mon, Wed and Fri"
	d5AnkitDays = "Mon, Tue, Wed, Thu and Fri"
)

var d5HSR = place{Lat: 12.9121, Lng: 77.6446, Label: "HSR Layout"}

// ---------------------------------------------------------------- time -----

func d5Nov(day, hh, mm int) time.Time { return time.Date(2026, 11, day, hh, mm, 0, 0, ist) }
func d5Dec(day, hh, mm int) time.Time { return time.Date(2026, 12, day, hh, mm, 0, 0, ist) }
func d5Date(day int) string            { return fmt.Sprintf("2026-12-%02d", day) }
func d5Feb(day, hh, mm int) time.Time  { return time.Date(2027, 2, day, hh, mm, 0, 0, ist) }

// ---------------------------------------------------------------- world ----

type d5world struct {
	*r4world
	since int64 // notification_outbox seq mark
}

// startD5 starts the "d5" seed, sets the clock to Fri 27 Nov 09:00 IST, runs
// one sweep (rides to 11 Dec) and marks the outbox.
func startD5(t *testing.T, opts ...testkit.Option) *d5world {
	t.Helper()
	w2 := &r2world{start(t, append([]testkit.Option{testkit.WithSeed("d5")}, opts...)...)}
	w := &d5world{r4world: &r4world{r3world: &r3world{r2world: w2}}}
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Priya")}, &w.seriesID)
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Ankit")}, &w.ankitSeries)
	if n := w.count(t, `SELECT count(*) FROM series WHERE rider_id = $1`, w.uid("Kavya")); n != 0 {
		t.Fatalf("seed d5: Kavya has %d series, want none", n)
	}
	var autos []string
	rows, err := w.DB.Query(ctx(), `SELECT name FROM drivers WHERE vehicle_type::text = 'auto' ORDER BY name`)
	if err != nil {
		t.Fatal(err)
	}
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			t.Fatal(err)
		}
		autos = append(autos, strings.Fields(n)[0])
	}
	rows.Close()
	if strings.Join(autos, ",") != "Meena,Ravi,Suresh" {
		t.Fatalf("seed d5: auto drivers %v, want exactly Meena, Ravi, Suresh", autos)
	}
	if d := w.driverRow(t, "Ravi"); d.Status != "live" || d.SubUntil != "2026-11-30" {
		t.Fatalf("seed d5: Ravi %+v, want live and paid to 2026-11-30", d)
	}
	for _, n := range []string{"Suresh", "Meena"} {
		if d := w.driverRow(t, n); d.Status != "live" || d.SubUntil != "2026-12-31" {
			t.Fatalf("seed d5: %s %+v, want live and paid to 2026-12-31", n, d)
		}
	}
	for _, s := range w.ravisSlots(t) {
		if w.slotDriver(t, s) != w.uid("Ravi") {
			t.Fatalf("seed d5: slot %s is not Ravi's", s)
		}
	}
	if n := len(w.ravisSlots(t)); n != 8 {
		t.Fatalf("seed d5: %d slots on Priya's and Ankit's series, want 8 (3 + 5)", n)
	}
	w.Clock.Set(d5Nov(27, 9, 0))
	w.Sweep(t)
	r := w.ride(t, w.rideOn(t, "Ankit", d5Date(11)))
	if r.str("status") != "assigned" || r.str("driver_id") != w.uid("Ravi") {
		t.Fatalf("seed d5: Ankit's 11 Dec ride %v, want assigned to Ravi (rides 14 days ahead)", r)
	}
	w.Push.Reset()
	w.mark(t)
	return w
}

// sweepAt sets the clock and runs one sweep.
func (w *d5world) sweepAt(t *testing.T, at time.Time) {
	t.Helper()
	w.Clock.Set(at)
	w.Sweep(t)
}

// ---------------------------------------------------------------- outbox ---

type d5Msg struct {
	Kind, Title, Body string
	Data              map[string]string
}

func (m d5Msg) text() string { return m.Title + " | " + m.Body }

// mark forgets the messages written so far (for msgs / countMsgs).
func (w *d5world) mark(t *testing.T) {
	t.Helper()
	w.one(t, `SELECT coalesce(max(seq), 0) FROM notification_outbox`, nil, &w.since)
}

// msgs lists the outbox messages to [name] since the mark (sent or not).
func (w *d5world) msgs(t *testing.T, name string) []d5Msg {
	t.Helper()
	rows, err := w.DB.Query(context.Background(), `SELECT kind, payload::text FROM notification_outbox
		WHERE user_id = $1 AND seq > $2 ORDER BY seq`, w.uid(name), w.since)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []d5Msg
	for rows.Next() {
		var kind, js string
		if err := rows.Scan(&kind, &js); err != nil {
			t.Fatal(err)
		}
		var p struct {
			Title string            `json:"title"`
			Body  string            `json:"body"`
			Data  map[string]string `json:"data"`
		}
		if err := json.Unmarshal([]byte(js), &p); err != nil {
			t.Fatalf("outbox payload %s: %v", js, err)
		}
		out = append(out, d5Msg{Kind: kind, Title: p.Title, Body: p.Body, Data: p.Data})
	}
	return out
}

// countMsgs counts [name]'s messages since the mark containing every substring.
func (w *d5world) countMsgs(t *testing.T, name string, subs ...string) int {
	t.Helper()
	n := 0
next:
	for _, m := range w.msgs(t, name) {
		for _, s := range subs {
			if !strings.Contains(m.text(), s) {
				continue next
			}
		}
		n++
	}
	return n
}

func (w *d5world) msgTexts(t *testing.T, name string) []string {
	t.Helper()
	var out []string
	for _, m := range w.msgs(t, name) {
		out = append(out, m.text())
	}
	return out
}

// expectMsgs checks the count of [name]'s messages containing every substring.
func (w *d5world) expectMsgs(t *testing.T, name string, want int, subs ...string) {
	t.Helper()
	if got := w.countMsgs(t, name, subs...); got != want {
		t.Errorf("%s: %d messages containing %q, want %d; all since mark: %q", name, got, subs, want, w.msgTexts(t, name))
	}
}

// expectNoReason checks no message to the rider since the mark tells them
// why the driver is away (the spec: the reason isn't shared).
func (w *d5world) expectNoReason(t *testing.T, rider string) {
	t.Helper()
	for _, m := range w.msgs(t, rider) {
		low := strings.ToLower(m.text())
		for _, bad := range []string{"fee", "paid", "paus", "subscription", "plan"} {
			if strings.Contains(low, bad) {
				t.Errorf("%s was told the reason (%q): %q", rider, bad, m.text())
			}
		}
	}
}

// ---------------------------------------------------------------- drivers --

type d5Driver struct {
	Status, SubUntil, PausedAt, HoldUntil string // PausedAt "2026-12-05T00:05" (IST) or ""
}

func (w *d5world) driverRow(t *testing.T, name string) d5Driver {
	t.Helper()
	var d d5Driver
	w.one(t, `SELECT status::text, coalesce(subscription_until::text, ''),
		coalesce(to_char(paused_at AT TIME ZONE 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI'), ''),
		coalesce(hold_until::text, '')
		FROM drivers WHERE user_id = $1`, []any{w.uid(name)}, &d.Status, &d.SubUntil, &d.PausedAt, &d.HoldUntil)
	return d
}

func (w *d5world) expectDriver(t *testing.T, name string, want d5Driver) {
	t.Helper()
	if got := w.driverRow(t, name); got != want {
		t.Errorf("%s: drivers row %+v, want %+v", name, got, want)
	}
}

// expectPausedRavi checks Ravi is paused since [at] (IST) with hold_until.
func (w *d5world) expectPausedRavi(t *testing.T, at time.Time, holdUntil string) {
	t.Helper()
	w.expectDriver(t, "Ravi", d5Driver{Status: "paused", SubUntil: "2026-11-30",
		PausedAt: at.In(ist).Format("2006-01-02T15:04"), HoldUntil: holdUntil})
}

// expectLiveRavi checks Ravi is live, paid to [until], with no pause fields.
func (w *d5world) expectLiveRavi(t *testing.T, until string) {
	t.Helper()
	w.expectDriver(t, "Ravi", d5Driver{Status: "live", SubUntil: until})
}

// statusEvents counts events rows for a driver with data.new_status = status.
func (w *d5world) statusEvents(t *testing.T, name, status string) int {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM events WHERE entity_id = $1 AND data->>'new_status' = $2`,
		w.uid(name), status)
}

// offersStatus calls GET /v1/offers as [name] and returns the HTTP status
// (200, or 403 with code not_eligible).
func (w *d5world) offersStatus(t *testing.T, name string) int {
	t.Helper()
	r := w.as(t, name).Do(t, http.MethodGet, pathOffers, nil)
	if r.Status == http.StatusForbidden {
		expectError(t, r, http.StatusForbidden, "not_eligible")
	}
	return r.Status
}

func (w *d5world) expectEligible(t *testing.T, name string, want bool) {
	t.Helper()
	got := w.offersStatus(t, name) == http.StatusOK
	if got != want {
		t.Errorf("%s: GET /v1/offers eligible %v, want %v (now %s)", name, got, want, w.Clock.Now().In(ist))
	}
}

// ---------------------------------------------------------------- plan -----

// plan calls subscription.get as [name].
func (w *d5world) plan(t *testing.T, name string) map[string]any {
	t.Helper()
	r := w.as(t, name).Do(t, http.MethodGet, pathD5Plan, nil)
	expectStatus(t, r, http.StatusOK)
	return r.Map(t)
}

// planStr reads a top-level date/string key of subscription.get ("" if null).
func planStr(m map[string]any, key string) string {
	v, ok := m[key]
	if !ok || v == nil {
		return ""
	}
	s, _ := v.(string)
	return dateOnly(s)
}

// expectPlan checks state, subscription_until and hold_until ("" = null).
func (w *d5world) expectPlan(t *testing.T, name, state, until, hold string) map[string]any {
	t.Helper()
	m := w.plan(t, name)
	for _, k := range []string{"state", "subscription_until", "due_date", "grace_end", "hold_until", "latest_claim"} {
		if _, ok := m[k]; !ok {
			t.Errorf("subscription.get has no %q: %v", k, m)
		}
	}
	if got := planStr(m, "state"); got != state {
		t.Errorf("subscription.get state %q, want %q (now %s)", got, state, w.Clock.Now().In(ist))
	}
	if got := planStr(m, "subscription_until"); got != until {
		t.Errorf("subscription.get subscription_until %q, want %q", got, until)
	}
	if got := planStr(m, "hold_until"); got != hold {
		t.Errorf("subscription.get hold_until %q, want %q", got, hold)
	}
	return m
}

// ---------------------------------------------------------------- claims ---

func (w *d5world) claim(t *testing.T, name, periodStart string) *testkit.Resp {
	t.Helper()
	return w.as(t, name).Do(t, http.MethodPost, pathD5Payments, map[string]string{"period_start": periodStart})
}

// paymentObj reads the payment from {"payment": {...}} or the top level.
func paymentObj(m map[string]any) map[string]any {
	if p, ok := m["payment"].(map[string]any); ok {
		return p
	}
	return m
}

// claimOK claims [periodStart]'s month as Ravi and returns the payment id,
// checking it is claimed for the whole month at the full price.
func (w *d5world) claimOK(t *testing.T, periodStart, periodEnd string) string {
	t.Helper()
	r := w.claim(t, "Ravi", periodStart)
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	p := paymentObj(r.Map(t))
	id, _ := p["id"].(string)
	if id == "" {
		t.Fatalf("claim: no payment id in %s", r.Body)
	}
	if st, _ := p["status"].(string); st != "claimed" {
		t.Errorf("claim: status %q, want claimed", st)
	}
	if s, _ := p["period_start"].(string); dateOnly(s) != periodStart {
		t.Errorf("claim: period_start %q, want %s", s, periodStart)
	}
	if s, _ := p["period_end"].(string); dateOnly(s) != periodEnd {
		t.Errorf("claim: period_end %q, want %s", s, periodEnd)
	}
	if a := num(t, p["amount"], "amount"); a != d5Price {
		t.Errorf("claim: amount %v, want %v (full monthly price)", a, d5Price)
	}
	return id
}

func (w *d5world) adminConfirm(t *testing.T, paymentID string) *testkit.Resp {
	t.Helper()
	return w.as(t, "Admin").Do(t, http.MethodPost, pathAdminConfirmPay(paymentID), nil)
}

func (w *d5world) adminConfirmOK(t *testing.T, paymentID string) {
	t.Helper()
	r := w.adminConfirm(t, paymentID)
	expectStatus(t, r, http.StatusOK)
	if st := w.paymentStatus(t, paymentID); st != "confirmed" {
		t.Errorf("payment %s is %q after confirm, want confirmed", paymentID, st)
	}
}

func (w *d5world) adminReject(t *testing.T, paymentID, reason string) *testkit.Resp {
	t.Helper()
	return w.as(t, "Admin").Do(t, http.MethodPost, pathAdminRejectPay(paymentID), map[string]string{"reason": reason})
}

func (w *d5world) paymentStatus(t *testing.T, id string) string {
	t.Helper()
	var s string
	w.one(t, `SELECT status::text FROM subscription_payments WHERE id = $1`, []any{id}, &s)
	return s
}

// ---------------------------------------------------------------- rides ----

// ravisSlots are the ids of every slot of Priya's and Ankit's series.
func (w *d5world) ravisSlots(t *testing.T) []string {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text FROM series_slots WHERE series_id IN ($1, $2) ORDER BY id`,
		w.seriesID, w.ankitSeries)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		out = append(out, id)
	}
	return out
}

// seriesRides lists the ride ids of Priya's and Ankit's series with local
// dates from..to (inclusive), in pickup order.
func (w *d5world) seriesRides(t *testing.T, from, to string) []string {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text FROM rides WHERE series_id IN ($1, $2)
		AND local_date BETWEEN $3::date AND $4::date ORDER BY pickup_at`, w.seriesID, w.ankitSeries, from, to)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		out = append(out, id)
	}
	return out
}

// holdRides is the expected count of Ravi's rides Mon 7 .. Fri 11 Dec:
// Priya Mon/Wed/Fri (3) + Ankit Mon..Fri (5).
const holdRides = 8

// expectCover checks a ride went to covers: needs_driver, no driver, one
// open one-ride offer (round 1, 5 minutes) to exactly Suresh and Meena.
func (w *d5world) expectCover(t *testing.T, rideID string) offerRow {
	t.Helper()
	w.expectNeedsDriver(t, rideID)
	o := w.expectOneRideOffer(t, rideID)
	w.expectRecipients(t, o.ID, "Suresh", "Meena")
	return o
}

// expectRavis checks a ride is assigned to Ravi (not a cover) with no open
// one-ride offer.
func (w *d5world) expectRavis(t *testing.T, rideID string) {
	t.Helper()
	w.expectAssigned(t, rideID, "Ravi", false)
	w.expectNoOpenRideOffer(t, rideID)
}

// driveToEnd runs a ride of Ravi's through On my way (pickup - 20 min),
// arrived (pickup), start (+1 min) and end (+45 min). No sweeps.
func (w *d5world) driveToEnd(t *testing.T, rideID string) {
	t.Helper()
	p := w.ride(t, rideID).time(t, "pickup_at")
	w.Clock.Set(p.Add(-20 * time.Minute))
	w.drvOK(t, "Ravi", rideID, actOnMyWay, nil)
	w.Clock.Set(p)
	w.drvOK(t, "Ravi", rideID, actArrived, nil)
	w.Clock.Set(p.Add(time.Minute))
	w.drvOK(t, "Ravi", rideID, actStart, nil)
	w.Clock.Set(p.Add(45 * time.Minute))
	w.drvOK(t, "Ravi", rideID, actEnd, nil)
	if st := w.ride(t, rideID).str("status"); st != "completed" {
		t.Fatalf("ride %s is %s after end, want completed", rideID, st)
	}
}

// kavyaReq: Kavya's new auto series, HSR Layout -> Koramangala, Thursdays 07:00.
func kavyaReq() seriesReq {
	return seriesReq{Pickup: d5HSR, Drop: koramangala, VehicleType: "auto", Preferences: []string{},
		Slots: slotsAt("07:00", 4), UsualPayment: "upi"}
}

// ---------------------------------------------------------------- flows ----

// pauseOn5th: unpaid, the first sweep after the grace (5 Dec 00:05) pauses Ravi.
func (w *d5world) pauseOn5th(t *testing.T) {
	t.Helper()
	w.sweepAt(t, d5Dec(5, 0, 5))
	if d := w.driverRow(t, "Ravi"); d.Status != "paused" {
		t.Fatalf("Ravi %+v after the 5 Dec 00:05 sweep, want paused", d)
	}
}

// d5api wraps a session token for calls from goroutines (no t.Fatal).
func (w *d5world) d5api(t *testing.T, name string) *api {
	t.Helper()
	return &api{base: w.BaseURL, token: w.as(t, name).Token}
}

// sortedKeys is for stable failure messages.
func sortedKeys(m map[string]int) []string {
	var out []string
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}
