package integration

// Helpers for the R4+D4 "Driver Can't Make It and Time Off" integration tests
// (r4_d4_*_test.go).
//
// ============================================================================
// CONTRACT FOR THE IMPLEMENTER (paths and JSON chosen by the R4+D4 test writer)
// ============================================================================
//
// HLD decisions applied (override older spec text):
//   - driver availability = weekly day off and leave only.
//   - driver can't make it -> system-started one-ride offers to free pool
//     drivers: every eligible driver (live, paid, vehicle type) except the one
//     who gave the ride up, 5-minute window, shuffle -> lock driver -> lock
//     ride -> re-check (still needs a driver, eligible, clash incl. day off
//     and LEAVE), up to 3 rounds; no new round once pickup is less than 10
//     minutes away -> failed (fail_reason no_driver).
//   - leave given in advance: rides on those dates that exist and are
//     assigned and more than 15 minutes away -> needs_driver, driver_id null,
//     one one-ride offer each (offers.reason = 'leave'); later-generated rides
//     on leave dates are created needs_driver with an offer.
//   - every schedule change locks the driver row first, then series / ride;
//     the overlap exclusion constraint is the backstop.
//   - leave days count as clashes everywhere: R1's series pick, R3's fit
//     checks (unskip, change-time), every offer pick.
//
// Seed: testkit.WithSeed("r4") = the "r2" seed PLUS
//   - Ravi's weekly day off = 7 (SUN), day_off_set = true;
//   - Kavya's ACTIVE series, Wednesdays 09:00 outbound (pickup_at), driven by
//     Anil (HSR Layout -> Koramangala as in seed.Spec's Kavya series, start
//     on or before 4 Nov), so Anil has a Wed 09:00 ride that clashes with
//     Priya's Wed 08:30 (drop 09:21);
//   - no rides rows (generate_rides makes them). Tests set the clock to
//     Mon 16 Nov 2026 21:00 IST and sweep once (rides to 30 Nov).
//
// Paths (driver session for /v1/driver/...; a rider gets 403 drivers_only;
// a driver calling rider paths gets 403 riders_only):
//   POST   /v1/driver/leave/preview  {"from_date","to_date"}     leave.preview
//          -> 200 {"from_date","to_date","ride_count": n,
//             "riders": [{"rider_id","name","rides": [{"ride_id","local_date",
//             "local_pickup_time"}]}]}  nothing saved; 422 bad_range
//   POST   /v1/driver/leave          {"from_date","to_date"}     leave.add
//          -> 201 {"leave": <leave>, "rides": [<ride>...], "offers": [...]}
//             422 bad_range (from in the past, to < from, more than 30 days
//             inclusive), 409 leave_overlaps (with the existing leave as state)
//   GET    /v1/driver/leave                                      leave.list
//          -> 200 {"leaves": [<leave>...]} current and future, not cancelled
//   DELETE /v1/driver/leave/{id}                       leave.change (cancel)
//   POST   /v1/driver/leave/{id}/change {"to_date"} | {"cancel": true}
//                                                   leave.change (shorten)
//          -> 200 {"leave": <leave>, "rides_returned": [ride ids],
//             "rides_covered": [ride ids], "rides_still_open": [ride ids]}
//             409 already_ended (cancelled already, or over)
//   <leave> = {"id","from_date","to_date","cancelled_at","rides": [{"ride_id",
//             "rider_name","local_date","local_pickup_time",
//             "cover_status": "finding"|"covered"|"no_cover",
//             "cover": {"name", ...} | null}]}
//   GET    /v1/driver/regular-days                         regular_days.get
//          -> 200 {"day_off": 1..7|null, "riders": [{"rider_id","name",
//             "series_id","slots": [{"slot_id","weekday","direction",
//             "local_pickup_time"}]}]}
//   POST   /v1/driver/slots/{slot_id}/release/preview  slot.release.preview
//          -> 200 {"slot_id", "rides": [<ride>...]}  (rides to be re-offered)
//   POST   /v1/driver/slots/{slot_id}/release                  slot.release
//          -> 200 {"slot": <slot, driver_id null>, "offer": <slot offer>}
//             409 not_your_slot
//   POST   /v1/driver/day-off/preview {"day_off": 1..7|null}  day_off.preview
//          -> 200 {"day_off", "slots": [{"slot_id","series_id","rider_name",
//             "weekday","local_pickup_time"}]}
//   POST   /v1/driver/day-off/change  {"day_off": 1..7|null}   day_off.change
//          -> 200 {"driver": <driver>, "slots_released": [slot ids],
//             "offers": [...]}
//   (PUT /v1/driver/day-off stays D1's sign-up-only setter: 409 locked.)
//   Offers: the D2 endpoints /v1/offers[/{id}[/mark-interested|
//   /withdraw-interest|/dismiss]]; a driver who is not a recipient of a
//   one-ride offer gets 403 not_a_recipient on mark-interested.
//   Rider: GET /v1/rides/next ride objects gain "is_cover" (bool),
//   "finding" (bool, an offer is running for it) and
//   "regular_driver_next_date" (YYYY-MM-DD, when is_cover).
//
// DB: driver_leave (id, driver_id, from_date, to_date, created_at,
// changed_at, cancelled_at); offers.reason ('leave','gave_up',
// 'no_on_my_way','rider_change','no_slot_driver','slot_released',
// 'day_off_change'), offers.closing_at; rides.is_cover; recipient results
// picked / not_picked / clashed / withdrew / ineligible.
//
// Pushes (substrings checked):
//   Priya  leave        "Ravi is off on Wednesday" + "finding you another driver"
//          cover found  "Suresh" + "will pick you up"
//          failed       "couldn't find a driver"
//          leave undone "Ravi is driving you after all"
//   drivers offer round 1 "One ride"; later rounds "Still open"
//   cover  "You're covering Priya"; lost "went to another driver"
//   Ravi   "Suresh is covering your" (+ "Priya")
//   interested driver when the rider skips: "no longer needs this ride"
//   slot release / day-off change, rider: a push naming the weekday
//   ("Wednesday" / "Friday").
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
	pathD4Leave          = "/v1/driver/leave"
	pathD4LeavePreview   = "/v1/driver/leave/preview"
	pathD4RegularDays    = "/v1/driver/regular-days"
	pathD4DayOffPreview  = "/v1/driver/day-off/preview"
	pathD4DayOffChange   = "/v1/driver/day-off/change"
	pathD4D1DayOffSetter = "/v1/driver/day-off"
)

