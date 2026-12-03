import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/dialer.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';
import 'package:rider/ui/widgets.dart' show PrimaryButton;

// Every R2 test reaches the screens through this file, so a different path
// is fixed here only.
import 'package:rider/features/home/next_ride_card.dart';
import 'package:rider/features/ride/arrived_screen.dart';
import 'package:rider/features/ride/in_ride_screen.dart';
import 'package:rider/features/ride/track_ride_screen.dart';

import 'app_harness.dart';
import 'r1_robot.dart';

export 'package:rider/features/home/next_ride_card.dart';
export 'package:rider/features/ride/arrived_screen.dart';
export 'package:rider/features/ride/in_ride_screen.dart';
export 'package:rider/features/ride/track_ride_screen.dart';

/// Drives flow R2 (spec "R2 and D3: The Daily Ride", rider side) the way a
/// rider would: an R1 commute with Ravi, then one ride whose driver side is
/// played by hooks on the demo backend while the test moves the shared clock.
///
/// HLD overrides: there is NO PIN step (the rider never sees a PIN; the
/// driver goes I've arrived → Start ride) and no "confirmed" state (the
/// evening message is a reminder only).
///
/// NAMES THE R2 TESTS RELY ON (agreed with the implementer; everything else
/// is found by the spec's copy):
///
/// Screens and widgets:
///   NextRideCard   package:rider/features/home/next_ride_card.dart (R2.1, on Home)
///   TrackRideScreen package:rider/features/ride/track_ride_screen.dart (R2.2)
///   InRideScreen   package:rider/features/ride/in_ride_screen.dart (R2.3)
///   ArrivedScreen  package:rider/features/ride/arrived_screen.dart (R2.4 "You're there")
///   Home reads rides.next whenever it opens and on any ride push. Track ride
///   opens TrackRideScreen, which polls ride.live every 10 s and also asks at
///   once on a push for its ride; once picked_up_at is set it becomes
///   InRideScreen, once the ride is completed ArrivedScreen. A ride that
///   became rider_no_show shows the R2.5 card on Home.
///
/// RiderApi (core/api.dart), implemented by FakeRiderApi and HttpRiderApi:
///   Future<List<Ride>> nextRides();            // GET  /v1/rides/next
///   Future<Ride> ride(String id);              // GET  /v1/rides/{id}
///   Future<LiveRide> live(String id);          // GET  /v1/rides/{id}/live
///   Future<void> runningLate(String id);       // POST /v1/rides/{id}/running-late (409 already_sent, wrong_status)
///   Future<Ride> markPaid(String id, PaymentMethod method);  // POST /v1/rides/{id}/paid {mark}
///   Future<Ride> rate(String id, {required int stars, List<String> tags = const [], String? note});
///                                              // POST /v1/rides/{id}/rate; tags are API values
///                                              // on_time, smooth_driving, clean_vehicle, good_route
///   The old upcomingRides / liveRide / markPayment / rateRide may go.
///
/// Models (core/models.dart):
///   enum RideStatus { assigned, needsDriver, onTheWay, completed, riderNoShow, failed, skipped, cancelled }
///   Ride{id, seriesId, status: RideStatus, stateLabel, pickupAt (DateTime), direction: RideDirection,
///        fare, pickup/drop: Place (title = API label), driver: Driver? (name, firstName, phone, plate,
///        upiId), arrivedAt, pickedUpAt, completedAt (DateTime?), runningLate (bool),
///        riderPaidMark (PaymentMethod?), riderStars (int?), riderTags (List<String>), riderNote (String?)}
///   LiveRide{status: RideStatus, stateLabel, position: GeoPoint?, positionAgeSeconds (int?),
///        stale (bool), etaMinutes (int?), arrivalAt (DateTime?), pin (String?, always null), ride: Ride}
///   ApiException(code, message, {state})
///
/// FakeRiderApi hooks that play the driver (and the backend) for the rider's
/// NEXT ride (the first of nextRides(), unless [rideId] is given); each
/// behaves as the API would at the shared clock's now:
///   driverOnMyWay({String? rideId})  assigned → on_the_way; the driver's position (about
///                                    2 km away) is recorded at now; pushes ride_on_the_way
///   arrive({String? rideId})         arrived_at = now; position at the pickup; ride_arrived
///   start({String? rideId})          picked_up_at = now
///   end({String? rideId})            completed; ride_completed
///   driverNoShow({String? rideId})   rider_no_show; ride_no_show
///   driverGivesUp({String? rideId})  needs_driver ("Finding another driver"); ride_needs_driver
///   noDriverFound({String? rideId})  failed, no_driver ("No driver found"); ride_failed
///   skipRide({String? rideId})       skipped (as R3 will do it)
///   The driver's position is only refreshed by these hooks, so moving the
///   clock on makes it stale (over 1 minute: "Last seen {n} min ago").
///   pushTokens (List<String>) as before.
///   A hook only changes the backend: the app finds out at its next read
///   (Home opening, the 10-second poll, or a push the test delivers).
///
/// Keys: labelKey of the button's label (snake_case, apostrophes and
/// articles dropped), e.g. track_ride, skip, call, im_running_late, sent,
/// share_trip, sos, call_112 (the SOS confirm), copy, paid_by_upi,
/// paid_in_cash, done, report_problem_with_this_ride, got_it; stars
/// star_1 … star_5; the note field note_for_ravi. Kept from R1: tab.*,
/// home.commute and the rest of R1Robot's list. Chips and tags are found by
/// their text.

