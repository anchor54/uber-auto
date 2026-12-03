package integration

// Helpers for the R3 "Skip, Change and Pause" integration tests (r3_*_test.go).
//
// ============================================================================
// CONTRACT FOR THE IMPLEMENTER (paths and JSON chosen by the R3 test writer)
// ============================================================================
//
// HLD decisions applied (override older spec text):
//   - a rider change is allowed until 1 hour before pickup; for a time change
//     the cutoff is 1 hour before the EARLIER of the old and new pickup;
//     checked on the server clock (the shared fake clock in tests):
//     allowed iff now < LEAST(old, new) - 1h. At exactly 60 minutes: refused.
//   - single-date time changes and skips are stored on the ride itself with
//     rider_changed = true; slot rebuilds (weekday changes) never undo them.
//   - a change to a date not generated yet creates that ride row early.
//   - a permanent change touches only that weekday's series_slots row (one
//     direction) and rebuilds that slot's future, non-rider_changed rides
//     that are still before the cutoff.
//   - one-date change that doesn't fit -> that ride goes to a one-ride offer
//     (kind 'ride', 5 min, round 1, every eligible driver of the vehicle type
//     except the old driver); the slot keeps its driver, so the next
//     occurrence stays with the original driver.
//   - weekday change that doesn't fit -> series_slots.driver_id = null, every
//     future ride of that slot (not skipped, not started) needs_driver with no
//     driver and NO one-ride offer while the slot offer runs; one slot offer
//     (kind 'slot', slot_id set, 15 min, round 1, up to 3 rounds). When the
//     slot offer finds nobody: slot stays driverless, each of its rides gets
//     its own one-ride offer, Priya is told "No regular driver for
//     Wednesdays yet".
//   - the driver gets no say; locks: driver, then series/ride.
//
// Seed: testkit.WithSeed("r3") = the "r2" seed PLUS Priya's return slots:
//   series_slots (S-17, weekday 1/3/5, direction 'return', timing pickup_at,
//   local_pickup_time 18:30, driver Ravi). Six slots, all Ravi. The return
//   leg is Whitefield -> Koramangala, 51 min. No rides (generate_rides makes
//   them). Tests set the clock to Mon 16 Nov 2026 10:00 IST and sweep once.
//
// Paths (rider session only; a driver gets 403; another rider's ride or
// series gets 403):
//   GET  /v1/series/{id}/schedule?month=YYYY-MM              schedule.month
//        -> 200 {"days": [{"date": "YYYY-MM-DD", "rides": [{"id" (null for a
//           date not generated yet), "direction", "local_pickup_time",
//           "status", "driver": {"name"} | null, "paid_mark"}]}],
//           "pauses": [{"id", "from_date", "back_on", ...}]}
//   POST /v1/rides/skip   {"ride_ids": ["..."]}                   rides.skip
//        or, for a date not generated yet,
//        {"series_id": "...", "date": "YYYY-MM-DD", "directions": ["outbound"]}
//        -> 200 {"rides": [<ride>...]}; 409 too_close_to_pickup (state lists
//           the ride ids past the cutoff; nothing is skipped: all or nothing),
//           409 wrong_status
//   POST /v1/rides/{id}/unskip/preview  {}                rides.unskip.preview
//        -> 200 {"fits": bool, "driver": {"name"} | null};
//           409 too_close_to_pickup, 409 not_rider_skipped
//   POST /v1/rides/{id}/unskip {"confirm_driver_change": bool}   rides.unskip
//        -> 200 the ride; 409 needs_confirmation, too_close_to_pickup,
//           not_rider_skipped
//   POST /v1/rides/{id}/change-time/preview {"pickup_time": "HH:MM"} or
//        {"arrive_by": "HH:MM"}                         ride.change_time.preview
//        -> 200 {"pickup_at": RFC3339, "fits": bool, "reason": "..." (when
//           not)}; 409 too_close_to_pickup, 422 bad_time
//   POST /v1/rides/{id}/change-time {"pickup_time"|"arrive_by",
//        "confirm_driver_change": bool}                     ride.change_time
//        -> 200 the ride; 409 needs_confirmation, too_close_to_pickup,
//           wrong_status; 422 bad_time
//   POST /v1/series/{id}/dates/{YYYY-MM-DD}/change-time[/preview]
//        {"direction": "outbound"|"return", "pickup_time"|"arrive_by",
//         "confirm_driver_change"} -> as the two above; for a date whose ride
//        row is not generated yet (creates it early, rider_changed).
//   POST /v1/series/{id}/slots/change-time/preview
//        {"weekdays": [1,5], "direction": "outbound", "pickup_time": "HH:MM"}
//                                                     slots.change_time.preview
//        -> 200 {"weekdays": [{"weekday": 3, "local_pickup_time": "HH:MM",
//           "fits": bool, "reason": "...", "first_date": "YYYY-MM-DD"}]};
//           422 bad_time
//   POST /v1/series/{id}/slots/change-time  (same + "confirm_driver_change")
//                                                           slots.change_time
//        -> 200 {"weekdays": [{"weekday", "slot": {...}, ...}]};
//           409 needs_confirmation (nothing changed)
//   POST /v1/series/{id}/pause {"from_date": "YYYY-MM-DD", "back_on": "..."}
//                                                              series.pause
//        -> 200|201 {"pause": {"id","from_date","back_on",...},
//           "rides_skipped": n (or a list)}; 422 bad_range, 409 pause_exists,
//           409 wrong_status
//   POST /v1/series/{id}/end-pause {"back_on": "YYYY-MM-DD"}  series.end_pause
//        -> 200 {"pause", "rides_restored": n|list, "rides_offered": n|list};
//           409 no_pause, 422 bad_range
//   POST /v1/series/{id}/cancel-pause {}                  series.cancel_pause
//        -> 204; 409 already_started
// Drivers use the D2 offer endpoints for slot offers too
// (POST /v1/offers/{id}/mark-interested).
//
// DB: rides.skip_reason ('rider' | 'pause', null otherwise); series_pauses
// (id, series_id, from_date, back_on, created_at, ended_early_at,
// cancelled_at); series.status 'paused' while today is inside a pause
// (pause_status at local midnight), 'active' again the day after.
//
// Pushes (substrings checked; delivered by the sweeper's send step):
//   Ravi  skip     "Priya skipped Wed 18 Nov" (+ "08:30")
//         undo     "Priya is riding again on Fri 20 Nov"
//         date     "Priya moved Wed 18 Nov to 08:45"
//         weekday  "Priya now goes at 08:15 every Wednesday"
//         away     "doesn't fit your day"
//         pause    "Priya is paused from"   end: "Priya is back from"
//   Priya re-offer "finding a driver"
//         slot offer failed "No regular driver for Wednesdays yet"
// ============================================================================

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"commute-backend/internal/testkit"
)

