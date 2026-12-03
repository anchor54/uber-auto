package integration

// Helpers for the R6+D6 "One-Time Rides" integration tests (r6_d6_*_test.go).
//
// ============================================================================
// CONTRACT FOR THE IMPLEMENTER (paths and JSON chosen by the R6+D6 test writer)
// ============================================================================
//
// Paths (rider session unless noted; a driver on a rider path gets 403
// riders_only, a rider on a driver path 403 drivers_only):
//   POST /v1/one-time-rides/quote                               one_time.quote
//        {"pickup": {lat,lng,label}, "drop": {...}, "when": "now"}
//        or {..., "when": "later", "pickup_at": RFC3339}
//        -> 200 {"distance_km", "trip_minutes", "ride_types": [
//             {"ride_type": "auto", "fare": 101, "min_away": 7 | null,
//              "none_nearby": false}, ...]}   one entry per ride type
//             (bike, auto, cab_hatchback, cab_sedan, cab_suv). min_away is the
//             nearest available driver's travel minutes (now only; null for
//             later); none_nearby true when a now-ride of that type has no
//             available driver (always false for later).
//        422 bad_time (under 1 hour, over 7 days, not on a 5-minute step)
//   POST /v1/one-time-rides                                      one_time.book
//        {"pickup","drop","ride_type","when": "now"|"later","pickup_at"
//         (later only), "payment_method": "upi"|"cash"}
//        -> 201 {"ride": <ride>, "offer": <offer>}  ride needs_driver
//        409 none_nearby (now), 409 active_one_time_exists (a now-ride of the
//        rider's is needs_driver or on_the_way), 422 bad_time
//   GET  /v1/rides/{id}                         ride.get (rider or its driver)
//        runs the pick first when the ride's offer is open and past
//        expires_at (open -> closing with a conditional update; one winner).
//        One-time ride objects add "kind": "one_time", "booked_for":
//        "now"|"later", "ride_type", "eta_minutes", "cancel_reason", "series_id": null, and after
//        completion "make_it_weekly": {"pickup", "drop", "ride_type",
//        "local_pickup_time"}. 403 forbidden, 404.
//   POST /v1/rides/{id}/cancel {"reason"?}                        ride.cancel
//        -> 200 the ride (cancelled). Reason needed once the driver has
//        arrived: 422 reason_required. Later rides under 1 hour before pickup:
//        409 too_close_to_pickup. Not cancellable (completed, failed,
//        cancelled...): 409 wrong_status. Cancelling while searching closes
//        the offer (status closed, outcome cancelled).
//   POST /v1/one-time-rides/{id}/retry                           one_time.retry
//        -> 201 {"ride": <new ride>, "offer": <round 1>}; 409 not_failed
//   PUT  /v1/driver/one-time-requests {"open": true|false}  one_time.switch
//        (driver) -> 200 {"open": bool, "requests_stop_at": RFC3339 | null}
//        409 not_eligible (not live / plan lapsed)
//   GET  /v1/driver/one-time-requests (driver) -> 200 {"open",
//        "requests_stop_at", "today": {"count", "received"}}
//   POST /v1/driver/location {"lat","lng","accuracy"} (driver) -> 204
//        ride.location without a ride, accepted while the switch is on;
//        overwrites driver_locations (ride_id null).
//   Drivers use the existing offer endpoints (GET /v1/offers, GET
//   /v1/offers/{id} — which also runs the pick when the window has passed —
//   mark-interested 409 offer_closed / 403 not_a_recipient, dismiss) and the
//   existing ride actions (/v1/driver/rides/{id}/arrived, start {} (HLD: no PIN step),
//   end, payment) and the rider's /paid and /rate.
//
// DB: rides.kind ('series','one_time'), pickup_lat/lng/label,
// drop_lat/lng/label, vehicle_type, cab_class, trip_minutes, booked_for
// ('now','later'), cancel_reason; offers.window_seconds (30|300),
// offers.radius_km (5/8/12 for now-rides, null for later); a one-time ride's
// offers are kind 'ride'. drivers.one_time_on, one_time_on_at.
//
// Seed testkit.WithSeed("r6") (also sets Env.Clock to Tue 24 Nov 2026 11:10:00
// IST; the tests set it again):
//   - config as always; the admin "Admin";
//   - riders Kavya (Kavya Nair), Priya (Priya Sharma), Ankit (Ankit Jain);
//   - live auto drivers, paid to 2026-12-31: Imran, Salma, Joseph, Farhan;
//     live bike driver Vijay (first names unique, any surname/phone/plate);
//   - one_time_on true for Imran, Salma, Farhan, Vijay; false for Joseph;
//   - driver_locations (ride_id null) recorded Tue 24 Nov 11:09:45 IST at the
//     r6Loc* points below: Imran 1.4 km, Salma 4 km, Joseph 1 km, Farhan
//     7 km (straight line, due south of the pickup), Vijay 1 km north;
//   - Priya's ACTIVE auto series, Koramangala -> Whitefield (seed places),
//     every day (weekdays 1..7) 17:30 outbound pickup_at, slots driven by
//     Imran;
//   - Ankit's ACTIVE auto series, HSR Layout -> Koramangala (seed places),
//     Mon-Fri 11:40, slots driven by Salma;
//   - Farhan, Joseph and Vijay have no regular rides. Rides may be left to
//     generate_rides (startR6 sweeps once at Tue 11:10).
//
// Radii and the seed's distances are straight line (haversine); travel
// minutes are straight line x 1.4 at the type's speed, rounded up
// (travel.MinutesBetween). Recipients of a now-ride round: eligible for the
// type, one_time_on, location under 2 minutes old, within the round's radius,
// no ride on_the_way, and travel to pickup + trip + travel from the drop-off
// to the next regular pickup + 10 minutes ends before that pickup.
//
// Pushes (substrings, read from notification_outbox payload title+body):
//   recipients now     "Ride now"  (+ "₹{fare}")
//   recipients later   "One-time ride"
//   picked driver      "You've got it" + "14th Main" / later "You'll pick up Kavya"
//   others interested  "went to another driver"
//   Kavya              "Imran is {n} min away" (HLD: no PIN) / later
//                      "Farhan will pick you up"
//   Kavya no driver    "No auto available right now" / later
//                      "couldn't find a driver for"
//   driver on cancel   "Kavya cancelled the ride"
//   switch off         "One-time rides switched off"
// Ride pushes carry data.ride_id (or data.offer_id of the ride's offer).
// ============================================================================

