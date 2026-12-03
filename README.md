# Commute ride apps

Riders book regular daily or weekly commutes (and one-time rides) by bike, auto or cab, with one regular driver at a fixed fare per ride. Drivers pay a flat monthly plan fee instead of commission. Payments are off-platform in v1: riders pay drivers directly by UPI or cash.

Designs, flows and rules live in the design canvas and the Rider and Driver App specs.

## Repository layout

| Path | What it is |
|---|---|
| `apps/rider/` | Rider app (Flutter, Android + web) |
| `apps/driver/` | Driver app (Flutter, Android + web) |
| `backend/` | API and worker (Go, Postgres) |
| `render.yaml` | Hosting: API, worker and Postgres on Render |
| `.github/workflows/` | CI: tests, screenshots, APK and web builds, emulator tests, end-to-end tests |

Both apps share one structure: `lib/core/` (the API interface, its demo backend `fake_api.dart`
and HTTP client `http_api.dart`, models), `lib/features/` (screens per flow) and `lib/ui/` (design
tokens and widgets).

## Build order

| Flow | Status |
|---|---|
| R1 + D2 Create a series and get a driver (spec build-order steps 1–5: backend) | Built: series request, offer rounds, the pick, sweeper, simulator |
| R1 rider app (step 6): New commute with per-day times and arrive-by, ride type, Review and request, Home cards for finding / active / no driver yet | Built: demo and real mode |
| D2 driver app (step 7): Requests, Request detail (I'm interested / withdraw), Your week | Built: demo and real mode; Your week opens from Today and from the win banner |
| R2 + D3 The daily ride: backend (generation, evening reminder, On my way and its 15-minute check, location, arrived, start, no-show, end, payment marks, rating, give up) | Built |
| R2 rider app: Home next-ride card (R2.1), Track ride (R2.2), In the ride (R2.3), Arrived, pay and rate (R2.4), no-show notice (R2.5). No PIN step (HLD) | Built: demo and real mode |
| D3 driver app: Today's run (D3.1), Pickup and Drop-off (D3.2, D3.4), Rider not here (D3.3), Can't do this ride (D3.5), Ride complete (D3.6), location while on the way | Built: demo and real mode (real builds send no GPS position yet) |
| R3 Skip, change and pause: backend (cutoff, fit check, one-ride and slot offers, pauses, schedule.month) | Built |
| R3 rider app: Schedule (R3.2) with the day sheet, Skip a ride (R3.1), Change a time for one date or every weekday (R3.3), Pause (R3.4), the paused card and "Pause starts" on Home (R3.5) | Built: demo and real mode |
| R4 + D4 Driver can't make it and time off: backend (one-ride and slot offers, leave, regular days, day-off change) | Built |
| R4 rider app: Finding another driver (R4.1), cover line and Replacement found (R4.2), No driver found (R4.3), new weekday driver line (R4.4), running-late banner on Track ride (R4.5) | Built: demo and real mode |
| D4 driver app: Take time off (D4.1), Time off with live cover status, change or cancel (D4.2), Your regular days with Stop a weekday and Change day off (D4.3), One ride to cover (D4.4), covering lines and Cover tags (D4.5) | Built: demo and real mode |
| R6 + D6 One-time rides: backend (quote, book now or later, 30-second and 5-minute rounds, pick on read, cancel, retry, the driver switch and location, sweeper switch-off) | Built |
| R6 rider app: "Where to?" on Home and R4.3's "Book a one-time ride" (only while `GET /v1/me` says `one_time_rides_enabled`), Plan a ride with saved places and Schedule for later (R6.1), Choose a ride (R6.2), Finding a driver with Try again / Try another ride type (R6.3), Track ride with Call and Cancel (R6.4, cancel sheet with reasons after arrival), Arrived with "Make it a weekly ride" (R6.6), the Home card for one-time rides (R6.7). No PIN (HLD) | Built: demo and real mode |
| D6 driver app: "Take one-time rides" on Today with "Requests stop at" (D6.0; the position every 30 s while on), the full-screen 30-second request (D6.1), "One-time ride" cards on Requests (D6.1b), Pickup straight away when picked, the one-time Ride complete with today's totals (D6.2) | Built: demo and real mode (real builds have no GPS: the switch sends the last drop-off or next pickup) |
| R5 Account | To do |
| D1 Driver registration, verification and subscription: backend and `cmd/admin` | Built |
| D1 driver app: Sign up, Documents, Vehicle, Day off, Verification, Plan, Pay and go live, "You're live" on Requests | Built: demo and real mode |
| D5 Subscription renewal: backend (subscription.get, renewal claims, reminders, lapse, hold and release, reactivation, earnings.month) | Built |
| D5 driver app: Earnings (D5.1) with the plan card, Renewal due (D5.2), Account paused (D5.3) on Today, the Today chip, Account | Built: demo and real mode |

## Rider app

```sh
cd apps/rider
flutter pub get
flutter run                                                    # demo mode
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080    # real backend (emulator → this machine)
```

**Demo mode** (no `API_BASE_URL`) runs on a built-in fake backend (`lib/core/fake_api.dart`), so every flow works without a server:

* Sign in with any Indian mobile number; the code is always `123456`.
* Pick "Home" (search "HSR") and "Embassy Tech Village" (search "Embassy") for the demo commute.
* After "Request a regular driver", Home shows "Finding your driver". Each round of offers lasts 8 seconds in demo mode (15 minutes on the backend); when it closes, the demo driver Ravi is picked and Home shows the next ride card (R2.1) with "Driver confirmed". 20 seconds later the first ride plays itself out at 20× speed: Ravi taps On my way (Track ride opens from Home: his position, "{n} min away", Call, "I'm running late"), arrives, starts the ride (no PIN), ends it, and "You're there" asks you to pay and rate.
* Track ride polls ride.live every 10 seconds while it is open (`RiderApp.livePollEvery`; null turns the timer off). The demo backend's hooks play the driver in tests: `driverOnMyWay`, `arrive`, `start`, `end`, `driverNoShow`, `driverGivesUp`, `noDriverFound`, `skipRide` (each on the next ride unless given a `rideId`). Like the backend, it hands a ride that is still `assigned` at pickup − 15 minutes to another driver.
* **R3** (`lib/features/schedule/`): the Schedule tab and Home's "Full schedule" open `ScheduleScreen` (month grid, legend, "This month", Pause commute, Change times, the pause banner); tapping a date opens `RideActionsSheet` (Skip and Undo skip act at once; Change time opens `ChangeTimeScreen`). Home's Skip opens `SkipScreen`; Schedule's "Change times" opens `ChangeWeekdayScreen`; "Pause commute" opens `PauseScreen`. A running pause turns Home's card into the paused card (End pause early, View schedule). Every change is allowed until 1 hour before the earlier of the old and new pickup; the app greys actions out on its clock, the server decides. The demo backend enforces the same rules: Ravi also drives someone every weekday 09:50–10:30 (`driverOtherRides`, 14 minutes away) and has Sundays off (`driverDayOff`), so moving the demo commute to 9:30 AM doesn't fit and asks "Change anyway"; a weekday that goes to another driver shows "We're finding a driver for Wednesdays" on Home until its slot offer (`roundLength`) picks Suresh. Hooks: `addCoverRide(pickupAt, dropAt)` gives Ravi another ride that day, `closeSlotOffers()`. Dates more than 14 days ahead come from `schedule()` with no ride id and are created on first change, as on the backend.
* **R4** (Home's `NextRideCard`, `lib/features/ride/replacement_screen.dart`, Track ride): a ride that needs a driver shows "Finding another driver" with the reason (`Ride.reasonLine`), "Skip this ride" and "Details"; a cover shows the cover's name with a "Cover" tag and "{regular} is back on {date}", and Details opens `ReplacementScreen` (Okay / Skip that ride instead); a failed ride shows "No driver found … Please make your own way. Nothing is owed." with Got it (`RiderApi.dismissRide`, kept on the device: rides.next then moves on to the series' next ride). Track ride shows "{driver} is running about {n} min late" with Call while the live ETA lands over 10 minutes after pickup. Demo hooks: `driverCantMakeIt(rideId)`, `driverTakesLeave(from, [to])`, `coverPicked(rideId, name)`, `noCover(rideId)`.
* "Share trip" copies the trip to the clipboard (no share-sheet plugin yet).
* Choosing the **Woman driver** preference means nobody is interested: after 3 rounds Home shows "No driver yet" with Try again, Change times or ride type, and Cancel request.

**Real mode** (`--dart-define=API_BASE_URL=…`) talks to the backend over HTTP (`lib/core/http_api.dart`) and keeps the rider signed in across restarts (session token in Android Keystore / iOS Keychain). Debug builds may use plain HTTP to a dev machine; release builds need HTTPS. On a phone over USB or wireless debugging, `adb reverse tcp:8080 tcp:8080` lets the app use `http://127.0.0.1:8080`.

### Tests

```sh
flutter test --exclude-tags screenshots          # unit, widget and whole-flow tests
flutter test --tags screenshots --update-goldens # renders every screen to test/screenshots/goldens/
RIDER_API_URL=http://localhost:8080 flutter test --tags contract   # same API script, demo vs real backend
flutter test integration_test -d <device>        # flows on a phone or emulator (demo mode)
flutter test integration_test/r1_e2e_test.dart integration_test/r2_e2e_test.dart \
  -d <device> --dart-define=API_BASE_URL=http://10.0.2.2:8080   # flows against the real backend
```

Each flow has unit tests (`test/core/`, `test/features/ride/ride_tracker_test.dart`), widget tests per screen (`test/features/`), a flow test at three phone sizes (`test/flows/`), screenshots, and integration tests. The widget tests and the on-device runs share "robots" (`test/helpers/r1_robot.dart`, `r2_robot.dart`).

The **contract test** (`test/contract/`) runs one script of `RiderApi` calls against the demo backend and the real one, so the two can't drift apart unnoticed.

## Driver app

```sh
cd apps/driver
flutter pub get
flutter run                                                    # demo mode
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080    # real backend
flutter test                                                   # unit, widget and flow tests
```

**Demo mode** uses the code `123456` for every number.

* `9000000201` signs in as Ravi Kumar (auto), already live. Requests shows Priya's regular ride
  (Koramangala → Whitefield, Mon/Wed/Fri 08:30) and a one-ride cover. Tap "I'm interested" on
  Priya's: when its window closes (90 seconds in demo mode, 15 minutes on the backend) you're
  picked, a green banner says so, and Your week shows her rides tagged "New rider".
* Today (D3.1) shows Ravi's run: Ankit's ride 40 minutes from now, so On my way works at once.
  On my way → the pickup screen (a simulated position is sent every 10 seconds and moves towards
  the pickup) → I've arrived → Start ride (no PIN) → End ride → Ride complete: Received by UPI /
  in cash / Not paid yet, a flag about the rider, the next ride. "Rider not here?" opens 10 minutes
  after the later of arrival and pickup; ⋯ → "Can't do this ride" gives one ride up. Your week opens
  from Today.
* Any other number is a new driver (D1). Use "New driver? Sign up" on the first screen (or sign in
  with the new number): name, city, terms, code; then the seven documents (photos from the camera
  or gallery, plus a UPI ID), the vehicle and its three photos, the day off, and Submit for review.
  A pretend admin approves everything 5 seconds later; choose the plan, tap "I've paid", and 5
  seconds later you're live on Requests. `9000000101` is a rider's number and can't sign up.

**Real mode.** Sign in with a seeded driver's number (Ravi is `9000000201`), or sign up a new
number and play the admin with `go run ./cmd/admin` (`pending`, `show`, `verify`, `reject-item`,
`approve`, `reject`, `confirm-payment`, `reject-payment`). The app routes by the driver's status
on launch (sign-up, documents, verification, Requests). There is no push channel yet: the
verification and payment screens read the driver when opened, on resume, on pull-down and every
15 seconds while waiting. Upload links the backend signs for `localhost` are sent to the app's
API host instead, so `PUBLIC_URL` can stay at its default for the emulator.

The daily ride (D3): position goes through `LocationSource` (`lib/core/location.dart`): demo
mode uses `SimulatedLocationSource`, tests `FakeLocationSource` or none, and real builds
`NoLocationSource` until a GPS plugin is added, so a real driver's position isn't sent yet.
`DriverApp.locationEvery` (10 s) and `tickEvery` (1 s, how often ride screens look at the clock)
can be set to null to turn those timers off. Call, SOS and Start navigation go through `openUri`
(`lib/core/dialer.dart`, url_launcher); tests replace it. `FakeDriverApi(seedRun: true)` seeds
Ravi's regular rides (Priya Mon/Wed/Fri 08:30, Ankit weekdays 09:50) for 14 days; its hooks
`riderRunningLate`, `riderPaid` and `rideReassigned` play the rider and the sweeper, and like the
backend it hands over a ride still `assigned` at pickup − 15 minutes.

Time off and regular days (D4): Your week has "Take time off" (`AddLeaveScreen`: From/To, the
rides affected by rider, "Take {n} days off"), "Time off" (`TimeOffScreen`: "Who's covering"
with each ride's live status, read again every 10 seconds while open, and "Change or cancel time
off") and "Your regular days" (`RegularDaysScreen`: the weekly day off with Change →
`ChangeDayOffScreen`, and ⋯ → "Stop driving {rider} on {weekday}s" → `ReleaseSlotScreen`); the
Account tab links to the same screens. One-ride offers show "One ride" / "Still open" on
Requests and open as "Cover one ride" with a m:ss countdown; a won cover joins Today and Your
week with a "Cover" tag and Requests says "You're covering {rider}, {day} {time}". The demo
backend follows the backend's leave rules (from today, at most 30 days, no overlap, rides within
15 minutes left out; cancel/shorten gives back only rides still finding a cover); hooks
`coverTaken(rideId, name)`, `noCoverFound(rideId)`, `addRideOffer({round})`, `openNextRound(id)`;
in demo mode (`autoCoverAfter`) "Suresh Murthy" covers each ride 20 seconds after it is offered.
Ravi's day off is Sunday.

Subscription renewal (D5, `lib/features/renewal/`, `lib/features/earnings/`, `lib/features/account/`):
`plan()` is subscription.get for a live or paused driver (`Plan.state` paid / due / claimed / paused,
`Plan.renewal` with the backend's labels). Earnings (`EarningsScreen`) shows the month's fares as
marked (arrows for earlier months; "Not paid yet" lists the rides with "Mark paid"), the regular
riders and the plan card (`PlanCard`: Manage, Pay now, "Checking your payment", Pay and reactivate),
which Account shows too. Pay now / Manage open `RenewalScreen` (D5.2: amount, pay-by date, UPI ID and
reference with Copy, "I've paid ₹{price}", then "Checking your payment"); Today shows "{month} fee due ·
{n} days left" in its header while due, and while paused shows D5.3 (`RenewalView` with `PausedBanner`:
riders and their cover status, the hold date, "I've paid ₹{price}, reactivate") instead of the run;
it returns once the admin confirms. Requests shows "New requests are paused" during the grace and
while paused. The demo backend follows the backend's renewal rules (`lib/core/renewal_rules.dart`) on
its clock: due from 3 days before the 1st, no offers after `subscription_until`, paused on the first
read after the 4th unless a claim under 3 days old waits (rides to hold_until go to covers), slots
released after the hold, reactivation on confirm. Hooks: `setSubscriptionUntil(date)`, `lapseNow()`,
plus D1's `adminConfirmPayment` / `adminRejectPayment` and D4's `coverTaken`. The bank transfer
details in `renewal_screen.dart` are placeholders.

Photos go through `ImageSource` (`lib/core/image_source.dart`): the app uses `image_picker`; tests
inject their own. The demo backend's admin hooks (`adminApprove`, `adminRequestChanges`,
`adminReject`, `adminConfirmPayment`, `adminRejectPayment`) also send the push the backend would,
so open screens update.

## Backend

Go 1.24+, Postgres 16 (with the `btree_gist` extension). Being rewritten to the R1–R6 / D1–D6 specs on
branch `spec-rewrite`; R1+D2 (series request, driver interest, the pick), D1 and the daily ride
(R2+D3) are done.

```sh
cd backend
export DATABASE_URL=postgres://app:app@localhost:5432/commute_dev
go run ./cmd/db seed   # wipe and load the spec world: rider Priya, auto drivers Ravi, Meena, Anil, Suresh
FIXED_OTP=123456 ENABLE_DEV_ROUTES=true RUN_SWEEPER_IN_API=true go run ./cmd/server
go test ./...          # needs Postgres: DATABASE_URL, else postgres://app:app@localhost:5432/commute_test
./build.sh             # the production binaries in bin/: server, worker, db, sim
```

Layout: `cmd/` holds the four programs. `internal/travel` (distance, travel time, fares) and
`internal/scheduling` (weekdays, start dates, arrive-by, the clash check) are pure rules;
`internal/offers` is the series request and the pick; `internal/sweeper` the timed work;
`internal/notify` the outbox and FCM; `internal/httpapi` the HTTP API; `internal/store` the pool and
migrations (embedded); `internal/seed` config and the spec seed; `internal/testkit` runs the API
in-process for `test/integration`. Every endpoint is in [`backend/API.md`](backend/API.md).

| Variable | Meaning |
|---|---|
| `DATABASE_URL` | Postgres connection string (`DB_SIMPLE_PROTOCOL=true` behind a transaction pooler) |
| `FIXED_OTP` | Dev only: every sign-in code is this |
| `ENABLE_DEV_ROUTES` | Dev only: `POST /dev/clock/advance`, so the simulator can close offers at once |
| `RUN_SWEEPER_IN_API` | Run the sweeper inside the API every `SWEEP_EVERY_MS` (default a minute) |
| `SWEEP_TOKEN` | When set, `POST /internal/sweep` needs `Authorization: Bearer <token>` |
| `HEARTBEAT_URL` | Pinged after every sweep (Healthchecks.io) |
| `OTP_SECRET` | Key for hashing sign-in codes; required in production |
| `MSG91_AUTH_KEY`, `MSG91_OTP_TEMPLATE_ID` | Send codes by SMS (else codes are logged) |
| `OLA_MAPS_API_KEY` | Place search and the app's street map from Ola Maps (else the demo places) |
| `MAP_TILE_CACHE_MB` | Size of the map tile cache (default 64; `0` turns it off) |
| `CORS_ORIGINS` | Comma-separated web origins allowed to call the API |
| `FCM_SERVICE_ACCOUNT_JSON` | A Firebase service account's JSON key, to send pushes through FCM (else they are logged) |

With `APP_ENV=production` the server refuses to start with `FIXED_OTP` or `ENABLE_DEV_ROUTES`, or
without `OTP_SECRET`.

**Processes.** `cmd/server` is ride-api. Timed work is the sweeper's `RunOnce`: close offers whose
window has passed and run the pick, keep rides created 14 days ahead, send queued pushes; each run is
a `sweeper_runs` row. In production Cloud Scheduler calls `POST /internal/sweep` every minute; on
Render, `cmd/worker` runs the same loop.

**Playing the drivers** (or use the driver app):

```sh
go run ./cmd/sim offers --drivers ravi
go run ./cmd/sim interested --series <id or prefix> --drivers ravi,meena,anil
go run ./cmd/sim close-offers          # move the server clock 15 min (dev routes) and sweep now
```

## Going live

1. **Render.** Create an account, then *New → Blueprint* and pick this repository: `render.yaml` creates the API, the worker and Postgres in Singapore. Enter the keys it asks for (below). Then, once, open the API's *Shell* and run `./bin/db seed-config` to load fare rules and ride types (the server also does this on start). It never deletes data. The blueprint starts as **staging** (`APP_ENV=staging`): there is no SMS yet, so each sign-in code is written to the API's log in Render, where you read it to sign in.
2. **SMS (MSG91), before real riders.** Register your sender and an OTP template on DLT through MSG91; the template text must contain `##OTP##`. In `render.yaml`, add `MSG91_AUTH_KEY` and `MSG91_OTP_TEMPLATE_ID` to `commute-api` (as `sync: false`) and set `APP_ENV` to `production` on both services; Render then asks for the two keys. Production refuses to start without them. Codes are limited to one every 30 seconds and five an hour per phone, and wrong guesses count across resends.
3. **Maps (Ola Maps).** Create a project in the Ola Maps console and put its key in `OLA_MAPS_API_KEY`. The backend uses it for place search, road distances and routes, and serves the app's map (`/v1/map/…`: Ola's style trimmed to the base map, with tiles, fonts and sprite passed through and cached), so the key never reaches phones. Check Ola's terms on caching tiles; `MAP_TILE_CACHE_MB=0` turns the cache off.
4. **App.** In GitHub, set the repository variable `API_BASE_URL` to the API's URL (e.g. `https://commute-api.onrender.com`). CI then builds the APK and the web app in real mode.
5. **Web app.** In GitHub *Settings → Pages*, choose *Deploy from a branch* → `gh-pages`. CI publishes the web build there on every push to `main`.
6. **Push notifications** through the Firebase project `recurring-ride-share` (Android app `com.uberauto.rider`).
   - **App:** nothing to do. The project's client settings are built in (`lib/core/fcm_push.dart`); they aren't secrets, and no `google-services.json` is needed. To use another project, set the GitHub repository variables `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_SENDER_ID` and `FIREBASE_PROJECT_ID` (or pass them as `--dart-define`s locally).
   - **Worker:** in the Firebase console, *Project settings → Service accounts → Generate new private key*, and paste the whole JSON file into the worker's `FCM_SERVICE_ACCOUNT_JSON` on Render. This one is a secret: never commit it.

   Riders are asked to allow notifications once they have a commute. Tapping one opens that ride. Without Firebase, notifications are only logged and riders see changes in the app within 5 seconds.
7. **Driver app.** Real riders shouldn't get "Driver confirmed" from a stand-in: drivers need the driver app (or ops acting through `/v1/driver/*`) before launch.