// ---------------------------------------------------------------- paths ----

const pathR3Skip = "/v1/rides/skip"

func pathR3UnskipPreview(id string) string { return "/v1/rides/" + id + "/unskip/preview" }
func pathR3Unskip(id string) string        { return "/v1/rides/" + id + "/unskip" }
func pathR3ChangeTimePreview(id string) string {
	return "/v1/rides/" + id + "/change-time/preview"
}
func pathR3ChangeTime(id string) string { return "/v1/rides/" + id + "/change-time" }
func pathR3DateChangeTime(seriesID, date string) string {
	return "/v1/series/" + seriesID + "/dates/" + date + "/change-time"
}
func pathR3DateChangeTimePreview(seriesID, date string) string {
	return pathR3DateChangeTime(seriesID, date) + "/preview"
}
func pathR3SlotsChangeTime(seriesID string) string {
	return "/v1/series/" + seriesID + "/slots/change-time"
}
func pathR3SlotsChangeTimePreview(seriesID string) string {
	return pathR3SlotsChangeTime(seriesID) + "/preview"
}
func pathR3Pause(seriesID string) string       { return "/v1/series/" + seriesID + "/pause" }
func pathR3EndPause(seriesID string) string    { return "/v1/series/" + seriesID + "/end-pause" }
func pathR3CancelPause(seriesID string) string { return "/v1/series/" + seriesID + "/cancel-pause" }
func pathR3Schedule(seriesID, month string) string {
	return "/v1/series/" + seriesID + "/schedule?month=" + month
}

