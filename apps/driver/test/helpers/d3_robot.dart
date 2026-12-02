import 'package:driver/core/dialer.dart';
import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Every D3 test reaches the screens through this file, so a different path
// is fixed here only.
import 'package:driver/features/today/cant_do_ride_screen.dart';
import 'package:driver/features/today/navigate_screen.dart';
import 'package:driver/features/today/ride_complete_screen.dart';
import 'package:driver/features/today/today_screen.dart';

import 'driver_harness.dart';
import 'driver_robot.dart';

export 'package:driver/features/today/cant_do_ride_screen.dart';
export 'package:driver/features/today/navigate_screen.dart';
export 'package:driver/features/today/ride_complete_screen.dart';
export 'package:driver/features/today/rider_not_here_screen.dart';
export 'package:driver/features/today/today_screen.dart';

/// Drives flow D3 (spec "R2 and D3: The Daily Ride", driver side) the way
/// Ravi would: Today's run → On my way → pickup → (no-show) → drop-off →
/// Ride complete; and "Can't do this ride". Shared by the D3 widget tests,
/// the D3 flow test and integration_test/d3_e2e_test.dart.
///
/// HLD overrides: NO PIN step (I've arrived → Start ride with no PIN boxes;
/// ride.start takes no PIN) and no "confirmed" state (the 20:00 message is a
/// reminder only).
///
/// NAMES THE D3 TESTS RELY ON (agreed with the implementer; everything else
/// is found by the spec's copy):
///
/// Screens (package:driver/features/today/<snake_name>.dart):
///   TodayScreen (D3.1)       the Today tab of DriverShell; reads rides.schedule
///                            (run) each time it opens
///   NavigateScreen (D3.2 pickup, then D3.4 drop-off after Start ride); opened
///                            by On my way (or Start navigation) on the next ride
///   RiderNotHereScreen (D3.3) opened by "Rider not here?" once enabled
///   CantDoRideScreen (D3.5)  opened by ⋯ → "Can't do this ride" on Today
///   RideCompleteScreen (D3.6) opened by End ride
///   Each screen takes its ride from the API/arguments; no test builds one
///   directly.
///
/// DriverApi (core/api.dart), implemented by FakeDriverApi and HttpDriverApi:
///   Future<DriverRun> run({DateTime? from, int days = 1});  // GET /v1/driver/run?from=YYYY-MM-DD&days=n
///   Future<DriverRide> onMyWay(String id);                 // POST /v1/driver/rides/{id}/on-my-way
///   Future<void> sendLocation(String id, double lat, double lng, double accuracy); // POST …/location
///   Future<DriverRide> arrived(String id);                 // POST …/arrived
///   Future<DriverRide> start(String id);                   // POST …/start  body {} (no PIN)
///   Future<DriverRide> end(String id);                     // POST …/end
///   Future<DriverRide> noShow(String id);                  // POST …/no-show
///   Future<DriverRide> markPayment(String id, PaymentMark mark); // POST …/payment {mark}
///   Future<DriverRide> flag(String id, List<String> tags); // POST …/flag {tags}
///   Future<DriverRide> cantMakeIt(String id, {String? reason}); // POST …/cant-make-it {reason?}
///   Errors: ApiException(code, message, {state}) with API.md's codes
///   (too_early, ride_reassigned, wrong_status, too_soon, not_started,
///   not_completed, too_late, not_on_the_way).
///
/// Models (core/models.dart):
///   enum RideStatus { assigned, needsDriver, onTheWay, completed, riderNoShow, failed, skipped, cancelled }
///   enum PaymentMark { upi, cash, notPaid }       // API upi | cash | not_paid
///   DriverRun{from (DateTime), days, planPaidTill (DateTime?), rideCount, regularRiders, rides: List<DriverRide>}
///   DriverRide{id, seriesId, status: RideStatus, pickupAt (DateTime), riderFirstName, pickupLabel,
///     dropLabel, fare, usualPayment: PaymentMethod, onMyWayOpensAt, noShowOpensAt (DateTime?),
///     arrivedAt, pickedUpAt, completedAt (DateTime?), driverPaidMark (PaymentMark?),
///     driverFlags (List<String>), giveUpReason (String?)}
///
/// FakeDriverApi (core/fake_api.dart), D3 behaviour:
///   New constructor flag `seedRun` (default false, so the D1/D2 tests keep
///   their week): with it, the demo driver Ravi (demoPhone) holds his regular
///   rides 14 days ahead of the clock's today: Priya Mon/Wed/Fri 08:30
///   Koramangala → Whitefield (₹197, usually UPI, 51 min, 15.1 km) and Ankit
///   every weekday 09:50; both `assigned`. planPaidTill is set (he is live).
///   Every endpoint follows API.md's rules on the injected clock (On my way
///   from 60 min before pickup, no-show from 10 minutes after the later of
///   arrival and pickup, give-up while assigned and before pickup, payment
///   marks until local midnight); a ride given up drops out of run().
///   Hooks that play the other side (each changes the backend only; the app
///   finds out at its next read or push):
///     rideReassigned(String rideId)   the 15-minute check got there first: needs_driver,
///                                     no longer Ravi's (On my way → 409 ride_reassigned)
///     riderRunningLate(String rideId) pushes `ride_rider_late` on [pushes]; the pickup
///                                     screen shows "Priya is running about 5 minutes late."
///   Records: Map<String, String?> gaveUp (ride id → reason given to cant-make-it).
///
/// core/dialer.dart (as in the rider app): `Future<bool> Function(Uri uri) openUri`,
///   a top-level variable Call / Call again / SOS go through (tel:{phone},
///   tel:112); tests replace it to record calls. The rider's phone is on the
///   ride (Priya: FakeDriverApi.riderPhone, 9000000101).
///
/// Keys: labelKey of the button's label: on_my_way, start_navigation,
///   ive_arrived, start_ride, end_ride, call, rider_not_here, call_again,
///   mark_no_show_and_leave, keep_waiting, give_up_this_ride, keep_it,
///   received_by_upi, received_in_cash, not_paid_yet, report_problem,
///   navigate_to_next_pickup, back_to_todays_run, sos, back.
///   The ⋯ button of a ride on Today: more.{rideId}; its menu item is found
///   by the text "Can't do this ride". Reason and flag chips by their text.
///   Bottom bar tab.today / tab.requests / tab.earnings / tab.account (D2).
class D3Robot extends DriverRobot {
  D3Robot(super.tester, super.h);

