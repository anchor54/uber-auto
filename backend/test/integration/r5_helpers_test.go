package integration

// Helpers for the R5 "Account and Cancelling" integration tests (r5_*_test.go).
//
// ============================================================================
// CONTRACT FOR THE IMPLEMENTER (paths and JSON chosen by the R5 test writer)
// ============================================================================
//
// Scope note: the R5 spec puts account deletion, profile edits, saved places
// and notification settings OUT of scope ("deleting the account (support
// handles it in the POC)"), so there is no DELETE /v1/me and no PATCH
// /v1/me here; GET /v1/me stays as it is.
//
// Rules the tests rely on (spec + HLD):
//   - series.end locks every distinct driver on the series' slots (id order,
//     FOR NO KEY UPDATE as in R4), then the series, then the rides; one
//     transaction; one events row for the series (entity_id = series id).
//   - "more than 1 hour away" on the server clock: allowed iff
//     now < pickup_at - 1h. At exactly 60 minutes: 409 too_close_to_pickup.
//   - a scheduled end (last ride chosen): ends_on = that ride's local date,
//     end_reason stored, series stays active/paused; every ride of the
//     series picked up after the last ride that is assigned or needs_driver
//     -> cancelled, cancel_reason 'series_ended'; ride rows are kept.
//     Rides the rider skipped stay skipped (skip_reason 'rider'); rides
//     skipped by a PAUSE after the last ride -> cancelled too (edge table).
//     Open offers of the cancelled rides (one-ride) and of the series' slots
//     (slot offers) close: status 'closed', outcome 'cancelled'.
//   - "End now": the same with no last ride: every ride of the series whose
//     pickup is still ahead and that is assigned / needs_driver (or
//     pause-skipped) is cancelled -- SPEC-AMBIGUITY: with NO 1-hour cutoff
//     (R5-I10 needs End now at 07:31 to be able to cancel the 08:30 ride);
//     a ride already on_the_way (or later) is kept. The series becomes
//     ended at once: ended_at = now, slots active = false (driver_id kept),
//     any pause not over is closed (ended_early_at or cancelled_at set).
//   - sweeper end_series: first run after local midnight following ends_on:
//     active|paused -> ended (conditional, repeats change nothing), ended_at,
//     slots inactive with driver_id kept, pause closed. No rider push.
//     generate_rides never creates rides dated after ends_on, and never for
//     an ended series.
//   - series.keep (until the last ride STARTS; once it is picked up, or the
//     series is ended: 409 already_ended; no end scheduled: 409
//     no_end_scheduled): locks the same drivers then the series; ends_on and
//     end_reason cleared; each ride cancelled by the end (cancel_reason
//     series_ended) -> assigned to its slot driver if it still fits that
//     driver's day (cancel_reason cleared), else needs_driver (driver null)
//     with a one-ride offer (kind 'ride', round 1, 5-minute window, every
//     eligible driver of the type except the slot driver).
//
// Seed testkit.WithSeed("r5") = the "r3" seed WITHOUT Anil (as "d5" leaves
// him out), i.e. riders Priya, Ankit, Kavya; live, paid (to 31 Dec 2026)
// auto drivers Ravi, Suresh, Meena; bike driver Vijay; the admin; Priya's
// ACTIVE series S-17 (auto, Koramangala -> Whitefield, Mon/Wed/Fri 08:30
// outbound + 18:30 return, Ravi on all six slots, usual_payment upi);
// Ankit's ACTIVE weekday 09:50 series with Ravi. No rides. startR5 sets the
// clock to Mon 23 Nov 2026 02:00 IST, sweeps once (rides 23 Nov - 7 Dec),
// then sets Mon 23 Nov 10:00 IST (the spec's clock).
//
// Paths (rider session; a driver gets 403 riders_only; another rider's
// series or ride 403 forbidden):
//   GET  /v1/account                                          account.get
//        -> 200 {"name": "Priya Sharma", "phone": "...",
//           "series": [<card>...] (not ended, newest first by created/requested),
//           "past": [<card>...] (ended within the last 30 days),
//           "month": {"month": "YYYY-MM", "rides": n, "not_marked": m}}
//        <card> = {"id", "vehicle_type", "status", "chip" (R5.1 text:
//           "Active", "Paused until {date}", "Finding your driver",
//           "No driver yet", "Ends {Day} {d Mon}" e.g. "Ends Fri 27 Nov",
//           past: "Ended {d Mon}" e.g. "Ended 23 Nov"), "ends_on",
//           "ended_at", "pickup", "drop", "days", "fare", "usual_payment",
//           "driver": {"name", ...} | null, "last_ride": {...} | null}
//   GET  /v1/rides/history?month=YYYY-MM                       rides.history
//        -> 200 {"month", "summary": {"rides": n, "paid_amount": x,
//           "not_marked": m}, "rides": [{"id", "pickup_at", "local_date",
//           "local_pickup_time", "from", "to", "driver": {"name"} | null,
//           "outcome": "completed"|"skipped"|"missed"|"no_driver", "fare",
//           "paid_mark": "upi"|"cash"|null}]} newest first; past rides only,
//           cancelled rides not listed. 422 bad_month (malformed, or more
//           than 5 months before this month).
//   POST /v1/rides/{id}/paid {"mark": "upi"|"cash"}  ride.rider_paid (R2's)
//        + 409 too_late once 7 days have passed (the ride's local date + 7
//        days; tests only probe day 6 vs day 8+, so either reading passes).
//   POST /v1/series/{id}/usual-payment {"usual_payment": "upi"|"cash"}
//        series.set_usual_payment -> 200 the series (top level or under
//        "series"); 409 ended; 422 bad_payment_method. Rides read the
//        series' usual_payment (driver's /v1/driver/run shows it).
//   POST /v1/series/{id}/end/preview {}                   series.end.preview
//        -> 200 {"choices": [{"ride_id", "local_date", "day", "direction",
//           "local_pickup_time", "pickup_at", "cancels": [ride ids]}],
//           "now": {"cancels": [ride ids]}} choices in pickup order: every
//           future ride of the series past the cutoff that is assigned or
//           needs_driver (never skipped/cancelled). Changes nothing.
//           409 wrong_status (finding_driver, ended).
//   POST /v1/series/{id}/end {"last_ride_id": "...", "reason": "..."} or
//        {"now": true, "reason": "..."}                          series.end
//        reason (optional): changing_job | working_from_home | too_expensive
//        | unhappy_with_rides | something_else, stored as end_reason.
//        -> 200 {"series": <series incl. "status", "ends_on", "end_reason",
//           "ended_at">, "rides_cancelled": [ride ids]}
//        409 too_close_to_pickup (state: the series), 409 wrong_status
//        (finding_driver or ended), 422 not_a_future_ride (past, skipped,
//        cancelled, or not this series' ride).
//   POST /v1/series/{id}/keep {}                                series.keep
//        -> 200 {"series", "rides_restored": [ride ids], "rides_offered":
//           [ride ids]}; 409 already_ended, 409 no_end_scheduled.
//   PUT  /v1/devices {"fcm_token", "platform"} (exists)
//   POST /v1/auth/sign-out {"fcm_token": "..."}              auth.sign_out
//        -> 204; deletes that devices row if it is the caller's (another
//        user's token is left alone). The sweeper's send step then records
//        pushes to a user with no device as notification_outbox.outcome =
//        'no_device' (sent_at set).
//
// DB: series.ends_on (date), end_reason, ended_at; rides.cancel_reason
// 'series_ended'; notification_outbox.outcome.
//
// Pushes (checked in notification_outbox payload title + body, ASCII
// apostrophes):
//   slot driver, scheduled end  "Priya's last ride with you is Fri 27 Nov,
//       18:30. Your Mon/Wed/Fri 08:30 and 18:30 are free from then."
//   slot driver, end now        "Priya has ended their commute."
//   cover driver holding a later ride  "Priya has ended their commute. Your
//       {day} ride is cancelled."
//   interested drivers on closed offers  "The rider no longer needs this ride."
//   slot driver, keep           "Priya is keeping their commute. Your
//       Mon/Wed/Fri rides continue."
//   rider: nothing about the end.
// ============================================================================

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// ---------------------------------------------------------------- paths ----