func pathD4LeaveID(id string) string     { return "/v1/driver/leave/" + id }
func pathD4LeaveChange(id string) string { return "/v1/driver/leave/" + id + "/change" }
func pathD4SlotRelease(slotID string) string {
	return "/v1/driver/slots/" + slotID + "/release"
}
func pathD4SlotReleasePreview(slotID string) string { return pathD4SlotRelease(slotID) + "/preview" }

// ---------------------------------------------------------------- pushes ---

const (
	pushR4OffWed       = "Ravi is off on Wednesday"
	pushR4FindingYou   = "finding you another driver"
	pushR4WillPick     = "will pick you up"
	pushR4CouldntFind  = "couldn't find a driver"
	pushR4AfterAll     = "Ravi is driving you after all"
	pushR4OneRide      = "One ride"
	pushR4StillOpen    = "Still open"
	pushR4Covering     = "You're covering Priya"
	pushR4IsCovering   = "is covering your"
	pushR4NoLongerNeed = "no longer needs this ride"
)

// Wednesday 18 Nov, the running example's leave day.
const wed18 = "2026-11-18"

// ---------------------------------------------------------------- world ----

type r4world struct {
	*r3world
	ankitSeries, kavyaSeries string
}

// startR4 starts the "r4" seed, sets the clock to Mon 16 Nov 21:00 IST,
// generates rides (to 30 Nov) and forgets the pushes.
func startR4(t *testing.T, opts ...testkit.Option) *r4world {
	t.Helper()
	w2 := &r2world{start(t, append([]testkit.Option{testkit.WithSeed("r4")}, opts...)...)}
	w := &r4world{r3world: &r3world{r2world: w2}}
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Priya")}, &w.seriesID)
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1`, []any{w.uid("Ankit")}, &w.ankitSeries)
	w.one(t, `SELECT id::text FROM series WHERE rider_id = $1 AND status = 'active'`, []any{w.uid("Kavya")}, &w.kavyaSeries)
	var dayOff *int
	w.one(t, `SELECT day_off FROM drivers WHERE user_id = $1`, []any{w.uid("Ravi")}, &dayOff)
	if dayOff == nil || *dayOff != 7 {
		t.Fatalf("seed r4: Ravi's day off is %v, want 7 (SUN)", dayOff)
	}
	ks := w.slots(t, w.kavyaSeries)
	if len(ks) != 1 || ks[0].Weekday != 3 || ks[0].PickupTime != "09:00" || ks[0].DriverID != w.uid("Anil") {
		t.Fatalf("seed r4: Kavya's series slots %+v, want one Wednesday 09:00 slot driven by Anil", ks)
	}
	w.setAt(16, 21, 0)
	w.Sweep(t)
	w.Push.Reset()
	if r := w.ride(t, w.rideOn(t, "Kavya", wed18)); r.str("status") != "assigned" || r.str("driver_id") != w.uid("Anil") {
		t.Fatalf("seed r4: Kavya's Wed 18 ride %v, want assigned to Anil", r)
	}
	return w
}

// priyaWed / ankitWed are the two rides of Ravi's on Wed 18 Nov.
func (w *r4world) priyaWed(t *testing.T) string { return w.rideOn(t, "Priya", wed18) }
func (w *r4world) ankitWed(t *testing.T) string { return w.rideOn(t, "Ankit", wed18) }

func (w *r4world) seriesSlotID(t *testing.T, seriesID string, weekday int) string {
	t.Helper()
	var id string
	w.one(t, `SELECT id::text FROM series_slots WHERE series_id = $1 AND weekday = $2 AND direction = 'outbound'`,
		[]any{seriesID, weekday}, &id)
	return id
}

func (w *r4world) slotDriver(t *testing.T, slotID string) string {
	t.Helper()
	var d string
	w.one(t, `SELECT coalesce(driver_id::text, '') FROM series_slots WHERE id = $1`, []any{slotID}, &d)
	return d
}

// ridesOfSlot lists a slot's rides with local_date >= from, in pickup order.
func (w *r4world) ridesOfSlot(t *testing.T, slotID, from string) []r2Ride {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text FROM rides WHERE slot_id = $1 AND local_date >= $2::date
		ORDER BY pickup_at`, slotID, from)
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