/// The demo commute's first ride: Thu 22 Oct 2026, 8:40 AM, Home (HSR
/// Layout) → Embassy Tech Village, a sedan with Ravi; back at 6:30 PM.
final firstPickup = DateTime(2026, 10, 22, 8, 40);
final firstReturn = DateTime(2026, 10, 22, 18, 30);
const driverName = 'Ravi';
const demoPlate = 'KA 01 AB 1234';
const demoUpi = 'ravi.kumar@okbank';
const pickupTitle = 'Home';
const dropTitle = 'Embassy Tech Village';

class R2Robot extends R1Robot {
  R2Robot._(super.tester, this.api, TestClock clock) : super(clock: clock);

  final FakeRiderApi api;

  DateTime get now => clock.value;

  /// Signs in, requests the demo commute, lets the demo backend's first
  /// round pick Ravi (15 minutes on the shared clock: now 9:15 AM, Wed 21
  /// Oct), lands on Home with the next ride card.
  static Future<R2Robot> start(
    WidgetTester tester, {
    Size size = phoneSize,
    FakeRiderApi Function(DateTime Function() now)? backend,
    PushService push = const NoPush(),
  }) async {
    final clock = TestClock(testNow);
    final api = backend?.call(clock.now) ?? FakeRiderApi(now: clock.now);
    await pumpRiderApp(tester, api: api, size: size, push: push, clock: clock);
    final robot = R2Robot._(tester, api, clock);
    await robot.requestR1();
    await robot.advance();
    expect(find.text('Driver confirmed'), findsWidgets);
    expect(find.byType(NextRideCard), findsOneWidget);
    return robot;
  }

  /// A short, bounded settle: polls and countdowns keep timers running, so
  /// pumpAndSettle is not used once a ride is live.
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

  /// Reads the demo backend outside the test's fake async zone. An error
  /// the call throws is rethrown here (runAsync would report it and return null).
  Future<T> read<T>(Future<T> Function() call) async {
    Object? error;
    StackTrace? stack;
    late T value;
    await tester.runAsync(() async {
      try {
        value = await call();
      } catch (e, s) {
        error = e;
        stack = s;
      }
    });
    final e = error;
    if (e != null) Error.throwWithStackTrace(e, stack ?? StackTrace.current);
    return value;
  }

  Future<Ride> nextRide() async => (await read(api.nextRides)).first;

  Future<Ride> rideById(String id) => read(() => api.ride(id));

  /// Sets the shared clock to [minutes] before the first pickup and opens
  /// Home again (it reads rides.next on opening).
  Future<void> minutesBeforePickup(int minutes, {DateTime? pickup}) async {
    clock.value = (pickup ?? firstPickup).subtract(Duration(minutes: minutes));
    await reopenHome();
  }

  /// Moves the shared clock and lets an open Track ride screen poll once.
  Future<void> advanceMinutes(int minutes) async {
    clock.advance(Duration(minutes: minutes));
    await poll();
  }

  /// One 10-second poll of ride.live (fake time only; the clock stays).
  Future<void> poll() async {
    await tester.pump(const Duration(seconds: 10));
    await settle(5);
  }

  /// Runs a driver-side hook, then lets the open screen see it at its next poll.
  Future<void> driver(void Function() hook) async {
    hook();
    await poll();
  }

  /// R2.1 → R2.2.
  Future<void> openTrack() async {
    await tap('track_ride');
    expect(find.byType(TrackRideScreen), findsOneWidget);
  }

  /// Gets to Track ride with Ravi on the way: 20 minutes before pickup,
  /// On my way, then Track ride from Home.
  Future<void> trackWithDriverOnTheWay() async {
    await minutesBeforePickup(20);
    api.driverOnMyWay();
    await reopenHome();
    await openTrack();
  }

  /// Ravi on the way, arrived, picked up: InRideScreen.
  Future<void> rideInProgress() async {
    await trackWithDriverOnTheWay();
    clock.advance(const Duration(minutes: 19));
    await driver(api.arrive);
    clock.advance(const Duration(minutes: 2));
    await driver(api.start);
    expect(find.byType(InRideScreen), findsOneWidget);
  }

  /// The ride through to completion: ArrivedScreen.
  Future<void> rideCompleted() async {
    await rideInProgress();
    clock.advance(const Duration(minutes: 40));
    await driver(api.end);
    expect(find.byType(ArrivedScreen), findsOneWidget);
  }

  /// Whether the button or link with [k] is there and can be tapped.
  bool tappable(String k) => isTappable(tester, key(k));

  /// Records dialled and opened URIs instead of opening them.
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
}

/// Whether [f] finds a widget that responds to a tap: a [PrimaryButton]
/// with onPressed, or the first InkWell / button / GestureDetector at or
/// under it with a handler.
bool isTappable(WidgetTester tester, Finder f) {
  if (f.evaluate().isEmpty) return false;
  final root = tester.widget(f.first);
  if (root is PrimaryButton) return root.onPressed != null && !root.loading;
  final handlers = find.descendant(
    of: f.first,
    matching: find.byWidgetPredicate((w) => w is InkWell || w is ButtonStyleButton || w is GestureDetector || w is PrimaryButton),
    matchRoot: true,
  );
  for (final e in handlers.evaluate()) {
    final w = e.widget;
    if (w is PrimaryButton) return w.onPressed != null && !w.loading;
    if (w is InkWell) return w.onTap != null;
    if (w is ButtonStyleButton) return w.enabled;
    if (w is GestureDetector) return w.onTap != null;
  }
  return false;
}

/// "8:40 AM", as the rider app shows times.
String time12(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
}