import (
	"context"
	"encoding/json"
	"math"
	"net/http"
		"strings"
	"testing"
	"time"

	"commute-backend/internal/seed"
	"commute-backend/internal/testkit"
	"commute-backend/internal/travel"
)

// ---------------------------------------------------------------- paths ----

const (
	pathR6Quote          = "/v1/one-time-rides/quote"
	pathR6Book           = "/v1/one-time-rides"
	pathR6Switch         = "/v1/driver/one-time-requests"
	pathR6DriverLocation = "/v1/driver/location"
)

func pathR6Ride(id string) string   { return "/v1/rides/" + id }
func pathR6Cancel(id string) string { return "/v1/rides/" + id + "/cancel" }
func pathR6Retry(id string) string  { return "/v1/one-time-rides/" + id + "/retry" }

// ---------------------------------------------------------------- pushes ---

const (
	pushR6RideNow     = "Ride now"
	pushR6OneTime     = "One-time ride"
	pushR6GotIt       = "You've got it"
	pushR6HeadTo      = "14th Main"
	pushR6YoullPick   = "You'll pick up Kavya"
	pushR6WentOther   = "went to another driver"
	pushR6ImranAway   = "Imran is"
	pushR6MinAway     = "min away"
	pushR6FarhanPicks = "Farhan will pick you up"
	pushR6NoAuto      = "No auto available right now"
	pushR6NoLater     = "couldn't find a driver for"
	pushR6Cancelled   = "Kavya cancelled the ride"
	pushR6SwitchOff   = "One-time rides switched off"
)

// ---------------------------------------------------------------- places ---

// SPEC-AMBIGUITY: the spec gives "14th Main, HSR Layout -> Forum Mall,
// Koramangala (6.8 km, about 22 minutes)" but no coordinates. These points are
// 4.61 km apart in a straight line: 6.45 km by road, 22 minutes by auto.
var (
	r6Pickup = place{Lat: 12.9116, Lng: 77.6389, Label: "14th Main, HSR Layout"}
	r6Drop   = place{Lat: 12.9420, Lng: 77.6080, Label: "Forum Mall, Koramangala"}

	r6LocImran  = travel.Point{Lat: 12.8990, Lng: 77.6389} // 1.40 km S
	r6LocSalma  = travel.Point{Lat: 12.8756, Lng: 77.6389} // 4.00 km S
	r6LocJoseph = travel.Point{Lat: 12.9026, Lng: 77.6389} // 1.00 km S
	r6LocFarhan = travel.Point{Lat: 12.8486, Lng: 77.6389} // 7.01 km S
	r6LocVijay  = travel.Point{Lat: 12.9206, Lng: 77.6389} // 1.00 km N
)