// ---------------------------------------------------------------- pushes ---

const (
	pushR3Skipped      = "Priya skipped"
	pushR3RidingAgain  = "Priya is riding again on"
	pushR3Moved        = "Priya moved"
	pushR3NowGoes      = "Priya now goes at"
	pushR3DoesntFit    = "doesn't fit your day"
	pushR3Paused       = "Priya is paused from"
	pushR3Back         = "Priya is back from"
	pushR3Finding      = "finding a driver"
	pushR3NoRegularWed = "No regular driver for Wednesdays yet"
)

// ---------------------------------------------------------------- world ----

type r3world struct {
	*r2world
	seriesID string // Priya's S-17
}

// startR3 starts the "r3" seed, sets the clock to Mon 16 Nov 10:00 IST,
// generates rides (to 30 Nov) and forgets the pushes.
func startR3(t *testing.T, opts ...testkit.Option) *r3world {
	t.Helper()
	w := &r3world{r2world: &r2world{start(t, append([]testkit.Option{testkit.WithSeed("r3")}, opts...)...)}}
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Priya")}, &w.seriesID)
	sl := w.slots(t, w.seriesID)
	if len(sl) != 6 {
		t.Fatalf("seed r3: Priya's series has %d slots, want 6 (Mon/Wed/Fri outbound 08:30 + return 18:30): %+v", len(sl), sl)
	}
	for _, s := range sl {
		if s.DriverID != w.uid("Ravi") {
			t.Fatalf("seed r3: slot %+v is not Ravi's", s)
		}
	}
	w.setLocal(t, "2026-11-16", 10, 0)
	w.Sweep(t)
	w.Push.Reset()
	return w
}

// r3Local is a local (IST) time on date (YYYY-MM-DD).
func r3Local(date string, hh, mm int) time.Time {
	d, err := time.ParseInLocation("2006-01-02", date, ist)
	if err != nil {
		panic(err)
	}
	return time.Date(d.Year(), d.Month(), d.Day(), hh, mm, 0, 0, ist)
}

func (w *r3world) setLocal(t *testing.T, date string, hh, mm int) {
	t.Helper()
	w.Clock.Set(r3Local(date, hh, mm))
}

// rideID returns Priya's ride on date in direction ("outbound"|"return").
func (w *r3world) rideID(t *testing.T, date, dir string) string {
	t.Helper()
	id, ok := w.maybeRideID(t, date, dir)
	if !ok {
		t.Fatalf("no %s ride for Priya on %s", dir, date)
	}
	return id
}

func (w *r3world) maybeRideID(t *testing.T, date, dir string) (string, bool) {
	t.Helper()
	var id string
	err := w.DB.QueryRow(ctx(), `SELECT r.id::text FROM rides r JOIN series_slots s ON s.id = r.slot_id
		WHERE r.series_id = $1 AND r.local_date = $2::date AND s.direction = $3`, w.seriesID, date, dir).Scan(&id)
	if err != nil {
		return "", false
	}
	return id, true
}

func (w *r3world) slotID(t *testing.T, weekday int, dir string) string {
	t.Helper()
	var id string
	w.one(t, `SELECT id::text FROM series_slots WHERE series_id = $1 AND weekday = $2 AND direction = $3`,
		[]any{w.seriesID, weekday, dir}, &id)
	return id
}

func (w *r3world) slot(t *testing.T, weekday int, dir string) slotRow {
	t.Helper()
	for _, s := range w.slots(t, w.seriesID) {
		if s.Weekday == weekday && s.Direction == dir {
			return s
		}
	}
	t.Fatalf("no slot weekday %d %s", weekday, dir)
	return slotRow{}
}

// ---------------------------------------------------------------- HTTP -----

func (w *r3world) post(t *testing.T, who, path string, body any) *testkit.Resp {
	t.Helper()
	if body == nil {
		body = map[string]any{}
	}
	return w.as(t, who).Do(t, http.MethodPost, path, body)
}

func (w *r3world) skip(t *testing.T, who string, ids ...string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3Skip, map[string]any{"ride_ids": ids})
}

func (w *r3world) skipOK(t *testing.T, ids ...string) {
	t.Helper()
	expectStatus(t, w.skip(t, "Priya", ids...), http.StatusOK)
}