// offerCol reads one offers column (by name, via row_to_json) as text.
func (w *r4world) offerCol(t *testing.T, offerID, col string) string {
	t.Helper()
	var js string
	w.one(t, `SELECT row_to_json(o)::text FROM offers o WHERE id = $1`, []any{offerID}, &js)
	m := r2Ride{}
	if err := json.Unmarshal([]byte(js), &m); err != nil {
		t.Fatal(err)
	}
	if _, ok := m[col]; !ok {
		t.Errorf("offers has no column %q", col)
	}
	return m.str(col)
}

func (w *r4world) offer(t *testing.T, offerID string) offerRow {
	t.Helper()
	var o offerRow
	w.one(t, `SELECT id::text, kind::text, status::text, coalesce(outcome::text, ''), round, opened_at, expires_at
		FROM offers WHERE id = $1`, []any{offerID}, &o.ID, &o.Kind, &o.Status, &o.Outcome, &o.Round, &o.OpenedAt, &o.ExpiresAt)
	return o
}

// latestRideOffer is the ride's newest one-ride offer.
func (w *r4world) latestRideOffer(t *testing.T, rideID string) offerRow {
	t.Helper()
	offs := w.rideOffers(t, rideID)
	if len(offs) == 0 {
		t.Fatalf("ride %s has no offers", rideID)
	}
	return offs[len(offs)-1]
}

// openSlotOffer returns the slot's single open slot offer.
func (w *r4world) openSlotOffer(t *testing.T, slotID string) offerRow {
	t.Helper()
	var open []offerRow
	for _, o := range w.slotOffers(t, slotID) {
		if o.Status == "open" {
			open = append(open, o)
		}
	}
	if len(open) != 1 {
		t.Fatalf("slot %s: %d open slot offers, want 1: %+v", slotID, len(open), w.slotOffers(t, slotID))
	}
	return open[0]
}

