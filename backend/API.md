# ride-api endpoints (R1 + D2 + D1 + R2 + D3 + R3 + R4 + D4 + R6 + D6 + D5)

JSON in and out, `snake_case`. Times are UTC RFC 3339 (`2026-11-19T04:45:00Z`); dates are
`YYYY-MM-DD` in the series' zone (Asia/Kolkata); local clock times are `HH:MM`. Weekdays are ISO:
1 = Monday … 7 = Sunday. Ids are UUIDs.

Signed-in calls send `Authorization: Bearer <token>`.

**Errors** are always

```json
{ "code": "offer_closed", "message": "This request has closed.", "state": { … } }
```

where `state` is the object as it is now (the offer, the series), or `null`, so the app can redraw
without another call.

| Status | Codes |
|---|---|
| 400 | `invalid_request`, `bad_request`, `invalid_phone`, `invalid_code` |
| 401 | `unauthorized`, `code_expired`, `invalid_code` |
| 403 | `riders_only`, `drivers_only`, `admins_only`, `not_a_recipient`, `forbidden` (not your series or ride), `not_eligible`, `not_a_driver`, `not_your_path` |
| 404 | `not_found`, `not_registered` |
| 409 | `too_close_to_pickup`, `needs_confirmation`, `not_rider_skipped`, `pause_exists`, `no_pause`, `already_started`, `offer_closed`, `already_assigned`, `not_retryable`, `phone_in_use_as_rider`, `already_registered`, `locked`, `not_uploaded`, `plate_in_use`, `incomplete`, `wrong_status`, `not_approved`, `already_claimed`, `items_not_verified`, `too_early`, `too_soon`, `too_late`, `ride_reassigned`, `leave_overlaps`, `already_ended`, `not_your_slot`, `not_started`, `not_completed`, `not_on_the_way`, `already_sent`, `already_rated`, `none_nearby`, `active_one_time_exists`, `not_failed`, `one_time_off`, `not_eligible` (one-time switch) |
| 422 | `bad_time`, `bad_range`, `bad_date`, `bad_direction`, `ride_type_not_allowed`, `start_too_soon`, `invalid_time`, `invalid_name`, `city_not_served`, `terms_not_accepted`, `bad_kind`, `bad_content_type`, `bad_upi`, `bad_vehicle_type`, `bad_cab_class`, `bad_plate`, `bad_year`, `bad_weekday`, `bad_period`, `bad_decision`, `reason_required`, `bad_mark`, `bad_stars`, `bad_ride_type`, `bad_payment_method` |
| 429 | `resend_too_soon`, `too_many_codes`, `too_many_attempts` |

## Sign-in (unchanged flow: phone + code; dev builds use `123456`)

### `POST /v1/auth/otp` → 204
`{ "phone": "9000000101" }`. Sends a code. Riders and drivers both use it.

### `POST /v1/auth/verify` → 200
`{ "phone": "9000000101", "code": "123456" }` →
```json
{ "token": "…", "user": { "id": "…", "phone": "9000000101", "role": "rider", "name": "Priya Sharma" } }
```
A known number signs in with its role (rider, driver or admin); a new number becomes a rider.
The admin tool signs in here (users.role = `admin`).

### `POST /v1/driver/auth/otp` → 204, `POST /v1/driver/auth/verify` → 200 (D1 auth.start / auth.verify)
The driver app's sign-in. Any number gets a code. Verify returns
`{ "token", "user": { … }, "driver_exists": false }` and always a **driver** session: a new number
gets a `users` row (role driver) and no driver profile until `POST /v1/driver/signup`. A rider's
number also gets a driver session; signup then answers 409 `phone_in_use_as_rider`. A wrong code is
401 `wrong_code`. An admin number: 403 `not_a_driver`.

### `GET /v1/me` → 200
`{ "id", "phone", "role", "name", "one_time_rides_enabled": true, "features": { "one_time_rides": true } }`.
`one_time_rides_enabled` is the one-time rides feature switch (env `ONE_TIME_RIDES=off` turns it off):
the rider app shows R4.3's "Book a one-time ride" and the one-time entry points only while it is true.

### `PUT /v1/devices` → 204
`{ "fcm_token": "…", "platform": "android" }`. Registers the app for pushes.

## Rider (R1)

### Series request body

Used by `series.preview`, `series.create` and (every field optional) `series.retry`:

```json
{
  "pickup": { "lat": 12.9352, "lng": 77.6245, "label": "Koramangala" },
  "drop":   { "lat": 12.9698, "lng": 77.7178, "label": "Whitefield" },
  "vehicle_type": "auto",
  "preferences": ["ac", "quiet", "woman_driver"],
  "slots": [
    { "weekday": 1, "direction": "outbound", "timing": "pickup_at", "time": "08:30" },
    { "weekday": 5, "direction": "outbound", "timing": "arrive_by", "time": "09:30" },
    { "weekday": 1, "direction": "return",   "timing": "pickup_at", "time": "18:30" }
  ],
  "usual_payment": "upi",
  "start_date": "2026-11-23"
}
```

* One slot per weekday and direction ("Same time every day" is the app sending the same time for
  every day). `direction` defaults to `outbound`, `timing` to `pickup_at`. A return slot's pickup is
  the drop-off and vice versa.
* `arrive_by`: pickup = time − travel − 10 min, rounded down to 5 min.
* `ride_type` is accepted as an alias of `vehicle_type`.
* `usual_payment`: `upi` (default) or `cash`.
* `start_date` is optional: the earliest start wanted. The start date is the first chosen weekday on or
  after it, and never before tomorrow; without it, the first chosen weekday from tomorrow on.
  A `start_date` of today or earlier is 422 `start_too_soon`.
* 422 `ride_type_not_allowed` when `ride_type_config` doesn't allow the type for regular rides
  (flow `recurring`) in the city, or there is no fare rule.

### `POST /v1/series/preview` → 200 (series.preview)
Nothing is saved.
```json
{
  "vehicle_type": "auto",
  "distance_km": 15.1,
  "travel_minutes": 51,
  "start_date": "2026-11-20",
  "suggested_fare": 197,
  "rides_per_month": 13,
  "time_zone": "Asia/Kolkata",
  "slots": [
    { "weekday": 1, "day": "MON", "direction": "outbound", "timing": "pickup_at",
      "arrive_by_time": null, "local_pickup_time": "08:30", "estimated_drop_time": "09:21" }
  ]
}
```
Road distance = straight line × 1.4; `travel_minutes` = that at the type's speed (auto 18 km/h),
rounded up; `suggested_fare` = fare rule base + per-km × road km (at least the minimum), to the
nearest rupee.

### `POST /v1/series` → 201 (series.create)
Same body. Returns the **series** (below), `finding_driver` with round 1 open for 15 minutes, or
`no_driver_found` straight away when no driver is eligible (no offer is opened).

### Series object
```json
{
  "id": "…", "rider_id": "…",
  "status": "finding_driver",
  "city": "blr", "vehicle_type": "auto", "ride_type": "auto", "preferences": [],
  "pickup": { "lat": 12.9352, "lng": 77.6245, "label": "Koramangala" },
  "drop":   { "lat": 12.9698, "lng": 77.7178, "label": "Whitefield" },
  "time_zone": "Asia/Kolkata", "start_date": "2026-11-20",
  "distance_km": 15.1, "travel_minutes": 51, "suggested_fare": 197, "usual_payment": "upi",
  "requested_at": "2026-11-19T04:30:00Z", "version": 1,
  "slots": [
    { "id": "…", "weekday": 1, "day": "MON", "direction": "outbound", "timing": "pickup_at",
      "arrive_by_time": null, "local_pickup_time": "08:30", "estimated_drop_time": "09:21",
      "driver_id": null, "driver": null, "active": true }
  ],
  "offer": { "id": "…", "kind": "series", "round": 1, "status": "open",
             "opened_at": "2026-11-19T04:30:00Z", "expires_at": "2026-11-19T04:45:00Z", "outcome": null },
  "round": 1,
  "expires_at": "2026-11-19T04:45:00Z"
}
```
* `status`: `finding_driver` | `active` | `paused` | `no_driver_found` | `ended`.
* `slots[].driver` once picked: `{ "id", "name", "vehicle_type", "vehicle_number", "vehicle_desc", "rating" }`.
* `offer` is the latest round (any status; `outcome` `assigned` | `no_fit` | `cancelled` once closed).
  `round` and `expires_at` repeat the open round's, and are `null` when no round is open. (The rider
  app shows no rounds; they are there for tests and support.)

### `GET /v1/series` → 200
The rider's series, newest first: `{ "series": [ <series>, … ] }`.

### `GET /v1/series/{id}` → 200 (series.get)
The series. 403 `forbidden` for another rider's series, 404 `not_found`.

### `POST /v1/series/{id}/cancel-request` → 204 (series.cancel_request)
Ends a `finding_driver` or `no_driver_found` series and closes its open round (`outcome: cancelled`);
interested drivers are told "The rider withdrew this request." Already `ended`: 204.
Once a driver is assigned: 409 `already_assigned` with the series (and its driver) as `state`.

### `POST /v1/series/{id}/retry` → 200 (series.retry)
Only from `no_driver_found` (else 409 `not_retryable`, state = series). Optional body: any fields of
the series request (`slots` rewrites every slot; `vehicle_type` changes the type). The start date is
worked out again, the series goes back to `finding_driver`, and a fresh set of 3 rounds starts;
drivers who clashed or withdrew before are offered it again ("Not for me" stays). Returns the series.

### `GET /v1/ride-types?flow=recurring` → 200
R1.3's list: `{ "city": "blr", "flow": "recurring", "ride_types": [ { "ride_type": "auto", "label": "Auto", "description": "Up to 3 riders · open sides", "seats": 3 } ] }`.