func (w *r3world) unskipPreview(t *testing.T, who, id string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3UnskipPreview(id), nil)
}

func (w *r3world) unskip(t *testing.T, who, id string, confirm bool) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3Unskip(id), map[string]any{"confirm_driver_change": confirm})
}

func (w *r3world) changePreview(t *testing.T, who, id, hhmm string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3ChangeTimePreview(id), map[string]any{"pickup_time": hhmm})
}

func (w *r3world) change(t *testing.T, who, id, hhmm string, confirm bool) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3ChangeTime(id), map[string]any{"pickup_time": hhmm, "confirm_driver_change": confirm})
}

func slotsBody(weekdays []int, dir, hhmm string, confirm *bool) map[string]any {
	b := map[string]any{"weekdays": weekdays, "direction": dir, "pickup_time": hhmm}
	if confirm != nil {
		b["confirm_driver_change"] = *confirm
	}
	return b
}

func (w *r3world) slotsPreview(t *testing.T, who string, weekdays []int, dir, hhmm string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3SlotsChangeTimePreview(w.seriesID), slotsBody(weekdays, dir, hhmm, nil))
}

func (w *r3world) slotsChange(t *testing.T, who string, weekdays []int, dir, hhmm string, confirm bool) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3SlotsChangeTime(w.seriesID), slotsBody(weekdays, dir, hhmm, &confirm))
}

func (w *r3world) pause(t *testing.T, who, from, backOn string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3Pause(w.seriesID), map[string]any{"from_date": from, "back_on": backOn})
}

func (w *r3world) pauseOK(t *testing.T, from, backOn string) map[string]any {
	t.Helper()
	r := w.pause(t, "Priya", from, backOn)
	expectStatus(t, r, http.StatusOK, http.StatusCreated)
	return r.Map(t)
}

func (w *r3world) endPause(t *testing.T, who, backOn string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3EndPause(w.seriesID), map[string]any{"back_on": backOn})
}

func (w *r3world) cancelPause(t *testing.T, who string) *testkit.Resp {
	t.Helper()
	return w.post(t, who, pathR3CancelPause(w.seriesID), nil)
}

// fitsOf reads "fits" (a bool) anywhere in a preview response.
func fitsOf(t *testing.T, r *testkit.Resp) bool {
	t.Helper()
	v, ok := findKey(anyJSON(t, r), "fits")
	b, isBool := v.(bool)
	if !ok || !isBool {
		t.Fatalf("preview has no boolean \"fits\": %s", r.Body)
	}
	return b
}

// timeOf reads an RFC 3339 time under key anywhere in a response.
func timeOf(t *testing.T, r *testkit.Resp, key string) time.Time {
	t.Helper()
	v, ok := findKey(anyJSON(t, r), key)
	s, _ := v.(string)
	if !ok || s == "" {
		t.Fatalf("response has no %q: %s", key, r.Body)
	}
	tm, err := time.Parse(time.RFC3339Nano, s)
	if err != nil {
		t.Fatalf("%s %q: %v", key, s, err)
	}
	return tm
}

// weekdayResults reads slots.change_time(.preview)'s per-weekday results.
func weekdayResults(t *testing.T, r *testkit.Resp) map[int]map[string]any {
	t.Helper()
	v, ok := findKey(anyJSON(t, r), "weekdays")
	list, isList := v.([]any)
	if !ok || !isList {
		t.Fatalf("response has no \"weekdays\" list: %s", r.Body)
	}
	out := map[int]map[string]any{}
	for _, e := range list {
		m, _ := e.(map[string]any)
		if m == nil {
			continue
		}
		out[int(num(t, m["weekday"], "weekday"))] = m
	}
	return out
}

// countOf reads a count that may be a number or a list.
func countOf(t *testing.T, m map[string]any, key string) int {
	t.Helper()
	v, ok := findKey(m, key)
	if !ok {
		t.Errorf("response has no %q: %v", key, m)
		return -1
	}
	if l, isList := v.([]any); isList {
		return len(l)
	}
	return int(num(t, v, key))
}

// ---------------------------------------------------------------- DB -------