const (
	pathR5Account = "/v1/account"
	pathR5SignOut = "/v1/auth/sign-out"
	pathR5Devices = "/v1/devices"
)

func pathR5History(month string) string   { return "/v1/rides/history?month=" + month }
func pathR5UsualPayment(id string) string { return "/v1/series/" + id + "/usual-payment" }
func pathR5EndPreview(id string) string   { return "/v1/series/" + id + "/end/preview" }
func pathR5End(id string) string          { return "/v1/series/" + id + "/end" }
func pathR5Keep(id string) string         { return "/v1/series/" + id + "/keep" }

// ---------------------------------------------------------------- pushes ---

const (
	pushR5LastRide    = "Priya's last ride with you is"
	pushR5FreeFrom    = "are free from then"
	pushR5Ended       = "Priya has ended their commute"
	pushR5RideCancel  = "ride is cancelled"
	pushR5NoLonger    = "no longer needs this ride"
	pushR5Keeping     = "Priya is keeping their commute"
	pushR5Continue    = "rides continue"
	reasonWFH         = "working_from_home"
	cancelSeriesEnded = "series_ended"
)

// Running-example dates.
const (
	mon23 = "2026-11-23"
	wed25 = "2026-11-25"
	fri27 = "2026-11-27"
	sat28 = "2026-11-28"
	mon30 = "2026-11-30"
	wed02 = "2026-12-02"
	mon07 = "2026-12-07"
)