### `GET /v1/places?q=kora` → 200
Place search (Ola Maps when configured, else the demo places): `{ "places": [ { "id", "title", "detail", "lat", "lng" } ] }`.

## Driver (D2)

### `GET /v1/offers` → 200 (offers.list)
Open offers this driver received (and hasn't dismissed), newest first, plus result cards for requests
they were interested in, kept 24 hours. 403 `not_eligible` unless the driver is live with an active
subscription.
```json
{
  "offers": [ <offer> ],
  "results": [ { "offer_id": "…", "series_id": "…", "result": "went_to_another_driver",
                 "message": "Went to another driver", "closed_at": "…" } ]
}
```
`results[].result`: `picked` | `went_to_another_driver` | `rider_withdrew`.

### Offer object (also `GET /v1/offers/{id}`, offer.get: 404 unless the driver received it)
```json
{
  "id": "…", "kind": "series", "series_id": "…", "round": 1,
  "status": "open", "outcome": null,
  "opened_at": "…", "expires_at": "…", "seconds_left": 840, "can_respond": true,
  "interested": false, "interested_at": null, "dismissed": false, "result": null,
  "rider": { "first_name": "Priya", "name": "Priya S.", "rating": 4.8 },
  "vehicle_type": "auto", "preferences": [],
  "pickup": { "lat": …, "lng": …, "label": "Koramangala" }, "drop": { … },
  "start_date": "2026-11-20", "distance_km": 15.1, "travel_minutes": 51,
  "fare_per_ride": 197, "rides_per_month": 13, "fare_per_month": 2561, "usual_payment": "upi",
  "slots": [ { "weekday": 1, "day": "MON", "direction": "outbound", "timing": "pickup_at",
               "arrive_by_time": null, "local_pickup_time": "08:30", "estimated_drop_time": "09:21" } ]
}
```
`status` is `closing` once `expires_at` has passed but the sweep hasn't closed it yet (the button reads
"Closed"); `can_respond` is false then. `result`: `picked` | `not_picked` | `clashed` | `withdrew` |
`ineligible` once decided.

### `POST /v1/offers/{id}/mark-interested` → 204 (offer.mark_interested)
### `POST /v1/offers/{id}/withdraw-interest` → 204 (offer.withdraw_interest)
Allowed until `expires_at`; after that 409 `offer_closed` with the offer as `state`. 404 if the driver
didn't receive the offer; 403 `not_eligible` (mark) if their plan has lapsed. Marking twice, or
withdrawing without interest, is a no-op.

### `POST /v1/offers/{id}/dismiss` → 204 (offer.dismiss)
"Not for me": the request stops showing for this driver, in this and later rounds (and withdraws their
interest while the round is open). 404 if they didn't receive it.