func (r r2Ride) boolean(k string) bool { b, _ := r[k].(bool); return b }

// expectRide checks a ride's status, driver ("" = null) and local pickup.
func (w *r3world) expectRide(t *testing.T, id, status, driver string, pickup time.Time) r2Ride {
	t.Helper()
	r := w.ride(t, id)
	if got := r.str("status"); got != status {
		t.Errorf("ride %s (%s) status %q, want %q", id, r.str("local_date"), got, status)
	}
	if driver == "" {
		if !r.null("driver_id") {
			t.Errorf("ride %s (%s) driver %s, want none", id, r.str("local_date"), w.driverName(t, r.str("driver_id")))
		}
	} else if got := r.str("driver_id"); got != w.uid(driver) {
		t.Errorf("ride %s (%s) driver %q, want %s", id, r.str("local_date"), w.driverName(t, got), driver)
	}
	if !pickup.IsZero() {
		w.expectRideTime(t, r, "pickup_at", pickup)
		// busy_until = drop-off (pickup + 51 min) + 10 min.
		w.expectRideTime(t, r, "busy_until", pickup.Add(61*time.Minute))
	}
	return r
}

func expectRiderChanged(t *testing.T, r r2Ride, want bool) {
	t.Helper()
	if got := r.boolean("rider_changed"); got != want {
		t.Errorf("ride %s rider_changed %v, want %v", r.str("id"), got, want)
	}
}

func expectSkipReason(t *testing.T, r r2Ride, want string) {
	t.Helper()
	if got := r.str("skip_reason"); got != want {
		t.Errorf("ride %s (%s) skip_reason %q, want %q", r.str("id"), r.str("local_date"), got, want)
	}
}

// slotOffers returns the slot offers of a slot, oldest first.
func (w *r3world) slotOffers(t *testing.T, slotID string) []offerRow {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `
		SELECT id::text, kind::text, status::text, coalesce(outcome::text, ''),
		       round, opened_at, expires_at
		  FROM offers WHERE slot_id = $1 AND kind = 'slot'
		 ORDER BY opened_at, round`, slotID)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []offerRow
	for rows.Next() {
		var o offerRow
		if err := rows.Scan(&o.ID, &o.Kind, &o.Status, &o.Outcome, &o.Round, &o.OpenedAt, &o.ExpiresAt); err != nil {
			t.Fatal(err)
		}
		out = append(out, o)
	}
	return out
}

// openRideOffers returns the open/closing one-ride offers of a ride.
func (w *r3world) openRideOffers(t *testing.T, rideID string) []offerRow {
	t.Helper()
	var out []offerRow
	for _, o := range w.rideOffers(t, rideID) {
		if o.Kind == "ride" && (o.Status == "open" || o.Status == "closing") {
			out = append(out, o)
		}
	}
	return out
}

// expectOneRideOffer checks the ride has exactly one open one-ride offer,
// round 1, expiring 5 minutes after opened, and returns it.
func (w *r3world) expectOneRideOffer(t *testing.T, rideID string) offerRow {
	t.Helper()
	open := w.openRideOffers(t, rideID)
	if len(open) != 1 {
		t.Fatalf("ride %s: %d open one-ride offers, want 1: %+v", rideID, len(open), w.rideOffers(t, rideID))
	}
	o := open[0]
	if o.Round != 1 || o.ExpiresAt.Sub(o.OpenedAt) != 5*time.Minute {
		t.Errorf("one-ride offer %+v, want round 1 with a 5-minute window", o)
	}
	return o
}

func (w *r3world) expectNoOpenRideOffer(t *testing.T, rideID string) {
	t.Helper()
	if open := w.openRideOffers(t, rideID); len(open) != 0 {
		t.Errorf("ride %s has %d open one-ride offers, want none: %+v", rideID, len(open), open)
	}
}