// ---------------------------------------------------------------- world ----

type r5world struct {
	*r4world
	since int64 // outbox rows with seq <= since are ignored
}

// startR5 starts the "r5" seed, generates rides as of Mon 23 Nov 02:00 IST
// (to Mon 7 Dec), sets the clock to Mon 23 Nov 10:00 IST and forgets pushes.
func startR5(t *testing.T, opts ...testkit.Option) *r5world {
	t.Helper()
	w2 := &r2world{start(t, append([]testkit.Option{testkit.WithSeed("r5")}, opts...)...)}
	w := &r5world{r4world: &r4world{r3world: &r3world{r2world: w2}}}
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Priya")}, &w.seriesID)
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Ankit")}, &w.ankitSeries)
	sl := w.slots(t, w.seriesID)
	if len(sl) != 6 {
		t.Fatalf("seed r5: Priya's series has %d slots, want 6: %+v", len(sl), sl)
	}
	for _, s := range sl {
		if s.DriverID != w.uid("Ravi") || !s.Active {
			t.Fatalf("seed r5: slot %+v is not an active Ravi slot", s)
		}
	}
	if n := w.count(t, `SELECT count(*) FROM drivers WHERE name ILIKE 'Anil%'`); n != 0 {
		t.Fatalf("seed r5: Anil must not be seeded (spec seed: live auto drivers Suresh and Meena besides Ravi)")
	}
	w.setLocal(t, mon23, 2, 0)
	w.Sweep(t)
	if n := w.count(t, `SELECT count(*) FROM rides WHERE series_id = $1 AND local_date = $2::date`, w.seriesID, mon07); n != 2 {
		t.Fatalf("seed r5: %d rides on Mon 7 Dec after the 23 Nov sweep, want 2 (generation to today+14)", n)
	}
	w.setLocal(t, mon23, 10, 0)
	w.Push.Reset()
	w.markOutbox(t)
	return w
}

// ---------------------------------------------------------------- outbox ---

func (w *r5world) markOutbox(t *testing.T) {
	t.Helper()
	w.one(t, `SELECT coalesce(max(seq), 0) FROM notification_outbox`, nil, &w.since)
}