### `GET /v1/rides/week?start=2026-11-23` → 200 (rides.week)
The driver's rides for 7 days from `start` (default: this week's Monday), except cancelled ones.
```json
{
  "week_start": "2026-11-23", "week_end": "2026-11-29",
  "rides": [
    { "id": "…", "series_id": "…", "slot_id": "…", "local_date": "2026-11-23", "weekday": 1,
      "direction": "outbound", "pickup_at": "…", "drop_at": "…", "busy_until": "…",
      "local_pickup_time": "08:30", "status": "assigned", "fare": 197,
      "rider_id": "…", "rider_name": "Priya Sharma",
      "pickup": { … }, "drop": { … }, "new": true }
  ]
}
```
`new`: created in the last 24 hours (a new rider's rides after a win).

## The daily ride (R2 rider, D3 driver)

Ride states: `assigned` (has a driver, not started) → `on_the_way` (On my way tapped) → `completed` or
`rider_no_show`; `assigned` → `needs_driver` (the driver gave it up, or no On my way by pickup − 15 min)
→ `assigned` (another driver picked) or `failed`; `skipped`, `cancelled`. There is no confirmed state;
"I've arrived" and "Start ride" are timestamps on an `on_the_way` ride. **HLD: no PIN step for now** —
no PIN is made and Start ride needs none (`pin` is always null).

Every change is one transaction with a conditional update and an events row (`data.old_status`,
`data.new_status`); a driver's change locks the driver row, then the ride. **Every 409 carries the
ride as it is now in `state`.**

### Ride object (every ride endpoint returns it)
```json
{
  "id": "…", "series_id": "…", "slot_id": "…", "local_date": "2026-11-18", "weekday": 3, "day": "WED",
  "direction": "outbound", "pickup_at": "2026-11-18T03:00:00Z", "drop_at": "…", "busy_until": "…",
  "local_pickup_time": "08:30", "local_drop_time": "09:21", "time_zone": "Asia/Kolkata",
  "status": "on_the_way", "state_label": "Ravi is on the way",
  "fare": 197, "usual_payment": "upi", "vehicle_type": "auto", "travel_minutes": 51, "distance_km": 15.1,
  "pickup": { "lat": 12.9352, "lng": 77.6245, "label": "Koramangala" }, "drop": { … },
  "rider_id": "…", "rider": { "id", "name", "first_name", "phone" },
  "driver_id": "…", "driver": { "id", "name", "first_name", "phone", "vehicle_type", "vehicle_number", "plate",
                                "vehicle_desc", "rating", "upi_id" } | null,
  "version": 3,
  "reminder_sent_at", "on_the_way_at", "arrived_at", "picked_up_at", "completed_at", "no_show_at",
  "failed_at", "late_notice_at": "…" | null, "running_late": false,
  "on_my_way_opens_at": "…", "sets_off_by": "…", "no_show_opens_at": "…" | null,
  "give_up_reason", "fail_reason" ("no_driver" | "missed_by_outage"), "close_reason" ("auto_closed"),
  "driver_paid_mark" ("upi" | "cash" | "not_paid"), "rider_paid_mark" ("upi" | "cash"),
  "payment_status": "unmarked" | "paid" | "paid_by_rider" | "unpaid" | "disputed",
  "rider_stars", "rider_tags": [], "rider_note", "driver_flags": []
}
```
`state_label` is R2.1's chip: "Driver confirmed", "{driver} is on the way", "{driver} has arrived",
"In the ride", "Finding another driver", "No driver found", "Skipped", "Completed", "Missed".
`no_show_opens_at` (while on the way, before pickup) = 10 minutes after the later of arrival and pickup.

### Rider (rider session; a driver gets 403 `riders_only`)

#### `GET /v1/rides/next` → 200 (rides.next)
`{ "rides": [ <ride> … ] }`: per active or paused series, its next ride: the earliest that is on the way,
or (not cancelled) whose pickup is still ahead, or that completed / was a no-show / failed in the last hour.

#### `GET /v1/rides?from=2026-11-18&days=14` → 200
The rider's rides (Schedule; pay and rate later): `{ "rides": [ … ] }`.

#### `GET /v1/rides/{id}` → 200 (ride.get)
The ride, for its rider or its driver. 403 `forbidden`, 404 `not_found`.

#### `GET /v1/rides/{id}/live` → 200 (ride.live)
```json
{ "ride_id": "…", "status": "on_the_way", "state_label": "Ravi is on the way",
  "pickup_at": "…", "sets_off_by": "…", "on_the_way_at": "…", "arrived_at": null, "picked_up_at": null,
  "position": { "lat": 12.9397, "lng": 77.6245, "accuracy_m": 12, "recorded_at": "…", "age_seconds": 20 },
  "driver_position": <same>, "position_age_seconds": 20, "stale": false,
  "eta_minutes": 2, "arrival_at": "…", "pin": null, "running_late": false,
  "driver": { … }, "pickup": { … }, "drop": { … }, "ride": <ride> }
```
Polled every 10 s. `position` (and `eta_minutes`) only while the ride is `on_the_way` and only a position
sent for this ride; otherwise null. ETA = straight line × 1.4 at the vehicle type's speed, rounded up, at
least 1 min, to the pickup (to the drop-off once picked up). `stale` once the position is over 1 minute
old ("Last seen {n} min ago"). Only the ride's own rider: 403 `forbidden` (or `riders_only`), 404.

#### `POST /v1/rides/{id}/running-late` → 204 (ride.running_late)
Pushes the driver "{rider} is running about 5 minutes late."; doesn't change the wait. Once per ride:
409 `already_sent`; only while on the way and not picked up: 409 `wrong_status`.

#### `POST /v1/rides/{id}/paid` → 200 (ride.rider_paid)
`{ "mark": "upi" | "cash" }` → the ride. 409 `not_completed`; 409 `too_late` (R5: more than 7 days after the
ride ended); 422 `bad_mark`.

#### `POST /v1/rides/{id}/rate` → 200 (ride.rate)
`{ "stars": 1..5, "tags": ["on_time", "smooth_driving", "clean_vehicle", "good_route"], "note": "…" }` →
the ride. Once: 409 `already_rated`; 409 `not_completed`; 422 `bad_stars`. The driver's rating becomes the
mean of their rated rides.

### Driver (driver session; a rider gets 403 `drivers_only`; another driver's ride 403 `forbidden`)

#### `GET /v1/driver/run?from=2026-11-18&days=1` → 200 (rides.schedule, D3.1 Today)
```json
{ "from": "2026-11-18", "to": "2026-11-18", "days": 1, "plan_paid_till": "2026-12-31",
  "ride_count": 2, "regular_riders": 2, "rides": [ <ride> … ] }
```
`from` defaults to today, `days` to 1 (max 14; more is 400). Only rides the driver holds (not cancelled),
in pickup order; a ride handed to another driver drops out.

#### `POST /v1/driver/rides/{id}/on-my-way` → 200 (ride.on_my_way)
`assigned` → `on_the_way`, from 60 minutes before pickup (409 `too_early` with `opens_at`). A ride that
went to another driver (the check or a give-up got there first): 409 `ride_reassigned` ("This ride has gone
to another driver."). Else 409 `wrong_status`. Rider push "Ravi is on his way."

#### `POST /v1/driver/rides/{id}/location` → 204 (ride.location)
`{ "lat", "lng", "accuracy" }` every 10 s while on the way: one `driver_locations` row per driver,
overwritten. A ride that isn't on the way: 409 `not_on_the_way` (the app stops sending).

#### `POST /v1/driver/rides/{id}/arrived` → 200 (ride.arrived)
Sets `arrived_at`; rider push "Ravi has arrived at Koramangala." 409 `wrong_status` (not on the way, or
already arrived or started).

#### `POST /v1/driver/rides/{id}/start` → 200 (ride.start)
`{}` (no PIN step for now) → the ride with `picked_up_at`. 409 `wrong_status` (not on the way, or started).

#### `POST /v1/driver/rides/{id}/no-show` → 200 (ride.no_show)
→ `rider_no_show`, from 10 minutes after the later of arrival and pickup: before that 409 `too_soon` with
`opens_at` (top level). Rider push "{driver} waited 10 minutes and had to leave. This ride is marked as
missed." Later rides are unaffected. 409 `wrong_status`.

#### `POST /v1/driver/rides/{id}/end` → 200 (ride.complete)
→ `completed`. Before Start ride: 409 `not_started`; 409 `wrong_status`. Rider push "You've arrived. Pay
Ravi ₹197 by UPI or cash."

#### `POST /v1/driver/rides/{id}/payment` → 200 (ride.driver_paid)
`{ "mark": "upi" | "cash" | "not_paid" }`. Changeable until midnight (local) at the end of the ride's day,
then 409 `too_late` (with `closed_at`); 409 `not_completed`; 422 `bad_mark`. Earnings read this mark.

#### `POST /v1/driver/rides/{id}/flag` → 200 (ride.flag_rider)
`{ "tags": ["all_good" | "kept_me_waiting" | "pickup_unclear"] }`. 409 `not_completed`.

#### `POST /v1/driver/rides/{id}/cant-make-it` → 200 (ride.give_up)
`{ "reason": "vehicle" | "personal" | "other" }` (optional). While `assigned` (409 `wrong_status`) and
before pickup (409 `too_late`). In one transaction: `needs_driver`, `driver_id` null
(`previous_driver_id` = this driver), the reason recorded, the rider told "{driver} can't make your
{time} ride on {day}. We're finding you another driver.", and a one-ride offer opened. Only that ride
moves.

### One-ride offers (`offers.kind = 'ride'`)
Opened for a ride that needs a driver (give-up, the On my way check, or generation for a slot with no
driver): every live, paid driver of the ride's vehicle type and city except the previous driver (and
those who dismissed, clashed or withdrew in an earlier round of this ride), 5-minute window, push
`offer_ride` "One ride" / "Wed 18 Nov at 08:30 · Koramangala → Whitefield · ₹197". Drivers use the D2
offer endpoints (the offer object adds `ride_id`, `local_date`, `pickup_at`, `local_pickup_time`). At the
close the interested drivers are shuffled and tried one by one under a lock (driver → ride → offer), with
the day off and the clash check; the first fit gets the ride (`assigned`), the rider is told "{driver}
will pick you up at {time} on {day}.", the others "This one went to another driver." With no fit, the
next round opens while it can close before pickup (up to 3 rounds); else the ride fails (`no_driver`)
and the rider is told to make their own way.

## Skip, change and pause (R3, rider session; another rider's ride or series 403 `forbidden`)

**The one rule:** any change is allowed until 1 hour before the earlier of the old and the new pickup
(server clock): allowed iff `now < LEAST(old, new) − 1 h`, else 409 `too_close_to_pickup` with
`ride_ids` (and `cutoff_at`) at the top level. Each write is one transaction: the driver row(s) first
(in id order), then the series / ride; a conditional update; an events row; the pushes in the outbox.
The overlap constraint is the backstop: a change it refuses is treated as not fitting.

**Fit check** (no map service): the ride at its new time (drop-off = pickup + `travel_minutes`) must
leave the driver's previous ride drop-off + travel + 10 min ≤ new pickup, and new drop-off + travel +
10 min ≤ their next pickup; not on their day off (leave days come with D4). A weekday change checks
that weekday's dates in the next 14 days against the driver's other slots and rides.

Ride objects gain `skip_reason` (`rider` | `pause` | null) and `rider_changed`. Single-date skips and
time changes live on the ride (`rider_changed = true`); weekday changes never move them.

### `POST /v1/rides/skip` → 200 (rides.skip)
`{ "ride_ids": ["…"] }` or, for a date not generated yet, `{ "series_id", "date": "2026-12-09",
"directions": ["outbound", "return"] }` (the rows are created early, then skipped) →
`{ "rides": [ <ride> ] }`. Each ride must be `assigned` or `needs_driver` (409 `wrong_status`) and before
the cutoff; all or nothing (409 `too_close_to_pickup` lists the ride ids). The ride becomes `skipped`,
`skip_reason: rider`, `rider_changed`, no driver (`previous_driver_id` keeps who had it); any one-ride
offer for it closes (`cancelled`). Driver push `ride_skipped` "Priya skipped Wed 18 Nov, 08:30."
`POST /v1/rides/{id}/skip` is the one-ride form (returns the ride; optional `version`).

### `POST /v1/rides/{id}/unskip/preview` → 200 (rides.unskip.preview)
`{ "ride_id", "local_date", "pickup_at", "local_pickup_time", "cutoff_at", "fits", "reason",
"driver": { "id", "name", "first_name" } | null, "message", "needs_confirmation" }` for the slot's
current driver. 409 `not_rider_skipped` (not skipped, or skipped by a pause), `too_close_to_pickup`.

### `POST /v1/rides/{id}/unskip` → 200 (rides.unskip)
`{ "confirm_driver_change": false }` → the ride. Fits: `assigned` with the slot's driver; push
"Priya is riding again on Fri 20 Nov, 08:30." Doesn't fit: 409 `needs_confirmation` (with `preview`);
confirmed: `needs_driver`, a one-ride offer (not to that driver), rider push "We're finding a driver for
Fri 20 Nov at 08:30." A slot with no driver goes to `needs_driver` without asking.

### `POST /v1/rides/{id}/change-time/preview` → 200 (ride.change_time.preview)
`{ "pickup_time": "08:45" }` or `{ "arrive_by": "10:00" }` (also `time` + `timing`; with only `time`
the slot's timing decides) → `{ "ride_id", "local_date", "old_pickup_at", "new_pickup_at", "pickup_at",
"local_pickup_time", "arrive_by_time", "cutoff_at", "fits", "reason" (`day_off` | `leave` |
`previous_ride` | `next_ride` | `no_driver`), "clash", "driver", "message", "needs_confirmation" }`.
Arrive-by: pickup = arrival − trip − 10 min, rounded down to 5. 422 `bad_time`; 409 `too_close_to_pickup`.

### `POST /v1/rides/{id}/change-time` → 200 (ride.change_time)
Same body plus `confirm_driver_change`. Fits: `pickup_at`, `drop_at`, `busy_until` move,
`rider_changed`; driver push "Priya moved Wed 18 Nov to 08:45." Doesn't fit: 409 `needs_confirmation`;
confirmed: the new time, `needs_driver`, no driver, a one-ride offer (5 min, round 1, every eligible
driver but the old one); old driver "Priya's Wed 18 Nov ride moved to 09:30, which doesn't fit your
day, so it goes to another driver. Your other rides with Priya stay."; rider "We're finding a driver
for …". The slot keeps its driver, so the next occurrence stays with them. 409 `wrong_status`.

### `POST /v1/series/{id}/dates/{date}/change-time[/preview]`
`{ "direction": "outbound" | "return", "pickup_time" | "arrive_by", "confirm_driver_change" }`: as the
two above, for a date by series; a date not generated yet gets its ride row now (as generation would
make it), then changes. 422 `bad_date` (no ride that weekday/direction, or in the past).

### `POST /v1/series/{id}/slots/change-time/preview` → 200 (slots.change_time.preview)
`{ "weekdays": [1, 5], "direction": "outbound", "pickup_time": "09:30" }` →
`{ "series_id", "weekdays": [ { "weekday", "day", "direction", "slot_id", "old_pickup_time",
"local_pickup_time", "arrive_by_time", "first_date", "fits", "reason", "driver", "message",
"needs_confirmation" } ] }`. Nothing is saved. 422 `bad_time`, `bad_weekday`, `bad_direction`.

### `POST /v1/series/{id}/slots/change-time` → 200 (slots.change_time)
Same plus `confirm_driver_change`. Locks every slot's driver (id order), then the series; each
weekday in turn, one transaction. Any weekday that doesn't fit and no confirmation: 409
`needs_confirmation` (`preview` lists every weekday), nothing changes. Per weekday:
* **fits**: `series_slots.local_pickup_time` changes; the slot's future rides that aren't
  `rider_changed` and are before the cutoff move (pause-skipped ones too); driver push "Priya now goes
  at 08:15 every Wednesday from 18 Nov." (`outcome: moved`).
* **doesn't fit (confirmed)** or no driver: the slot time changes and `driver_id` is cleared; every
  future ride of the slot (not skipped, not started, before the cutoff) → `needs_driver`, no driver, no
  one-ride offer while a **slot offer** runs (`kind: slot`, `slot_id`, 15 min, up to 3 rounds, not to the
  old driver — `offers.exclude_driver_id`); old driver "Priya's Wednesday ride moved to 09:30, which
  doesn't fit your day, so it goes to another driver. Your other rides with Priya stay."; rider "We're
  finding a driver for Wednesdays at 09:30." (`outcome: offered`). Other weekdays keep their driver.
Returns `{ "weekdays": [ { …, "outcome", "rides_moved", "rides_waiting", "slot": <slot> } ], "series" }`.

**Slot offers** use the D2 offer endpoints (the offer object adds `slot_id`; `slots` holds the one
weekday). Push `offer_slot` "New regular ride" / "Koramangala → Whitefield, every Wed at 09:30, ₹197 a
ride". At the close the interested drivers are shuffled and tried under driver → series → offer
locks; the first whose day the slot fits becomes that weekday's regular driver and takes each waiting
ride that fits (others get their own one-ride offer); rider "Suresh will drive you on Wednesdays at
09:30.", winner "You're Priya's regular driver on Wednesdays at 09:30 from 25 Nov.". No fit after 3
rounds (or nobody to offer it to): the slot keeps no driver, each waiting ride gets a one-ride offer,
rider "No regular driver for Wednesdays yet. We'll try for each ride." Series slots show
`finding_driver: true` while a slot offer runs.

### `POST /v1/series/{id}/pause` → 201 (series.pause)
`{ "from_date": "2026-11-23", "back_on": "2026-12-07" }` → `{ "pause": <pause>, "rides_skipped":
[ids], "commute_days": n, "series" }`. From today on; back on at least a day later and at most 90 days
after the start (422 `bad_range`); one running or future pause per series (409 `pause_exists`, with
`pause`); 409 `wrong_status` unless active or paused. Rides from the start to the day before back-on
→ `skipped`, `skip_reason: pause` (except those past the cutoff, which stay booked; open one-ride
offers close `cancelled`); rows not generated yet are created early, already skipped. Drivers keep
every slot; push "Priya is paused from Mon 23 Nov to Sun 6 Dec. You keep their days." A pause from
today makes the series `paused` at once.

Pause object: `{ "id", "series_id", "from_date", "back_on", "last_day", "status": "scheduled" |
"running" | "ended" | "cancelled", "created_at", "ended_early_at", "cancelled_at" }`. The series object
has `pause` (the running or upcoming one, or null).

### `POST /v1/series/{id}/end-pause` → 200 (series.end_pause; alias `/resume`)
`{ "back_on": "2026-11-30" }` (default tomorrow) → `{ "pause", "rides_restored": [ids], "rides_offered":
[ids], "series" }`. The new date is tomorrow or later, after the start and before the current back-on
(422 `bad_range`); 409 `no_pause`. Each paused ride from the new date: `assigned` with its slot's driver
if it fits their day, else `needs_driver` with a one-ride offer (no warning). Push "Priya is back from
Mon 30 Nov."

### `POST /v1/series/{id}/cancel-pause` → 204 (series.cancel_pause)
Before the pause starts only (409 `already_started`; 409 `no_pause`). Every paused ride comes back as
for end-pause; rides the rider skipped themselves stay skipped (`rider`).

### `GET /v1/series/{id}/schedule?month=2026-11` → 200 (schedule.month)
`{ "series_id", "month", "days": [ { "date", "day", "paused", "rides": [ { "id" (null: not generated
yet), "direction", "pickup_at", "local_pickup_time", "status" (ride status, or `scheduled`), "state_label",
"skip_reason", "rider_changed", "driver": <driver> | null, "paid_mark", "payment_status", "fare",
"can_change", "cutoff_at" } ] } ], "pauses": [ <pause> ], "summary": { "rides_taken", "rides_total",
"rides_skipped", "paid_amount" } }`.

## Driver can't make it and time off (R4 rider, D4 driver)

**HLD:** driver availability is the weekly day off and leave only. Every schedule change locks the
driver row first (`FOR NO KEY UPDATE`, so foreign-key checks never wait on it), then the series or
ride; the overlap constraint is the backstop. Leave days are clashes everywhere: R1's series pick
(any date of the first 14 days), R3's fit checks (`reason: leave`), one-ride and slot picks.

**One-ride offers (R4):** recipients are live, paid drivers of the type and city, minus the driver whose
change started it (`offers.exclude_driver_id`, alias column `excluded_driver_id`), minus drivers on leave
or their day off that date, minus drivers who dismissed, clashed or withdrew in earlier rounds. Push
`offer_ride` "One ride" / "One ride to cover: Wed 18 Nov at 08:30, Koramangala → Whitefield, ₹197"; rounds
2–3 "Still open" to drivers not already interested (interest carries over). `offers.reason`: `leave`,
`gave_up`, `no_on_my_way`, `rider_change`, `no_slot_driver`, `slot_released`, `day_off_change`. A round
that closes on time is picked even with under 10 minutes left; a late sweep (over 2 minutes past
`expires_at`) with under 10 minutes left picks nobody. No new round once pickup is under 10 minutes
away: `failed`, `no_driver`. Nobody eligible: failed at once, no rounds. On a pick the ride gets
`is_cover` (true when the driver isn't the slot's driver; kept by a database trigger), rider "Suresh
(auto, KA 02 AB 7765) will pick you up Wednesday at 08:30.", cover "You're covering Priya, Wed 08:30.",
regular driver `ride_covered` "Suresh is covering your Wednesday ride with Priya.", others "This one went
to another driver." A cover who gives the ride up starts a new offer excluding them.

Mark-interested / withdraw / dismiss by a driver who isn't a recipient: 403 `not_a_recipient`
(offer.get stays 404).

**Ride objects gain** `is_cover`, `needs_driver_reason`, `reason_line` (R4.1: "Ravi is off on
Wednesday", "Ravi can't make this ride", "Ravi hasn't started yet", "Your new time doesn't fit Ravi's
day", …), `finding` (an offer — one-ride or the slot's — is open or closing), `offer` (`{ id, kind,
round, status, expires_at }`), `regular_driver` (the slot's driver) and `regular_driver_next_date`
(for a cover, or a ride needing a driver: the regular's next ride of the series).

### `POST /v1/driver/leave/preview` → 200 (leave.preview)
`{ "from_date": "2026-11-18", "to_date": "2026-11-18" }` (also `from` / `to`) → `{ "from_date",
"to_date", "days", "ride_count", "message": "2 rides need a cover", "rides": [ <leave ride> ],
"riders": [ { "rider_id", "name", "first_name", "ride_count", "times": ["08:30"], "rides": [ … ] } ] }`.
Rides listed: the driver's `assigned` rides on those dates more than 15 minutes away. 422 `bad_range`
(From before today, To before From, over 30 days counting both ends).

### `POST /v1/driver/leave` → 201 (leave.add)
Same body → `{ "leave": <leave>, "rides": [ <ride> ], "offers": [ { "id", "kind", "ride_id", "round",
"status", "reason", "opened_at", "expires_at" } ], … }`. One transaction: lock the driver, insert
`driver_leave`, each listed ride in id order → `needs_driver` (`needs_driver_reason: leave`, driver
cleared, `previous_driver_id` = the driver), rider "Ravi is off on Wednesday. We're finding you another
driver.", a one-ride offer. Dates not generated yet: generation creates them `needs_driver` with an offer
(and the same rider push). 422 `bad_range`; 409 `leave_overlaps` ("You already have time off on Wed 18
Nov", state = the leave in the way; the exclusion constraint on active leave is the backstop).

### `GET /v1/driver/leave` → 200 (leave.list)
`{ "leaves": [ <leave> ] }`: current and future, not cancelled.
`<leave>` = `{ "id", "driver_id", "from_date", "to_date", "days", "back_on", "status" (scheduled |
running | ended | cancelled), "created_at", "changed_at", "cancelled_at", "ride_count", "rides": [ <leave
ride> ], "riders": [ … ] }`; `<leave ride>` = `{ "ride_id", "local_date", "day", "direction",
"local_pickup_time", "rider_id", "rider_name", "status", "cover_status": "finding" | "covered" |
"no_cover" | "skipped", "cover_label", "cover": { "id", "name", "first_name", "vehicle_type",
"vehicle_number" } | null, "offer_id" }`.

### `POST /v1/driver/leave/{id}/change` → 200, `DELETE /v1/driver/leave/{id}` → 200 (leave.change)
`{ "to_date": "…" }` (shorten or lengthen, at most 30 days in all) or `{ "cancel": true }` (DELETE
cancels). → `{ "leave", "rides_returned": [ids], "rides_covered": [ids], "rides_still_open": [ids] }`.
Lock the driver, then each ride of the dates given back (id order): still `needs_driver` and fits the
driver → back to them (`assigned`), its offer closed `cancelled` (interested drivers "This ride is no
longer needed."), rider "Ravi is driving you after all on Wednesday at 08:30."; doesn't fit → the offer
keeps running; covered rides stay with the cover. Lengthening hands the new dates' rides to covers. 409
`already_ended` (cancelled or over), 422 `bad_range`, 404.

### `GET /v1/driver/regular-days` → 200 (regular_days.get)
`{ "day_off", "day_off_name", "riders": [ { "rider_id", "name", "first_name", "series_id", "pickup",
"drop", "slots": [ { "slot_id", "series_id", "weekday", "day", "direction", "local_pickup_time",
"rider_id", "rider_name", "pickup", "drop" } ] } ] }` (active slots of active or paused series).

### `POST /v1/driver/slots/{slot_id}/release/preview` → 200, `…/release` → 200 (slot.release)
Preview: `{ "slot_id", "slot", "rides": [ <ride> ], "message" }` (the slot's future rides this driver
holds). Release: lock the driver, then the series; `series_slots.driver_id` null; those rides →
`needs_driver` (`slot_released`); one slot offer (15 min, up to 3 rounds, excluding the driver, `reason:
slot_released`); rider "Ravi has stopped driving you on Wednesdays. We're finding you a new Wednesday
driver for 08:30." → `{ "slot": <slot>, "offer", "rides", "series" }`. 409 `not_your_slot`.
The slot pick checks every waiting ride of the slot and every other date of it in the next 14 days;
winner's rider push adds "Suresh is your new Wednesday driver from 25 Nov."

### `POST /v1/driver/day-off/preview` → 200, `POST /v1/driver/day-off/change` → 200 (day_off.*)
`{ "day_off": 1..7 | "FRI" | null }`. Preview: `{ "day_off", "day_off_name", "slots": [ <regular slot> ],
"message": "You'll stop driving: Priya Friday 08:30, … We'll find them new drivers." }`. Change: the day
off applies at once; each slot on that weekday is released as above (`day_off_change`, rider "Ravi's day
off is now Friday. …") → `{ "driver": { "id", "name", "day_off", "day_off_name", "day_off_set" },
"day_off", "slots_released": [ids], "offers": [ … ] }`. 422 `bad_weekday`. (D1's `PUT /v1/driver/day-off`
stays sign-up only.)

## Driver sign-up and verification (D1)

All with a driver session (403 `drivers_only` otherwise). Every error carries the driver as it is
now in `state` where there is one. Item kinds: the seven documents `profile_photo`, `id_proof`,
`licence`, `rc`, `insurance`, `permit`, `upi`; the vehicle `vehicle` and its photos
`vehicle_front`, `vehicle_back`, `vehicle_interior`.

**Locked** (409 `locked`): the status isn't `signing_up`, and, in `changes_needed`, the item isn't one
of the rejected ones (or one replaced since). The day off is editable only in `signing_up` (later
changes are D4).

### `POST /v1/driver/signup` → 201 (driver.register)
`{ "name": "Ravi Kumar", "city": "blr", "terms_accepted": true }` → the driver (below), `signing_up`,
with a fresh `reference` `DRV-nnnnn`. City: `blr` (or "Bengaluru"). 409 `phone_in_use_as_rider`,
409 `already_registered`; 422 `invalid_name`, `city_not_served`, `terms_not_accepted`.

### `GET /v1/driver` → 200 (driver.get)
```json
{
  "id": "…", "user_id": "…", "name": "Ravi Kumar", "phone": "9800000201", "city": "blr",
  "status": "changes_needed", "reject_reason": null, "reference": "DRV-20417",
  "upi_id": "ravi@okaxis", "day_off": 7, "day_off_name": "SUN", "day_off_set": true,
  "subscription_until": null, "eligible": false, "rating": 5, "version": 3,
  "submitted_at": "…", "approved_at": null, "created_at": "…",
  "items": [ { "kind": "licence", "label": "Driving licence", "state": "rejected",
               "reject_reason": "photo blurred", "storage_path": "driver-docs/<id>/licence",
               "uploaded_at": "…", "reviewed_at": "…" }, … ],
  "documents_added": 7, "documents_verified": 6, "missing": ["licence"],
  "vehicle": { "type": "auto", "cab_class": null, "ride_type": "auto", "make_model": "Bajaj RE",
               "year": 2021, "plate": "KA 05 AB 1234", "colour": "Green", "ac": false,
               "cng_or_electric": true, "review_state": "verified", "reject_reason": null },
  "plan": { "vehicle_type": "auto", "cab_class": "", "ride_type": "auto", "label": "Auto plan", "monthly_price": 1199 },
  "latest_payment": <payment> | null
}
```
`status`: `signing_up` | `submitted` | `changes_needed` | `approved` | `live` | `paused` (D5) | `rejected`.
Item `state`: `missing` | `uploaded` | `verified` | `rejected`. `items` lists all eleven kinds (the
UPI item has `value`). `missing` is what submit would refuse on (absent or rejected). 404
`not_registered` before signup.

### `POST /v1/driver/upload-url` → 200 (driver.upload_url)
`{ "kind": "licence", "content_type": "image/jpeg" }` →
`{ "kind", "upload_url", "method": "PUT", "storage_path": "driver-docs/<driver>/licence", "content_type", "max_bytes": 5242880, "expires_at" }`.
The app PUTs the file to `upload_url` (10 minutes). Only JPEG or PNG (422 `bad_content_type`); the
store refuses files over 5 MB (413 `file_too_large`) or whose bytes aren't the declared image type
(415 `bad_file_type`). Uploading again overwrites the same path. 409 `locked`.

### `PUT /v1/driver/documents/{kind}` → 200 (driver.item_uploaded)
`{ "storage_path": "driver-docs/<driver>/licence" }` → the item (`state: uploaded`). Paths outside
`driver-docs/<your id>/` are 403 `not_your_path` (nothing saved); a file that never arrived is 409
`not_uploaded`. Also for the three vehicle photos. 409 `locked`.

### `PUT /v1/driver/upi` → 200 (driver.set_upi)
`{ "upi_id": "ravi@okaxis" }` → the `upi` item. 422 `bad_upi` (pattern name@handle), 409 `locked`.

### `PUT /v1/driver/vehicle` → 200 (driver.set_vehicle)
`{ "vehicle_type": "auto" (or "type"; "cab_sedan" accepted), "cab_class": null | "hatchback" | "sedan" | "suv", "make_model", "year", "plate", "colour", "ac", "cng_or_electric" }`
→ the vehicle. The plate is upper-cased (spaces collapsed) and unique across drivers ignoring
spaces and dashes: 409 `plate_in_use`. The type (`cab_<class>` for cabs) decides which offers the
driver receives. 409 `locked`; 422 `bad_vehicle_type`, `bad_cab_class`, `bad_plate`, `bad_year`.

### `PUT /v1/driver/day-off` → 200 (driver.set_day_off)
`{ "day_off": 1..7 }` (ISO; "WED" accepted) or `{ "day_off": null }` for "No fixed day off" → the
driver. A regular slot on the day off is a clash in every pick. 409 `locked`.

### `POST /v1/driver/submit` → 200 (driver.submit)
→ the driver, `submitted`; everything is locked until the review ends. 409 `incomplete` with
`"missing": ["insurance", "permit"]` (also in `state.missing`); 409 `wrong_status`.
The admin gets "{name} is waiting for review".

### `GET /v1/driver/plan` → 200 (plans.get)
```json
{ "plan": { "vehicle_type": "auto", "cab_class": "", "label": "Auto plan", "monthly_price": 1199 },
  "monthly_price": 1199, "amount_due": 400, "period_start": "2026-11-21", "period_end": "2026-11-30",
  "days_left": 10, "days_in_month": 30, "reference": "DRV-20417", "payee_upi": "commuteride@icici",
  "status": "approved", "latest_payment": null }
```
The first period runs from today to the month's last day; `amount_due` = monthly price × days left
(today included) ÷ days in the month, rounded up to the rupee. For a live or paused driver it shows the
next whole month (D5, below). 409 `not_approved` before approval or after rejection.

### `POST /v1/driver/payments` → 201 (driver.claim_payment, "I've paid")
`{ "period_start": "2026-11-21" }` (optional) → the payment, `claimed`:
```json
{ "id": "…", "driver_id": "…", "driver_name": "Ravi Kumar", "period_start": "2026-11-21",
  "period_end": "2026-11-30", "amount": 400, "reference": "DRV-20417", "status": "claimed",
  "claimed_at": "…", "reviewed_at": null, "reject_reason": null }
```
One open claim at a time and one claimed-or-confirmed payment per period: 409 `already_claimed`
(state = that payment). 409 `not_approved` unless `approved` (or `paused`). The admin gets
"{name} says they've paid ₹{amount}".

## Subscription renewal (D5)

Ravi, paid through `subscription_until` (a month's end), owes the next month: due on the 1st, grace to
the 4th 23:59, pause on the first sweep after that. During grace he gets no offers (eligibility needs
`subscription_until` ≥ today) but his rides go ahead. Dates in pushes are "5 Dec".

### `GET /v1/driver/plan` → 200 (subscription.get) for a live or paused driver
D1's keys, with the period = the month after `subscription_until` (this month when that is further
back), `amount_due` = the full monthly price, plus:
```json
{ "state": "due", "price": 1199, "subscription_until": "2026-11-30", "due_date": "2026-12-01",
  "grace_end": "2026-12-04", "hold_until": null, "latest_claim": <payment> | null,
  "renewal": { "state", "month": "December", "month_start", "due_date", "grace_end", "pay_by",
    "pay_by_label": "Fri 4 Dec, 11:59 PM", "days_left_to_pay": 3, "label": "December fee due · 3 days left",
    "chip": "Due · 3 days left" | "Due today" | "Paused since 5 Dec" | null, "paid_till", "next_due_on",
    "paused_at", "paused_since", "hold_until", "hold_passed",
    "riders": [ { "rider_id", "name", "first_name", "rides", "covered", "cover_line": "2 of 4 rides covered" } ],
    "latest_claim", "claim_open", "can_claim", "warning" } }
```
`state`: `paused` while paused (even with a claim waiting); else `claimed` while a claim waits; else `due`
from 3 days before `due_date`; else `paid`. An approved (pre-live) driver: `due` / `claimed`, D5 dates null.

### `POST /v1/driver/payments` → 201 (driver.claim_payment, renewal)
Live or paused: `{ "period_start": "2026-12-01" }` (or `"2026-12"`, or omitted = the month due) → the
payment, `claimed`, the whole month, the full monthly price. 409 `not_due` more than 4 days before the
month (December from 27 Nov; also a later month while one is unpaid; state = the driver); 409
`already_claimed` (state = that payment) for an open claim or a confirmed month; 422 `bad_period`.
Pre-live statuses keep D1's `not_approved`. Admin push "Ravi Kumar says they've paid ₹1199."

### `POST /v1/admin/payments/{id}/confirm` for a renewal
One transaction: lock the driver (`FOR NO KEY UPDATE`), then the payment (`claimed` → `confirmed`, else
409 `wrong_status`); `subscription_until` = the month's end. Live: push `driver_payment_confirmed`
"Payment received. You're paid till 31 Dec." Paused: `live`, `paused_at`/`hold_until` cleared, status
event; rides on his (still held) slots that are `needs_driver` (`driver_paused`) with no offer mid-pick
come back to him when they fit (offers closed `cancelled`, interested drivers told, rider "Ravi is driving
you after all …"); covered rides stay; released slots don't come back. Push `driver_reactivated` "Your
account is active again. You're paid till 31 Dec." Reject is D1's.

### `GET /v1/driver/earnings?month=2026-12` → 200 (earnings.month)
`{ "month", "month_name", "total" (upi + cash), "upi", "cash", "upi_count", "cash_count", "commission": 0,
"not_paid", "not_paid_count", "rides", "unpaid_rides": [ { "ride_id", "local_date", "local_pickup_time",
"rider_id", "rider_name", "fare", "driver_paid_mark" } ], "regular_riders": [ { "rider_id", "name",
"initials", "series_id", "days": "Mon, Wed, Fri", "ways": "one way" | "both ways", "since": "Nov", "fare",
"line" } ] }`: the driver's completed rides of the month by `driver_paid_mark` (unmarked = not paid).
422 `bad_month`.

### Sweeper steps (after `close_offers`, before `pause_status`; counts under `renewal`)
| Step | Due | Action |
|---|---|---|
| `renewal_reminders` | 10:00 local 3 days before the 1st, the 1st, the 3rd (only the latest due kind; none after the 4th) | live drivers not paid through the month, no claimed/confirmed payment for it, no `subscription_reminders` row of that kind → row + push `renewal_reminder`: "Your December fee of ₹1199 is due on 1 Dec." / "… is due. Pay by 4 Dec to keep getting requests." / "1 day left to pay your December fee." |
| `subscription_lapse` | today > `subscription_until` + 4 | lock the driver; still live, no confirmed payment for the month, no `claimed` claim under 72 h old → `paused`, `paused_at`, `hold_until` = today + 6, one-time switch off; each assigned ride from today to `hold_until` with pickup ahead → `needs_driver` (`driver_paused`, `previous_driver_id` = him) with a one-ride offer (round 1 even under 10 min); on_the_way rides untouched; slots keep him; each affected rider `driver_unavailable` "Ravi isn't available from 5 Dec. We're finding you drivers for your rides."; driver `driver_paused` "Your account is paused. Your riders are held for you until 11 Dec." |
| `release_held_slots` | paused, `hold_until` < today, still has slots | lock the driver, then each series; R4's slot release (reason `driver_paused`, the slot offer does **not** exclude him); his assigned rides of those slots → `needs_driver`; waiting rides stay; each rider `slot_finding_driver` "We're finding you a new regular driver for Mon, Wed and Fri."; driver `driver_riders_released` "Your riders have been offered to other drivers." |
| `generate_rides` | (R2) | a slot whose driver is paused: rides created `needs_driver` (`driver_paused`) with a one-ride offer, no rider push |

Ride `reason_line` for `driver_paused`: "Ravi isn't available" (the reason isn't shared).

## Admin (D1)

Admin session only (403 `admins_only`). `cmd/admin` wraps these (`pending`, `show`, `verify`,
`reject-item`, `approve`, `reject`, `confirm-payment`, `reject-payment`).

### `GET /v1/admin/pending` → 200
`{ "drivers": [ <driver> … ], "payments": [ <payment> … ] }`: drivers in `submitted` and payments in
`claimed`, oldest first.

### `GET /v1/admin/drivers/{id}` → 200 (admin.show_driver)
The driver, each file item with `url` (= `read_url`), a 10-minute signed link. 404.

### `POST /v1/admin/drivers/{id}/review-item` → 200 (admin.review_item)
`{ "item": "licence", "state": "verified" | "rejected", "reason": "photo blurred" }` → the item (with
`driver_status`). Only while `submitted` (409 `wrong_status`); a reason is required to reject. When
the last pending item is reviewed and any is rejected, the driver moves to `changes_needed` and gets
one push listing every rejected item: "A few things need fixing: {items}. Open the app to see why."

### `POST /v1/admin/drivers/{id}/approve` → 200 / `POST /v1/admin/drivers/{id}/reject` → 200
Approve: only when all eleven items are verified (409 `items_not_verified` with `unverified`), from
`submitted` (409 `wrong_status`); push "You're approved. Choose your plan to go live."
Reject `{ "reason" }`: from `submitted`, `changes_needed` or `approved`; status `rejected` for good;
push "We can't approve your application. Open the app for details."

### `POST /v1/admin/payments/{id}/confirm` → 200 / `POST /v1/admin/payments/{id}/reject` → 200
`{ "payment": <payment>, "driver": <driver> }`. Confirm, in one transaction: the payment becomes
`confirmed` only if still `claimed` (else 409 `wrong_status`, no second push), `subscription_until`
becomes the period's end, an `approved` (or `paused`) driver becomes `live`; push "You're live. New
requests for {vehicle type} drivers will show up in Requests." Reject `{ "reason" }`: `rejected`;
push "We couldn't find your payment. Open the app to try again."; the driver can claim again.

### Files: `PUT /storage/driver-docs/…?op=put&exp=&ct=&sig=`, `GET /storage/driver-docs/…?op=get&…`
The signed upload and read links (dev and tests: files kept by ride-api in memory or under
`STORAGE_DIR`; links on `PUBLIC_URL`, signed with `STORAGE_SECRET`). 403 `bad_signature` /
`link_expired`.

### Eligibility
A driver receives offers only when `status = 'live'` and `subscription_until` ≥ today (local date),
for their vehicle type and city. Every events row for a status change has
`data.old_status` / `data.new_status` (driver ids for driver changes, payment ids for payments).

## Internal and dev

### `POST /internal/sweep` → 200
Runs the sweeper once and records a `sweeper_runs` row. Steps, each finding what is due from `pickup_at`
offsets and marker columns (no deadlines table):

| Step | Due | Action | Too-late limit |
|---|---|---|---|
| `close_offers` | `expires_at` passed (or `closing` for over 5 minutes: a crashed run) | the pick (series, slot and one-ride offers) | one-ride: no new round under 10 minutes before pickup, and a late sweep with under 10 minutes left picks nobody: failed (`no_driver`; `missed_by_outage` + admin push once pickup has passed) |
| `end_series` | `ends_on` < today (first run after local midnight) | R5: active, paused (or no_driver_found) → `ended`, `ended_at` set, slots `active = false` (driver kept), a running pause ended early / a future one cancelled, live offers closed `cancelled`; conditional on status, repeats change nothing; no rider push | — |
| `pause_status` | every run (due at local midnight) | a series with a pause covering today → `paused`; a paused series whose pause is over → `active`; conditional, repeats change nothing; finished pauses marked closed | — |
| `generate_rides` | every run | rides up to max(start + 13, today + 14) (never after a scheduled end's last ride / `ends_on`) for active and paused series, `assigned` with the slot's driver, else (no slot driver, or the slot's driver on leave that date) `needs_driver` with its one-ride offer (none while a slot offer runs for the slot); dates inside a pause are created `skipped` (`pause`); existing rows are left alone | — |
| `on_my_way_check` | `assigned` and now ≥ pickup − 15 min | driver → ride locks; `needs_driver`; rider "{driver} hasn't started yet. We're finding you another driver."; one-ride offer | now ≥ pickup: `failed`, `missed_by_outage`, no offer, one admin push "{n} rides missed by outage" per run |
| `fail_unfilled` | `needs_driver`, pickup passed, no live offer | `failed`, `no_driver`; rider told | — |
| `evening_reminder` | `assigned`, `reminder_sent_at` null, 20:00 local the day before | one push per driver "Tomorrow: 2 rides. First at 08:30, Priya, Koramangala → Whitefield." (`data.ride_ids`), marker set | from 23:00 no push, markers still set |
| `close_stale_rides` | `on_the_way` and now ≥ pickup + 4 h | `completed`, `close_reason` `auto_closed` (event data `reason`), admin push "Ride {id} closed automatically" | — |
| `send_outbox` | unsent rows | FCM, retries with backoff, 5 tries | — |

Needs `Authorization: Bearer $SWEEP_TOKEN` when `SWEEP_TOKEN` is set.
`{ "close_offers": { "closed": 1, "assigned": 1, "errors": 0 }, "end_series": 0, "pause_status": 0, "generate_rides": 0,
  "rides": { "evening_reminder": 1, "evening_reminder_too_late": 0, "on_my_way_check": 0, "missed_by_outage": 0,
             "failed_no_driver": 0, "close_stale_rides": 0 }, "send_outbox": 7 }`

### `POST /dev/clock/advance` → 200 (only with `ENABLE_DEV_ROUTES=true`; refused in production)
`{ "minutes": 15 }` moves the server clock forward, so `sim close-offers` can close rounds at once.

### `GET /health` → `{ "ok": true }`

### `GET /v1/map/style.json`, `/v1/map/sprite…`, `/v1/map/tiles/…`, `/v1/map/fonts/…`
The Ola Maps proxy for the app's map views (404 `no_map` without `OLA_MAPS_API_KEY`).

## Pushes

Written to `notification_outbox` in the same transaction as the change; sent by the sweep.
`data` always has `kind`, plus `series_id` / `offer_id`.

| kind | To | Title / body |
|---|---|---|
| `offer_new` | eligible drivers, round 1 | "New regular ride" / "Koramangala → Whitefield, Mon/Wed/Fri 08:30, ₹197 a ride" |
| `offer_still_open` | rounds 2–3, drivers not already interested | "Still open" / same |
| `offer_won` | picked driver | "You got it" / "You're Priya's regular driver: Mon, Wed, Fri at 08:30 from 20 Nov." |
| `offer_lost` | other interested drivers (not picked, clashed, ineligible) | "Request closed" / "This one went to another driver." |
| `offer_withdrawn` | interested drivers when the rider cancels | "Request withdrawn" / "The rider withdrew this request." |
| `series_active` | rider | "Driver confirmed" / "Ravi will drive you Mon, Wed and Fri from Fri 20 Nov" |
| `series_no_driver` | rider | "No driver yet" / "No driver yet. Try again or change the time." |
| `driver_changes_needed` | driver | "A few things need fixing" / "A few things need fixing: Driving licence. Open the app to see why." |
| `driver_approved` | driver | "You're approved" / "You're approved. Choose your plan to go live." |
| `driver_rejected` | driver | "Application closed" / "We can't approve your application. Open the app for details." |
| `driver_live` | driver | "You're live" / "You're live. New requests for auto drivers will show up in Requests." |
| `driver_payment_rejected` | driver | "Payment not found" / "We couldn't find your payment. Open the app to try again." |
| `admin_driver_submitted` | every admin | "Driver to review" / "Ravi Kumar is waiting for review" |
| `admin_payment_claimed` | every admin | "Payment to confirm" / "Ravi Kumar says they've paid ₹400" |
| `driver_reminder` | driver, 20:00 the day before | "Tomorrow's rides" / "Tomorrow: 2 rides. First at 08:30, Priya, Koramangala → Whitefield." (`ride_ids`, `date`) |
| `ride_on_the_way` | rider | "Ravi is on the way" / "Ravi is on his way." |
| `ride_arrived` | rider | "Ravi has arrived" / "Ravi has arrived at Koramangala." |
| `ride_rider_late` | driver | "Rider running late" / "Priya is running about 5 minutes late." |
| `ride_no_show` | rider | "Ride missed" / "Ravi waited 10 minutes and had to leave. This ride is marked as missed." |
| `ride_completed` | rider | "You've arrived" / "You've arrived. Pay Ravi ₹197 by UPI or cash." |
| `ride_needs_driver` | rider | "Finding another driver" / "Ravi can't make your 08:30 ride on Wednesday. We're finding you another driver." or "Ravi hasn't started yet. We're finding you another driver." |
| `ride_driver_found` | rider | "New driver" / "Suresh (auto, KA 02 AB 7765) will pick you up Wednesday at 08:30." |
| `ride_failed` | rider | "No driver for this ride" / "We couldn't find a driver for your 08:30 ride on Wednesday. Please make your own way. Nothing is owed." |
| `offer_ride` | eligible drivers | "One ride" (later rounds "Still open") / "One ride to cover: Wed 18 Nov at 08:30, Koramangala → Whitefield, ₹197" |
| `admin_rides_missed` | every admin | "Rides missed" / "1 ride missed by outage" |
| `ride_skipped` / `ride_unskipped` | driver | "Ride skipped" / "Priya skipped Wed 18 Nov, 08:30." · "Ride back on" / "Priya is riding again on Fri 20 Nov, 08:30." |
| `ride_time_changed` | driver | "Ride time changed" / "Priya moved Wed 18 Nov to 08:45." |
| `ride_taken_away` / `slot_taken_away` | driver | "Ride moved" / "Priya's Wednesday ride moved to 09:30, which doesn't fit your day, so it goes to another driver. Your other rides with Priya stay." |
| `slot_time_changed` | driver | "Regular time changed" / "Priya now goes at 08:15 every Wednesday from 18 Nov." |
| `series_paused` / `series_unpaused` | slot drivers | "Priya is paused from Mon 23 Nov to Sun 6 Dec. You keep their days." / "Priya is back from Mon 30 Nov." |
| `ride_finding_driver` / `slot_finding_driver` | rider | "We're finding a driver for Fri 20 Nov at 08:30." / "… for Wednesdays at 09:30." |
| `offer_slot` | eligible drivers | "New regular ride" / "Koramangala → Whitefield, every Wed at 09:30, ₹197 a ride" |
| `slot_driver_found` | rider | "New regular driver" / "Suresh will drive you on Wednesdays at 09:30." |
| `slot_no_driver` | rider | "No regular driver yet" / "No regular driver for Wednesdays yet. We'll try for each ride." |
| `offer_withdrawn` (ride) | interested drivers | "Request withdrawn" / "The rider no longer needs this ride." |
| `admin_ride_auto_closed` | every admin | "Ride closed" / "Ride {id} closed automatically" |
| `ride_needs_driver` (leave) | rider | "Finding another driver" / "Ravi is off on Wednesday. We're finding you another driver." |
| `ride_covered` | regular driver | "Ride covered" / "Suresh is covering your Wednesday ride with Priya." |
| `ride_driver_back` | rider | "Driver back" / "Ravi is driving you after all on Wednesday at 08:30." |
| `slot_finding_driver` (D4) | rider | "Finding a new driver" / "Ravi has stopped driving you on Wednesdays. …" or "Ravi's day off is now Friday. …" |

Ride pushes carry `ride_id` (and `series_id`) in `data`.

## One-time rides (R6 rider, D6 driver)

A one-time ride is a `rides` row with `kind = 'one_time'`, no series or slot, carrying its own route
(`pickup_lat/lng/label`, `drop_lat/lng/label`), `vehicle_type` (the ride type, e.g. `cab_sedan`),
`cab_class`, `distance_km`, `trip_minutes`, `usual_payment`, `booked_for` (`now`/`later`),
`cancel_reason`, `cancelled_at`, `cancelled_by`, `retry_of`. Series rides keep `kind = 'series'` and
leave those null. From assignment on it is an ordinary ride: the R2/D3 ride actions, payment marks,
rating, the evening reminder and the On my way check work unchanged. No PIN (HLD ruling).
With the feature switch off every one-time call answers 409 `one_time_off`.

Finding a driver reuses the one-ride offer (`offers.kind = 'ride'`, `window_seconds`, `radius_km`):

- **Now**: 30-second rounds; round radius 5, 8, 12 km (straight line). Recipients, worked out when the
  round opens: live, paid, the ride type, `one_time_on`, a location under 2 minutes old within the radius,
  no ride `on_the_way`, not off today (day off / leave), and time to spare (travel to pickup + trip +
  travel to the next ride's pickup + 10 min before that pickup). A round with nobody moves on to the
  next radius; after round 3 the ride fails (`no_driver`). At the pick (driver → ride → offer locks,
  shuffled): the same checks against the driver's rides and slots, then straight to `on_the_way` with
  `pickup_at = now + travel`, `busy_until = pickup + trip + 10 min`; the switch stays as it was.
- **Later**: 5-minute rounds to every eligible driver of the type not on leave or their day off that
  date (no switch, location or radius rules), like a cover ride; picked → `assigned`. Up to 3 rounds,
  then failed. A round opens even with nobody in it.
- **Pick on read**: `GET /v1/rides/{id}` (rider or driver) and `GET /v1/offers/{id}` first move an
  open offer past `expires_at` to `closing` with a conditional update (one winner) and run the pick;
  the sweeper's `close_offers` is the fallback.

### `POST /v1/one-time-rides/quote` → 200 (one_time.quote, rider)
Body `{ "pickup": {lat,lng,label}, "drop": {…}, "when": "now" }` or `{ …, "when": "later",
"pickup_at": RFC3339 }`. Answer `{ "booked_for", "pickup_at", "pickup", "drop", "distance_km",
"trip_minutes", "ride_types": [ { "ride_type", "label", "description", "seats", "fare",
"trip_minutes", "distance_km", "available", "none_nearby", "min_away", "nearest_km", "away_line" } ] }`.
Fare = base + per km × road km (straight line × 1.4), at least the minimum. `min_away` is the nearest
available (round-1 recipient) driver's minutes, now only; `none_nearby` true when there is none (always
false later). 422 `bad_time` (under 1 hour, over 7 days, not on a 5-minute step).

### `POST /v1/one-time-rides` → 201 (one_time.book, rider)
Body: the quote body plus `"ride_type"` (alias `vehicle_type`) and `"payment_method": "upi"|"cash"`
(default the rider's usual). Answer `{ "ride": <ride>, "offer": { "id", "kind", "round", "status",
"expires_at" } }`, the ride `needs_driver`. 409 `none_nearby` (now, nobody in round 1's radius),
409 `active_one_time_exists` (a now-ride of the rider's is `needs_driver` or `on_the_way`; also a
partial unique index), 422 `bad_time`, 422 `bad_ride_type`, 422 `bad_payment_method`.

### `POST /v1/one-time-rides/{id}/retry` → 201 (one_time.retry, rider)
"Try again" on a failed one-time ride: a new ride (`retry_of` = the failed one) and round 1 with the
same details; the failed ride stays. 409 `not_failed`; later rides re-check the window (422 `bad_time`).

### `POST /v1/rides/{id}/cancel` → 200 (ride.cancel, rider)
Body `{ "reason"? }`. Free while searching (closes the offer, outcome `cancelled`) and once on the way
until the driver arrives; after arrival 422 `reason_required`. Later rides: 409 `too_close_to_pickup`
under 1 hour before pickup. Otherwise 409 `wrong_status` (also for series rides: skip them instead).
The driver, if any, is pushed "{rider} cancelled the ride."; their busy window is free again.

### One-time fields on the ride object
`kind`, `booked_for`, `ride_type`, `cab_class`, `eta_minutes` (on the way, not arrived: minutes to
`pickup_at`), `can_cancel`, `cancel_needs_reason`, `cancel_until` (later rides), `cancel_reason`,
`cancelled_at`, `cancelled_by`, `retry_of`, `make_it_weekly` (completed: `{ "pickup", "drop",
"ride_type", "weekday", "local_pickup_time" }`, R6.6's card), and on every ride `book_one_time`
(failed and the feature is on: R4.3's / R6.3's button). `state_label` reads "Finding a driver" /
"{driver} will pick you up" for one-time rides. `GET /v1/rides/next` also lists the rider's one-time
rides that are searching, booked or on the way, or failed/ended in the last hour (R6.7).

### Offers for one-time rides (`GET /v1/offers`, `GET /v1/offers/{id}`)
The usual offer object with `series_id` zero, `ride_id`, `one_time: true`, `booked_for`,
`window_seconds` (30 or 300), `radius_km` (now), `trip_minutes`, `pickup_km` and `pickup_minutes` (now:
the driver's distance to the pickup), `keep_all: true`. Interest after the window: 409 `offer_closed`.

### `GET /v1/driver/one-time-requests` → 200, `PUT` → 200 (one_time.switch, driver)
PUT body `{ "open": true|false }` (alias `on`; optional `lat`, `lng` saved as the location). Answer
`{ "enabled", "open", "on_at", "requests_stop_at", "requests_stop_time", "next_regular": { "ride_id",
"pickup_at", "local_pickup_time", "rider", "from", "to", "distance_km" } | null, "today": { "count",
"received", "fares" }, "commission": 0, "location_at" }`. `requests_stop_at` = next regular pickup
today − travel there from the last location (20 min if unknown) − 10 min − 10 min (the shortest ride
worth sending); null with no regular ride left today. 409 `not_eligible` (not live / plan lapsed).
On my way for a regular ride, and the sweeper (no location for 10 minutes), turn the switch off.
`GET /v1/driver/run` also carries this object as `one_time`.

### `POST /v1/driver/location` → 204 (ride.location without a ride, driver)
`{ "lat", "lng", "accuracy" }`. Accepted while the switch is on or a ride is on the way (409
`not_on_the_way` otherwise); overwrites `driver_locations` (`ride_id` = the ride on the way, else null).
The app sends it every 30 seconds while the switch is on.

### Sweeper
`one_time_switch_off` (after the ride tasks, before `send_outbox`): drivers with the switch on, on for
10 minutes and no location for 10 minutes → off, push "One-time rides switched off: we lost your
location." Counts: `one_time_switch_off`.

### Pushes
| kind | to | text |
|---|---|---|
| `offer_ride_now` | recipients, now round | "Ride now" / "Ride now: 1.4 km away, ₹103" (`data.priority` high, `sound` ring) |
| `offer_ride` | recipients, later round | "One-time ride" / "One-time ride Sat 09:00: 14th Main → Forum Mall, ₹103" |
| `offer_won` | picked driver | "You've got it. Head to 14th Main, HSR Layout." / "You'll pick up Kavya Saturday at 09:00." |
| `offer_lost` | other interested drivers | "This one went to another driver." |
| `ride_driver_found` | rider | "Imran is 7 min away." / "Farhan will pick you up Saturday at 09:00." |
| `ride_failed` | rider | "No auto available right now." / "We couldn't find a driver for Saturday 09:00." |
| `ride_cancelled` | driver | "Kavya cancelled the ride." |
| `one_time_off` | driver | "One-time rides switched off: we lost your location." |

## Account and ending a series (R5)

Rider session only (a driver gets 403 `riders_only`); another rider's series or ride: 403 `forbidden`.
Account deletion is out of scope (support handles it in the POC), so there is no `DELETE /v1/me`.

### `GET /v1/account` → 200 (account.get)
`{ "id", "name", "phone", "usual_payment", "series": [card…], "past": [card…], "month": { "month": "2026-11",
"rides", "completed", "marked_paid", "paid_amount", "not_marked", "not_marked_amount", "line" }, "month_rides",
"month_not_marked", "has_series" }`. `series` is every series not ended, newest first; `past` is ended series
whose `ended_at` is within 30 days. A card is the series object plus `chip` ("Active", "Paused until Mon 7 Dec",
"Finding your driver", "No driver yet", "Ends Fri 27 Nov"; past: "Ended 23 Nov"), `route` ("Koramangala ⇄
Whitefield"), `days` ("Mon, Wed and Fri"), `fare`, `paid_to` (a first name or "your drivers"), `fare_line`,
`driver` (when every weekday has the same driver, else null), `last_ride_line` ("Your last ride is Fri 27 Nov,
18:30."), `can_end`, `can_keep`, `is_past`. `usual_payment` is the newest live series' method.

The series object (everywhere) now also has `ends_on`, `end_reason`, `ended_at`, `last_ride` (`{ "ride_id",
"local_date", "day", "direction", "pickup_at", "local_pickup_time", "label": "Fri 27 Nov, 18:30" }` or null),
`created_at` and `status_label` (the chip).

### `GET /v1/rides/history?month=YYYY-MM` → 200 (rides.history)
Default this month. `{ "month", "months": [this month and the 5 before], "summary": { "rides", "completed",
"marked_paid", "paid_amount", "not_marked", "not_marked_amount", "line": "4 rides · ₹540 marked paid · 1 not
marked" }, "rides": [{ "id", "series_id", "kind", "local_date", "day", "pickup_at", "local_pickup_time",
"direction", "from", "to", "route", "driver": {…} | null, "driver_name", "status", "outcome": "completed" |
"skipped" | "missed" | "no_driver", "outcome_label", "fare", "paid_mark": "upi" | "cash" | null (the rider's
mark), "paid_label": "UPI" | "Cash" | "Not marked", "can_mark_paid", "mark_until" }] }`, newest first; past
rides with an outcome only (booked and cancelled rides are not listed). 422 `bad_month` (malformed, in the
future, or more than 5 months before this month).

### `POST /v1/series/{id}/usual-payment` → 200 (series.set_usual_payment; `PUT` also accepted)
`{ "usual_payment": "upi" | "cash" }` → the series. Drivers see it on ride cards (`usual_payment` on rides and
`/v1/driver/run`). 409 `ended`; 422 `bad_payment_method`.

### `POST /v1/series/{id}/end/preview` → 200 (series.end.preview)
`{ "series", "driver_name", "line": "Choose your last ride. Ravi is told right away.", "choices": [{ "ride_id",
"local_date", "day", "direction", "pickup_at", "local_pickup_time", "label", "ends_on", "cancels": [ride ids],
"cancel_count", "button_label": "End after Fri 27 Nov" }], "now": { "cancels", "cancel_count", "button_label" },
"reasons": [{ "code", "label" }], "pause_instead" }`. Choices, in pickup order: every ride of the series that is
`assigned` or `needs_driver` and more than 1 hour away (outbound or return; never skipped or cancelled). Changes
nothing. 409 `wrong_status` (finding_driver: use cancel-request; ended).

### `POST /v1/series/{id}/end` → 200 (series.end)
`{ "last_ride_id": "…", "reason": "…" }` or `{ "now": true, "reason": "…" }`. Reasons: `changing_job`,
`working_from_home`, `too_expensive`, `unhappy_with_rides`, `something_else` (free text up to 200 chars is
kept as given) → `{ "series", "ends_on", "ended", "last_ride", "rides_cancelled": [ride ids] }`.
One transaction: every distinct driver of the slots (and of booked rides ahead) locked in id order (`FOR NO
KEY UPDATE`), then the series, then the rides. Allowed for active, paused and no_driver_found series.
- With a last ride (allowed iff now < its pickup − 1 h): `ends_on` = its local date, `end_reason` kept, the
  series stays active/paused until the sweeper's `end_series`. Every ride picked up after it that is
  `assigned`, `needs_driver` or skipped by a pause → `cancelled`, `cancel_reason` `series_ended` (the row is
  kept, `driver_id` kept for history); rider-skipped rides stay skipped. Their one-ride offers and the
  series' slot offers close `cancelled`; interested drivers get "The rider no longer needs this ride.".
- `now`: every ride whose pickup is still ahead and that is booked (no 1-hour cutoff; a ride already on the
  way is kept) is cancelled the same way, and the series is `ended` at once: `ended_at`, `ends_on` = today,
  slots inactive (driver kept), the pause closed, every live offer closed.
- One `events` row for the series (`series.end_scheduled` or `series.ended`), one per cancelled ride.
- Pushes: each slot driver "Priya's last ride with you is Fri 27 Nov, 18:30. Your Mon/Wed/Fri 08:30 and
  18:30 are free from then." (their own last ride; "Priya has ended their commute." for now or when they
  have none left); cover drivers holding a cancelled ride "Priya has ended their commute. Your Monday ride is
  cancelled."; the rider nothing.
Errors: 409 `too_close_to_pickup` (state: the series; `cutoff_at`), 409 `wrong_status` (finding_driver,
ended), 422 `not_a_future_ride` (past, skipped, cancelled, on the way, or not this series' ride).
A driver's On my way on a ride the end cancelled: 409 `wrong_status` (the ride lock serialises them).

### `POST /v1/series/{id}/keep` → 200 (series.keep, "Keep my commute")
→ `{ "series", "rides_restored": [ids], "rides_offered": [ids], "rides_paused": [ids] }`. Until the last ride
starts (is picked up): same locks; `ends_on`, `end_reason` cleared; each ride cancelled by the end that is
still more than 1 hour away comes back: inside a pause → skipped (`pause`); `assigned` to its slot driver if
it still fits their day (live, not on leave or day off, no clash), else `needs_driver` with a one-ride offer
(5-minute window, up to 3 rounds, the slot driver excluded) and the rider's "Finding a driver" push. Each slot
driver: "Priya is keeping their commute. Your Mon/Wed/Fri rides continue.". 409 `already_ended` (ended, or
the last ride has started), 409 `no_end_scheduled`.

### `POST /v1/auth/sign-out` → 204 (auth.sign_out, any role)
`{ "fcm_token": "…" }` removes that device row if it is the caller's (another user's token is left alone;
no token: all the caller's devices) and ends this session. Rides are unaffected; pushes to a user with no
device are recorded as sent with `notification_outbox.outcome = 'no_device'` (otherwise `delivered`).

### Database (migration 008)
`series.ends_on`, `end_reason`, `ended_at`, `end_last_ride_id`, `end_requested_at`;
`rides.cancel_reason = 'series_ended'`; `notification_outbox.outcome`.

### Test seed
`testkit.WithSeed("r5")`: the r3 seed without Anil (Priya's six-slot S-17 and Ankit's weekday series with
Ravi; Suresh and Meena live, paid to 31 Dec). No rides.