// coverRide inserts an assigned ride for [driver] on date, hh:mm to busy
// hh2:mm2 (busy_until), belonging to an ended series of Kavya's, as if a
// cover ride (R4) had been taken. Returns its id.
func (w *r3world) coverRide(t *testing.T, driver, date string, hh, mm, hh2, mm2 int) string {
	t.Helper()
	var seriesID string
	w.one(t, `INSERT INTO series (rider_id, status, city, vehicle_type, pickup_lat, pickup_lng, pickup_label,
			drop_lat, drop_lng, drop_label, time_zone, start_date, distance_km, travel_minutes, suggested_fare,
			usual_payment, requested_at)
		SELECT $1, 'ended', city, vehicle_type, pickup_lat, pickup_lng, pickup_label, drop_lat, drop_lng, drop_label,
			time_zone, start_date, distance_km, travel_minutes, suggested_fare, usual_payment, requested_at
		  FROM series WHERE id = $2 RETURNING id::text`, []any{w.uid("Kavya"), w.seriesID}, &seriesID)
	var slotID string
	w.one(t, `INSERT INTO series_slots (series_id, weekday, direction, timing, local_pickup_time, driver_id, active)
		VALUES ($1, extract(isodow from $2::date)::int, 'outbound', 'pickup_at', $3::time, $4, false) RETURNING id::text`,
		[]any{seriesID, date, fmt.Sprintf("%02d:%02d", hh, mm), w.uid(driver)}, &slotID)
	pickup := r3Local(date, hh, mm)
	busy := r3Local(date, hh2, mm2)
	var id string
	w.one(t, `INSERT INTO rides (series_id, slot_id, rider_id, driver_id, local_date, pickup_at, drop_at, busy_until,
			status, fare_snapshot)
		VALUES ($1, $2, $3, $4, $5::date, $6, $7, $8, 'assigned', 150) RETURNING id::text`,
		[]any{seriesID, slotID, w.uid("Kavya"), w.uid(driver), date, pickup, busy.Add(-10 * time.Minute), busy}, &id)
	return id
}

// pauseRow is the series' latest series_pauses row.
type pauseRow struct {
	ID, From, BackOn            string
	EndedEarly, Cancelled, Live bool
}

func (w *r3world) pauses(t *testing.T) []pauseRow {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text, from_date::text, back_on::text,
			ended_early_at IS NOT NULL, cancelled_at IS NOT NULL
		  FROM series_pauses WHERE series_id = $1 ORDER BY created_at, from_date`, w.seriesID)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []pauseRow
	for rows.Next() {
		var p pauseRow
		if err := rows.Scan(&p.ID, &p.From, &p.BackOn, &p.EndedEarly, &p.Cancelled); err != nil {
			t.Fatal(err)
		}
		p.Live = !p.Cancelled
		out = append(out, p)
	}
	return out
}

// priyaRidesBetween lists Priya's S-17 rides with from <= local_date < to.
func (w *r3world) priyaRidesBetween(t *testing.T, from, to string) []r2Ride {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text FROM rides WHERE series_id = $1
		AND local_date >= $2::date AND local_date < $3::date ORDER BY pickup_at`, w.seriesID, from, to)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	rows.Close()
	var out []r2Ride
	for _, id := range ids {
		out = append(out, w.ride(t, id))
	}
	return out
}

func (w *r3world) expectNoPushes(t *testing.T, name string) {
	t.Helper()
	if got := w.pushTextsTo(name); len(got) != 0 {
		t.Errorf("%s got pushes %q, want none", name, got)
	}
}

// expectPushWith checks one push to name contains every substring.
func (w *r3world) expectPushWith(t *testing.T, name string, subs ...string) {
	t.Helper()
	for _, m := range w.Push.To(name) {
		txt := m.Title + " " + m.Body
		all := true
		for _, s := range subs {
			if !strings.Contains(txt, s) {
				all = false
				break
			}
		}
		if all {
			return
		}
	}
	t.Errorf("%s: no push containing all of %q; got %q", name, subs, w.pushTextsTo(name))
}

// eventsMentioning counts events of an entity whose type or data contains s.
func (w *r3world) eventsMentioning(t *testing.T, entityID, s string) int {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM events WHERE entity_id = $1
		AND (type ILIKE '%' || $2 || '%' OR data::text ILIKE '%' || $2 || '%')`, entityID, s)
}

// istDay is a date string n days after date.
func istDay(date string, n int) string {
	d, _ := time.ParseInLocation("2006-01-02", date, ist)
	return d.AddDate(0, 0, n).Format("2006-01-02")
}

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}