const r6Today = "2026-11-24"

func r6Pt(p place) travel.Point { return travel.Point{Lat: p.Lat, Lng: p.Lng} }

// r6Tue is a time on Tue 24 Nov 2026, IST.
func r6Tue(hh, mm, ss int) time.Time { return time.Date(2026, 11, 24, hh, mm, ss, 0, ist) }

// r6Day is a time on [day] Nov 2026 (day > 30 rolls into December), IST.
func r6Day(day, hh, mm, ss int) time.Time { return time.Date(2026, 11, day, hh, mm, ss, 0, ist) }

func r6Rule(t *testing.T, rideType string) (travel.FareRule, float64) {
	t.Helper()
	for _, rt := range seed.RideTypes {
		if rt.Type == rideType {
			return rt.Fare, rt.Speed
		}
	}
	t.Fatalf("no ride type %q in seed.RideTypes", rideType)
	return travel.FareRule{}, 0
}

func r6TripRoadKm() float64 { return travel.RoadKm(r6Pt(r6Pickup), r6Pt(r6Drop)) }

// r6Fare is the fare from the fare rules for HSR -> Forum Mall.
func r6Fare(t *testing.T, rideType string) int {
	t.Helper()
	rule, _ := r6Rule(t, rideType)
	return travel.Fare(rule, r6TripRoadKm())
}

// r6TripMinutes is the trip time at the type's speed.
func r6TripMinutes(t *testing.T, rideType string) int {
	t.Helper()
	_, speed := r6Rule(t, rideType)
	return travel.Minutes(r6TripRoadKm(), speed)
}

// r6Away is a driver's travel minutes from [from] to the pickup.
func r6Away(t *testing.T, from travel.Point, rideType string) int {
	t.Helper()
	_, speed := r6Rule(t, rideType)
	return travel.MinutesBetween(from, r6Pt(r6Pickup), speed)
}

// ---------------------------------------------------------------- world ----

type r6world struct {
	*r2world
	since int64 // outbox rows with seq <= since are ignored
}

// startR6 starts the "r6" seed at Tue 24 Nov 11:10:00 IST, sweeps once (rides
// for today exist), forgets pushes and checks the seed.
func startR6(t *testing.T, opts ...testkit.Option) *r6world {
	t.Helper()
	w := &r6world{r2world: &r2world{start(t, append([]testkit.Option{testkit.WithSeed("r6")}, opts...)...)}}
	w.Clock.Set(r6Tue(11, 10, 0))
	w.Sweep(t)
	w.Push.Reset()
	w.resetOutbox(t)

	for _, n := range []string{"Imran", "Salma", "Farhan", "Vijay"} {
		if !w.oneTimeOn(t, n) {
			t.Fatalf("seed r6: %s's one_time_on is false, want true", n)
		}
	}
	if w.oneTimeOn(t, "Joseph") {
		t.Fatalf("seed r6: Joseph's one_time_on is true, want false")
	}
	for n, p := range map[string]travel.Point{"Imran": r6LocImran, "Salma": r6LocSalma, "Joseph": r6LocJoseph,
		"Farhan": r6LocFarhan, "Vijay": r6LocVijay} {
		var lat, lng float64
		var at time.Time
		w.one(t, `SELECT lat, lng, recorded_at FROM driver_locations WHERE driver_id = $1`, []any{w.uid(n)}, &lat, &lng, &at)
		if math.Abs(lat-p.Lat) > 1e-4 || math.Abs(lng-p.Lng) > 1e-4 || !at.Equal(r6Tue(11, 9, 45)) {
			t.Fatalf("seed r6: %s's location (%v, %v) at %s, want (%v, %v) at 11:09:45 IST", n, lat, lng, at.In(ist), p.Lat, p.Lng)
		}
	}
	if r := w.ride(t, w.r6RegularRide(t, "Imran", r6Today)); !r.time(t, "pickup_at").Equal(r6Tue(17, 30, 0)) || r.str("status") != "assigned" {
		t.Fatalf("seed r6: Imran's next regular ride %v, want assigned at 17:30 today", r)
	}
	if r := w.ride(t, w.r6RegularRide(t, "Salma", r6Today)); !r.time(t, "pickup_at").Equal(r6Tue(11, 40, 0)) || r.str("status") != "assigned" {
		t.Fatalf("seed r6: Salma's next regular ride %v, want assigned at 11:40 today", r)
	}
	if n := w.count(t, `SELECT count(*) FROM rides WHERE driver_id IN ($1, $2, $3)`, w.uid("Farhan"), w.uid("Joseph"), w.uid("Vijay")); n != 0 {
		t.Fatalf("seed r6: Farhan, Joseph and Vijay must have no rides; found %d", n)
	}
	return w
}