// outbox lists [name]'s messages (title + " " + body) written since the
// last markOutbox, sent or not.
func (w *r5world) outbox(t *testing.T, name string) []string {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT payload::text FROM notification_outbox
		WHERE user_id = $1 AND seq > $2 ORDER BY seq`, w.uid(name), w.since)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var js string
		if err := rows.Scan(&js); err != nil {
			t.Fatal(err)
		}
		var p struct{ Title, Body string }
		if err := json.Unmarshal([]byte(js), &p); err != nil {
			t.Fatalf("outbox payload %s: %v", js, err)
		}
		out = append(out, p.Title+" "+p.Body)
	}
	return out
}

// outboxCount counts [name]'s messages containing every substring.
func (w *r5world) outboxCount(t *testing.T, name string, subs ...string) int {
	t.Helper()
	n := 0
	for _, m := range w.outbox(t, name) {
		all := true
		for _, s := range subs {
			if !strings.Contains(m, s) {
				all = false
				break
			}
		}
		if all {
			n++
		}
	}
	return n
}

// expectOutbox checks [name] got exactly [want] messages containing every
// substring (want < 0: at least one).
func (w *r5world) expectOutbox(t *testing.T, name string, want int, subs ...string) {
	t.Helper()
	got := w.outboxCount(t, name, subs...)
	if (want < 0 && got == 0) || (want >= 0 && got != want) {
		t.Errorf("%s: %d messages containing %q, want %d; all: %q", name, got, subs, want, w.outbox(t, name))
	}
}

// ---------------------------------------------------------------- HTTP -----

func r5EndBody(lastRideID, reason string) map[string]any {
	b := map[string]any{}
	if lastRideID == "" {
		b["now"] = true
	} else {
		b["last_ride_id"] = lastRideID
	}
	if reason != "" {
		b["reason"] = reason
	}
	return b
}

// end calls series.end; lastRideID "" means "End now".
func (w *r5world) end(t *testing.T, who, seriesID, lastRideID, reason string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR5End(seriesID), r5EndBody(lastRideID, reason))
}

func (w *r5world) endOK(t *testing.T, lastRideID, reason string) map[string]any {
	t.Helper()
	r := w.end(t, "Priya", w.seriesID, lastRideID, reason)
	expectStatus(t, r, http.StatusOK)
	return r.Map(t)
}

func (w *r5world) keep(t *testing.T, who, seriesID string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR5Keep(seriesID), nil)
}

func (w *r5world) endPreview(t *testing.T, who, seriesID string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR5EndPreview(seriesID), nil)
}

func (w *r5world) get(t *testing.T, who, path string) *testkit.Resp {
	t.Helper()
	return w.as(t, who).Do(t, http.MethodGet, path, nil)
}

func (w *r5world) markPaid(t *testing.T, who, rideID, mark string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathRideRiderPaid(rideID), map[string]any{"mark": mark})
}

// ---------------------------------------------------------------- DB -------

// seriesJSON is the series row as JSON (new columns read by name).
func (w *r5world) seriesJSON(t *testing.T, id string) r2Ride {
	t.Helper()
	var js string
	w.one(t, `SELECT row_to_json(s)::text FROM series s WHERE id = $1`, []any{id}, &js)
	m := r2Ride{}
	if err := json.Unmarshal([]byte(js), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// priyaRides lists every S-17 ride in pickup order.
func (w *r5world) priyaRides(t *testing.T) []r2Ride {
	t.Helper()
	return w.priyaRidesBetween(t, "2026-01-01", "2027-12-31")
}

// ridesAfter lists S-17 rides picked up strictly after [after].
func (w *r5world) ridesAfter(t *testing.T, after time.Time) []r2Ride {
	t.Helper()
	var out []r2Ride
	for _, r := range w.priyaRides(t) {
		if r.time(t, "pickup_at").After(after) {
			out = append(out, r)
		}
	}
	return out
}

func expectCancelledByEnd(t *testing.T, r r2Ride) {
	t.Helper()
	if r.str("status") != "cancelled" || r.str("cancel_reason") != cancelSeriesEnded {
		t.Errorf("ride %s (%s %s) is %s / cancel_reason %q, want cancelled / %s", r.str("id"), r.str("local_date"),
			r.time(t, "pickup_at").In(ist).Format("15:04"), r.str("status"), r.str("cancel_reason"), cancelSeriesEnded)
	}
}

// snapshot maps ride id -> row for every S-17 ride.
func (w *r5world) snapshot(t *testing.T) map[string]r2Ride {
	t.Helper()
	out := map[string]r2Ride{}
	for _, r := range w.priyaRides(t) {
		out[r.str("id")] = r
	}
	return out
}

// expectSlotsInactiveKept checks every slot is inactive with its driver kept.
func (w *r5world) expectSlotsInactiveKept(t *testing.T, drivers map[int]string) {
	t.Helper()
	for _, s := range w.slots(t, w.seriesID) {
		want := w.uid("Ravi")
		if d, ok := drivers[s.Weekday]; ok {
			want = w.uid(d)
		}
		if s.Active || s.DriverID != want {
			t.Errorf("slot %d %s: active %v driver %s, want inactive with driver %s kept", s.Weekday, s.Direction,
				s.Active, w.driverName(t, s.DriverID), w.driverName(t, want))
		}
	}
}

// complete drives a ride through On my way, arrived, start and end around
// its pickup time (no sweeps).
func (w *r5world) complete(t *testing.T, driver, rideID string) {
	t.Helper()
	p := w.ride(t, rideID).time(t, "pickup_at")
	w.Clock.Set(p.Add(-20 * time.Minute))
	w.drvOK(t, driver, rideID, actOnMyWay, nil)
	w.Clock.Set(p.Add(-time.Minute))
	w.drvOK(t, driver, rideID, actArrived, nil)
	w.Clock.Set(p.Add(time.Minute))
	w.drvOK(t, driver, rideID, actStart, nil)
	w.Clock.Set(p.Add(52 * time.Minute))
	w.drvOK(t, driver, rideID, actEnd, nil)
}

// hasColumn reports whether table.col exists (for optional implementer columns).
func (w *r5world) hasColumn(t *testing.T, table, col string) bool {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = $1 AND column_name = $2`, table, col) > 0
}