  /// A short, bounded settle: countdowns and the 10-second location timer
  /// keep running, so pumpAndSettle is not used on ride screens.
  Future<void> settle([int frames = 10]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  @override
  Future<void> tapFinder(Finder f) async {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (f.evaluate().isEmpty) {
      await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(f);
    await settle(3);
    await tester.tap(f);
    await settle();
  }

  /// Moves the shared clock and lets the screens tick (bounded).
  @override
  Future<void> advance(Duration d) async {
    h.clock.advance(d);
    await tester.pump(const Duration(seconds: 1));
    await settle(5);
  }

  /// Sets the shared clock to [t] and lets the screens tick.
  Future<void> at(DateTime t) async {
    h.clock.value = t;
    await tester.pump(const Duration(seconds: 1));
    await settle(5);
  }

  /// Reads the demo backend outside the test's fake async zone.
  Future<T> read<T>(Future<T> Function() call) async => (await tester.runAsync(call)) as T;

  Future<DriverRun> run({int days = 1}) => read(() => api.run(days: days));

  Future<DriverRide> priyaRide() async => (await run()).rides.firstWhere((r) => r.riderFirstName == 'Priya');

  Future<DriverRide> ankitRide() async => (await run()).rides.firstWhere((r) => r.riderFirstName == 'Ankit');

  /// The ride [id] as it is now, from a 14-day run (null once it left the run).
  Future<DriverRide?> rideNow(String id) async {
    final rides = (await run(days: 14)).rides;
    for (final r in rides) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Opens Today (read again each time it opens).
  Future<void> openToday() async {
    if (find.byType(TodayScreen).evaluate().isNotEmpty) await tap('tab.requests');
    await tap('tab.today');
    expect(find.byType(TodayScreen), findsOneWidget);
  }

  Future<void> signInToToday() async {
    await signIn();
    await openToday();
  }

  /// On my way on the next ride's card; ends on NavigateScreen.
  Future<void> onMyWay() async {
    await tap('on_my_way');
    if (find.byType(NavigateScreen).evaluate().isEmpty && key('start_navigation').evaluate().isNotEmpty) {
      await tap('start_navigation');
    }
    expect(find.byType(NavigateScreen), findsOneWidget);
  }

  /// Signed in at 8:09 on Wed 18 Nov, On my way tapped: the pickup screen.
  Future<void> toPickup() async {
    await signInToToday();
    await at(DateTime(2026, 11, 18, 8, 9));
    await onMyWay();
  }

  /// … I've arrived at 8:29.
  Future<void> toArrived({DateTime? arrivedAt}) async {
    await toPickup();
    await at(arrivedAt ?? DateTime(2026, 11, 18, 8, 29));
    await tap('ive_arrived');
  }

  /// … Start ride at 8:31 (no PIN): the drop-off screen.
  Future<void> toDropOff() async {
    await toArrived();
    await at(DateTime(2026, 11, 18, 8, 31));
    await tap('start_ride');
    expect(find.textContaining('Dropping Priya · arrive '), findsOneWidget);
  }

  /// … End ride at 9:22: Ride complete.
  Future<void> toRideComplete() async {
    await toDropOff();
    await at(DateTime(2026, 11, 18, 9, 22));
    await tap('end_ride');
    expect(find.byType(RideCompleteScreen), findsOneWidget);
  }

  /// ⋯ → "Can't do this ride" on [rideId]'s row: D3.5.
  Future<void> openCantDo(String rideId) async {
    await tap('more.$rideId');
    await tapText("Can't do this ride");
    expect(find.byType(CantDoRideScreen), findsOneWidget);
  }

  /// Whether the button or link with [k] is there and can be tapped.
  bool tappable(String k) => isTappable(tester, key(k));

  /// Records dialled URIs instead of opening them.
  List<Uri> recordCalls() {
    final calls = <Uri>[];
    final original = openUri;
    openUri = (uri) async {
      calls.add(uri);
      return true;
    };
    addTearDown(() => openUri = original);
    return calls;
  }

  /// The code of the ApiException [call] throws, or null when it succeeds.
  Future<String?> errorCode(Future<Object?> Function() call) => read(() async {
        try {
          await call();
          return null;
        } on ApiException catch (e) {
          return e.code;
        }
      });
}

/// Wed 18 Nov 2026, 7:00 AM: the spec's running example day (Priya 08:30,
/// Ankit 09:50).
final d3Now = DateTime(2026, 11, 18, 7);
final priyaPickup = DateTime(2026, 11, 18, 8, 30);
final ankitPickup = DateTime(2026, 11, 18, 9, 50);

/// The driver app on [d3Now] (or [now]) with the demo backend: Ravi's run,
/// no open offers.
Future<D3Robot> d3App(WidgetTester tester, {DateTime? now, Size size = phoneSize}) async {
  final h = await pumpDriverApp(tester, now: now ?? d3Now, size: size, backend: (clock) => FakeDriverApi(now: clock, seed: false, seedRun: true));
  return D3Robot(tester, h);
}

/// Whether [f] finds a widget that responds to a tap: the first InkWell /
/// button / GestureDetector at or under it with a handler.
bool isTappable(WidgetTester tester, Finder f) {
  if (f.evaluate().isEmpty) return false;
  final handlers = find.descendant(
    of: f.first,
    matching: find.byWidgetPredicate((w) => w is InkWell || w is ButtonStyleButton || w is GestureDetector),
    matchRoot: true,
  );
  for (final e in handlers.evaluate()) {
    final w = e.widget;
    if (w is InkWell) return w.onTap != null;
    if (w is ButtonStyleButton) return w.enabled;
    if (w is GestureDetector) return w.onTap != null;
  }
  return false;
}