// r6RegularRide is a driver's first series ride on a date.
func (w *r6world) r6RegularRide(t *testing.T, driver, date string) string {
	t.Helper()
	var id string
	if err := w.DB.QueryRow(ctx(), `SELECT id::text FROM rides WHERE driver_id = $1 AND local_date = $2::date
		AND series_id IS NOT NULL ORDER BY pickup_at LIMIT 1`, w.uid(driver), date).Scan(&id); err != nil {
		t.Fatalf("no regular ride of %s on %s: %v", driver, date, err)
	}
	return id
}

func (w *r6world) oneTimeOn(t *testing.T, driver string) bool {
	t.Helper()
	var on bool
	w.one(t, `SELECT one_time_on FROM drivers WHERE user_id = $1`, []any{w.uid(driver)}, &on)
	return on
}

// ---------------------------------------------------------------- HTTP -----

func r6NowBody(rideType string) map[string]any {
	return map[string]any{"pickup": r6Pickup, "drop": r6Drop, "ride_type": rideType, "when": "now", "payment_method": "upi"}
}

func r6LaterBody(rideType string, at time.Time) map[string]any {
	return map[string]any{"pickup": r6Pickup, "drop": r6Drop, "ride_type": rideType, "when": "later",
		"pickup_at": at.UTC().Format(time.RFC3339), "payment_method": "upi"}
}

func (w *r6world) book(t *testing.T, rider string, body map[string]any) *testkit.Resp {
	t.Helper()
	return w.as(t, rider).Do(t, http.MethodPost, pathR6Book, body)
}

// bookOK books and returns the new ride's id and the ride object.
func (w *r6world) bookOK(t *testing.T, rider string, body map[string]any) (string, map[string]any) {
	t.Helper()
	r := w.book(t, rider, body)
	expectStatus(t, r, http.StatusCreated, http.StatusOK)
	ride := rideObjOf(t, r)
	id := strOf(ride, "id")
	if id == "" {
		t.Fatalf("book: no ride id in %s", r.Body)
	}
	return id, ride
}

// bookNow books Kavya's auto now.
func (w *r6world) bookNow(t *testing.T) string {
	t.Helper()
	id, _ := w.bookOK(t, "Kavya", r6NowBody("auto"))
	return id
}

func (w *r6world) quote(t *testing.T, rider string, body map[string]any) *testkit.Resp {
	t.Helper()
	return w.as(t, rider).Do(t, http.MethodPost, pathR6Quote, body)
}

// quoteTypes reads a quote's ride types keyed by ride_type.
func quoteTypes(t *testing.T, r *testkit.Resp) map[string]map[string]any {
	t.Helper()
	v, ok := findKey(anyJSON(t, r), "ride_types")
	l, _ := v.([]any)
	if !ok || len(l) == 0 {
		t.Fatalf("quote has no ride_types: %s", r.Body)
	}
	out := map[string]map[string]any{}
	for _, e := range l {
		m, _ := e.(map[string]any)
		k := strOf(m, "ride_type")
		if k == "" {
			k = strOf(m, "vehicle_type")
		}
		out[k] = m
	}
	return out
}

// getRide is ride.get as [who]; it may run the pick.
func (w *r6world) getRide(t *testing.T, who, id string) map[string]any {
	t.Helper()
	r := w.as(t, who).Do(t, http.MethodGet, pathR6Ride(id), nil)
	expectStatus(t, r, http.StatusOK)
	return rideObjOf(t, r)
}

func (w *r6world) cancel(t *testing.T, who, id string, body map[string]any) *testkit.Resp {
	t.Helper()
	if body == nil {
		body = map[string]any{}
	}
	return w.as(t, who).Do(t, http.MethodPost, pathR6Cancel(id), body)
}