// everRecipient reports whether driver has a recipient row on any offer of the ride.
func (w *r4world) everRecipient(t *testing.T, rideID, driver string) bool {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM offer_recipients r JOIN offers o ON o.id = r.offer_id
		WHERE o.ride_id = $1 AND r.driver_id = $2`, rideID, w.uid(driver)) > 0
}

// expectAssigned checks a ride is assigned to driver with the given is_cover.
func (w *r4world) expectAssigned(t *testing.T, rideID, driver string, cover bool) {
	t.Helper()
	r := w.ride(t, rideID)
	if r.str("status") != "assigned" || r.str("driver_id") != w.uid(driver) {
		t.Errorf("ride %s (%s): %s / %s, want assigned to %s", rideID, r.str("local_date"), r.str("status"),
			w.driverName(t, r.str("driver_id")), driver)
	}
	if got := r.boolean("is_cover"); got != cover {
		t.Errorf("ride %s (%s): is_cover %v, want %v", rideID, r.str("local_date"), got, cover)
	}
}

func (w *r4world) expectNeedsDriver(t *testing.T, rideID string) {
	t.Helper()
	r := w.ride(t, rideID)
	if r.str("status") != "needs_driver" || !r.null("driver_id") {
		t.Errorf("ride %s (%s): %s / driver %q, want needs_driver with no driver", rideID, r.str("local_date"),
			r.str("status"), r.str("driver_id"))
	}
}

// ---------------------------------------------------------------- HTTP -----

func leaveBody(from, to string) map[string]any { return map[string]any{"from_date": from, "to_date": to} }

func (w *r4world) leaveAdd(t *testing.T, driver, from, to string) *testkit.Resp {
	t.Helper()
	return w.as(t, driver).Do(t, http.MethodPost, pathD4Leave, leaveBody(from, to))
}

// leaveAddOK takes leave and returns the leave id and the response.
func (w *r4world) leaveAddOK(t *testing.T, driver, from, to string) (string, map[string]any) {
	t.Helper()
	r := w.leaveAdd(t, driver, from, to)
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	m := r.Map(t)
	return leaveIDOf(t, m), m
}

func leaveIDOf(t *testing.T, m map[string]any) string {
	t.Helper()
	if l, ok := m["leave"].(map[string]any); ok {
		if id, _ := l["id"].(string); id != "" {
			return id
		}
	}
	if id, _ := m["id"].(string); id != "" {
		return id
	}
	t.Fatalf("no leave id in %v", m)
	return ""
}

func (w *r4world) leaveCancel(t *testing.T, driver, id string) *testkit.Resp {
	t.Helper()
	return w.as(t, driver).Do(t, http.MethodDelete, pathD4LeaveID(id), nil)
}

func (w *r4world) leaveShorten(t *testing.T, driver, id, to string) *testkit.Resp {
	t.Helper()
	return w.as(t, driver).Do(t, http.MethodPost, pathD4LeaveChange(id), map[string]any{"to_date": to})
}

// leaveRide finds a ride's entry (by ride_id) in GET /v1/driver/leave.
func (w *r4world) leaveRide(t *testing.T, driver, rideID string) map[string]any {
	t.Helper()
	r := w.as(t, driver).Do(t, http.MethodGet, pathD4Leave, nil)
	expectStatus(t, r, http.StatusOK)
	var found map[string]any
	var walk func(v any)
	walk = func(v any) {
		switch x := v.(type) {
		case map[string]any:
			if s, _ := x["ride_id"].(string); s == rideID && found == nil {
				found = x
				return
			}
			for _, e := range x {
				walk(e)
			}
		case []any:
			for _, e := range x {
				walk(e)
			}
		}
	}
	walk(anyJSON(t, r))
	if found == nil {
		t.Fatalf("leave.list has no entry for ride %s: %s", rideID, r.Body)
	}
	return found
}

// idsUnder reads a list of ride ids (strings, or objects with "id"/"ride_id")
// under key anywhere in m.
func idsUnder(m map[string]any, key string) []string {
	v, ok := findKey(m, key)
	if !ok {
		return nil
	}
	l, _ := v.([]any)
	var out []string
	for _, e := range l {
		switch x := e.(type) {
		case string:
			out = append(out, x)
		case map[string]any:
			if s, _ := x["ride_id"].(string); s != "" {
				out = append(out, s)
			} else if s, _ := x["id"].(string); s != "" {
				out = append(out, s)
			}
		}
	}
	return out
}

// pushesAbout counts pushes to name containing substr whose data names the
// ride (ride_id) or one of its offers (offer_id).
func (w *r4world) pushesAbout(t *testing.T, name, substr, rideID string) int {
	t.Helper()
	offers := map[string]bool{}
	for _, o := range w.rideOffers(t, rideID) {
		offers[o.ID] = true
	}
	n := 0
	for _, m := range w.Push.To(name) {
		if !strings.Contains(m.Title+" "+m.Body, substr) {
			continue
		}
		if m.Data["ride_id"] == rideID || offers[m.Data["offer_id"]] {
			n++
		}
	}
	return n
}

// closeRide moves the clock 5 minutes (one one-ride window) and sweeps.
func (w *r4world) closeRide(t *testing.T) {
	t.Helper()
	w.Advance(t, 5*time.Minute)
	w.Sweep(t)
}

// lapse makes drivers ineligible (subscription ended before today).
func (w *r4world) lapse(t *testing.T, names ...string) {
	t.Helper()
	for _, n := range names {
		w.exec(t, `UPDATE drivers SET subscription_until = '2026-11-01' WHERE user_id = $1`, w.uid(n))
	}
}

// resetWed puts Ravi back on Priya's and Ankit's Wed 18 rides with no offers
// and no leave (for loops).
func (w *r4world) resetWed(t *testing.T, ids ...string) {
	t.Helper()
	for _, id := range ids {
		w.exec(t, `DELETE FROM offers WHERE ride_id = $1`, id)
		w.exec(t, `UPDATE rides SET status = 'assigned', driver_id = $2, is_cover = false, previous_driver_id = NULL,
			skip_reason = NULL, rider_changed = false, fail_reason = NULL, failed_at = NULL, version = version + 1
			WHERE id = $1`, id, w.uid("Ravi"))
	}
	w.exec(t, `DELETE FROM driver_leave WHERE driver_id = $1`, w.uid("Ravi"))
	w.Push.Reset()
}