// resetEnd undoes an end for loops: series active with no end, slots
// active, S-17 rides on or after [from] back to assigned with their slot
// driver (Ravi) and no offers.
func (w *r5world) resetEnd(t *testing.T, from string) {
	t.Helper()
	w.exec(t, `UPDATE series SET status = 'active', ends_on = NULL, end_reason = NULL, ended_at = NULL,
		version = version + 1 WHERE id = $1`, w.seriesID)
	for _, c := range []string{"end_last_ride_id", "end_requested_at"} {
		if w.hasColumn(t, "series", c) {
			w.exec(t, `UPDATE series SET `+c+` = NULL WHERE id = $1`, w.seriesID)
		}
	}
	w.exec(t, `UPDATE series_slots SET active = true WHERE series_id = $1`, w.seriesID)
	w.exec(t, `DELETE FROM offers WHERE ride_id IN (SELECT id FROM rides WHERE series_id = $1 AND local_date >= $2::date)`,
		w.seriesID, from)
	w.exec(t, `UPDATE rides SET status = 'assigned', driver_id = $3, cancel_reason = NULL, on_the_way_at = NULL,
		is_cover = false, previous_driver_id = NULL, needs_driver_reason = NULL, give_up_reason = NULL,
		version = version + 1
		WHERE series_id = $1 AND local_date >= $2::date`, w.seriesID, from, w.uid("Ravi"))
	w.Push.Reset()
	w.markOutbox(t)
}

// listUnder returns the list under key anywhere in v.
func listUnder(t *testing.T, v any, key string) []any {
	t.Helper()
	x, ok := findKey(v, key)
	l, isList := x.([]any)
	if !ok || !isList {
		t.Fatalf("response has no %q list: %v", key, v)
	}
	return l
}

// cardsUnder reads account.get's "series" or "past" cards (top level).
func cardsUnder(t *testing.T, m map[string]any, key string) []map[string]any {
	t.Helper()
	l, ok := m[key].([]any)
	if !ok {
		t.Fatalf("account has no %q list: %v", key, m)
	}
	var out []map[string]any
	for _, e := range l {
		if c, ok := e.(map[string]any); ok {
			out = append(out, c)
		}
	}
	return out
}

func cardByID(cards []map[string]any, id string) map[string]any {
	for _, c := range cards {
		if strOf(c, "id") == id {
			return c
		}
	}
	return nil
}

func sameSet(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	m := map[string]int{}
	for _, x := range a {
		m[x]++
	}
	for _, x := range b {
		m[x]--
		if m[x] < 0 {
			return false
		}
	}
	return true
}

func rideIDs(rs []r2Ride) []string {
	var out []string
	for _, r := range rs {
		out = append(out, r.str("id"))
	}
	return out
}