func (w *r6world) setSwitch(t *testing.T, driver string, open bool) *testkit.Resp {
	t.Helper()
	return w.as(t, driver).Do(t, http.MethodPut, pathR6Switch, map[string]any{"open": open})
}

// sendLocation posts the driver's position (no ride) at the current clock.
func (w *r6world) sendLocation(t *testing.T, driver string, p travel.Point) {
	t.Helper()
	r := w.as(t, driver).Do(t, http.MethodPost, pathR6DriverLocation, map[string]any{"lat": p.Lat, "lng": p.Lng, "accuracy": 10})
	expectStatus(t, r, http.StatusNoContent, http.StatusOK)
}

// ---------------------------------------------------------------- offers ---

type r6Offer struct {
	ID, Kind, Status, Outcome string
	Round, WindowSeconds      int
	RadiusKm                  *float64
	OpenedAt, ExpiresAt       time.Time
}

// offersOf lists a ride's offers, oldest first, with the R6 columns.
func (w *r6world) offersOf(t *testing.T, rideID string) []r6Offer {
	t.Helper()
	rows, err := w.DB.Query(ctx(), `SELECT id::text, kind::text, status::text, coalesce(outcome::text, ''), round,
		window_seconds, radius_km::float8, opened_at, expires_at FROM offers WHERE ride_id = $1 ORDER BY opened_at, round`, rideID)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []r6Offer
	for rows.Next() {
		var o r6Offer
		if err := rows.Scan(&o.ID, &o.Kind, &o.Status, &o.Outcome, &o.Round, &o.WindowSeconds, &o.RadiusKm, &o.OpenedAt, &o.ExpiresAt); err != nil {
			t.Fatal(err)
		}
		out = append(out, o)
	}
	return out
}

// liveOffer is the ride's single open (or closing) offer.
func (w *r6world) liveOffer(t *testing.T, rideID string) r6Offer {
	t.Helper()
	var live []r6Offer
	all := w.offersOf(t, rideID)
	for _, o := range all {
		if o.Status == "open" || o.Status == "closing" {
			live = append(live, o)
		}
	}
	if len(live) != 1 {
		t.Fatalf("ride %s: %d live offers, want 1: %+v", rideID, len(live), all)
	}
	return live[0]
}

func (w *r6world) expectNoLiveOffer(t *testing.T, rideID string) {
	t.Helper()
	for _, o := range w.offersOf(t, rideID) {
		if o.Status == "open" || o.Status == "closing" {
			t.Errorf("ride %s: offer %s still %s", rideID, o.ID, o.Status)
		}
	}
}

func (w *r6world) expectNowRound(t *testing.T, o r6Offer, round int, radius float64) {
	t.Helper()
	if o.Kind != "ride" || o.Round != round || o.WindowSeconds != 30 || o.RadiusKm == nil || *o.RadiusKm != radius {
		t.Errorf("offer %+v (radius %v), want kind ride, round %d, 30 s, radius %v km", o, o.RadiusKm, round, radius)
	}
	if d := o.ExpiresAt.Sub(o.OpenedAt); d != 30*time.Second {
		t.Errorf("offer round %d window %s, want 30s", round, d)
	}
}

// pickedCount is how many recipients were picked across the ride's offers.
func (w *r6world) pickedCount(t *testing.T, rideID string) int {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM offer_recipients r JOIN offers o ON o.id = r.offer_id
		WHERE o.ride_id = $1 AND r.result = 'picked'`, rideID)
}

// ---------------------------------------------------------------- outbox ---

type r6Msg struct {
	Kind, Title, Body string
	Data              map[string]string
}

func (w *r6world) resetOutbox(t *testing.T) {
	t.Helper()
	w.one(t, `SELECT coalesce(max(seq), 0) FROM notification_outbox`, nil, &w.since)
}

// outbox lists the messages written for [name] since the last reset (sent or not).
func (w *r6world) outbox(t *testing.T, name string) []r6Msg {
	t.Helper()
	rows, err := w.DB.Query(context.Background(), `SELECT kind, payload::text FROM notification_outbox
		WHERE user_id = $1 AND seq > $2 ORDER BY seq`, w.uid(name), w.since)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var out []r6Msg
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
		out = append(out, r6Msg{Kind: kind, Title: p.Title, Body: p.Body, Data: p.Data})
	}
	return out
}

// outboxCount counts [name]'s messages containing every substring; when
// rideID is set, only those about that ride (data.ride_id or one of its offers).
func (w *r6world) outboxCount(t *testing.T, name, rideID string, subs ...string) int {
	t.Helper()
	offers := map[string]bool{}
	if rideID != "" {
		for _, o := range w.offersOf(t, rideID) {
			offers[o.ID] = true
		}
	}
	n := 0
next:
	for _, m := range w.outbox(t, name) {
		text := m.Title + " " + m.Body
		for _, s := range subs {
			if !strings.Contains(text, s) {
				continue next
			}
		}
		if rideID != "" && m.Data["ride_id"] != rideID && !offers[m.Data["offer_id"]] {
			continue
		}
		n++
	}
	return n
}

// expectOutbox checks the count of matching messages (want < 0: at least one).
func (w *r6world) expectOutbox(t *testing.T, name, rideID string, want int, subs ...string) {
	t.Helper()
	got := w.outboxCount(t, name, rideID, subs...)
	if (want < 0 && got == 0) || (want >= 0 && got != want) {
		var all []string
		for _, m := range w.outbox(t, name) {
			all = append(all, m.Title+" | "+m.Body+" "+m.Data["ride_id"])
		}
		t.Errorf("%s: %d messages with %q (ride %s), want %d (-1 = some); all: %q", name, got, subs, rideID, want, all)
	}
}

// ---------------------------------------------------------------- checks ---

func r6Near(t *testing.T, what string, got, want time.Time, tol time.Duration) {
	t.Helper()
	if d := got.Sub(want); d > tol || d < -tol {
		t.Errorf("%s = %s, want %s (±%s)", what, got.In(ist).Format("15:04:05"), want.In(ist).Format("15:04:05"), tol)
	}
}

// expectNowAssigned checks a now-ride was assigned to [driver] at [pickedAt]:
// on_the_way, pickup_at = pickedAt + travel, busy_until = pickup + trip + 10
// min. HLD: no PIN step, so no PIN is checked.
func (w *r6world) expectNowAssigned(t *testing.T, rideID, driver string, from travel.Point, pickedAt time.Time) r2Ride {
	t.Helper()
	r := w.ride(t, rideID)
	if r.str("status") != "on_the_way" || r.str("driver_id") != w.uid(driver) {
		t.Fatalf("ride %s: %s with %s, want on_the_way with %s", rideID, r.str("status"), w.driverName(t, r.str("driver_id")), driver)
	}
	// SPEC-AMBIGUITY: "pickup_at = now + the driver's travel" — whole minutes
	// of travel; seconds may be kept or dropped, so ±1 minute.
	pickup := pickedAt.Add(time.Duration(r6Away(t, from, "auto")) * time.Minute)
	r6Near(t, "pickup_at", r.time(t, "pickup_at"), pickup, time.Minute)
	r6Near(t, "busy_until", r.time(t, "busy_until"), r.time(t, "pickup_at").Add(time.Duration(r6TripMinutes(t, "auto")+10)*time.Minute), time.Minute)
	if r.null("on_the_way_at") {
		t.Errorf("ride %s: on_the_way_at not set", rideID)
	}
	return r
}

// failNowRide lets three 30-second rounds pass with no interest (each closed by
// Kavya's ride.get) and checks the ride failed.
func (w *r6world) failNowRide(t *testing.T, rideID string) {
	t.Helper()
	for i := 0; i < 3; i++ {
		w.Advance(t, 31*time.Second)
		w.getRide(t, "Kavya", rideID)
	}
	if r := w.ride(t, rideID); r.str("status") != "failed" || r.str("fail_reason") != "no_driver" {
		t.Fatalf("ride %s: %s / %s after 3 empty rounds, want failed / no_driver", rideID, r.str("status"), r.str("fail_reason"))
	}
}

// activeRidesOverlapping counts a driver's assigned/on_the_way rides
// overlapping [from, to).
func (w *r6world) activeRidesOverlapping(t *testing.T, driver string, from, to time.Time) int {
	t.Helper()
	return w.count(t, `SELECT count(*) FROM rides WHERE driver_id = $1 AND status IN ('assigned', 'on_the_way')
		AND tstzrange(pickup_at, busy_until) && tstzrange($2, $3)`, w.uid(driver), from, to)
}
