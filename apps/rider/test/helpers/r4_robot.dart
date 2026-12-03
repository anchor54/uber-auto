import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';

import 'app_harness.dart';
import 'r3_robot.dart';

export 'r3_robot.dart';

/// Drives flow R4 ("R4 and D4: Driver Can't Make It and Time Off", rider
/// side) on top of the R2/R3 demo commute: Home → Embassy Tech Village, every
/// weekday 8:40 AM, back 6:30 PM, a sedan with Ravi; the clock starts Wed 21
/// Oct 2026 9:15 AM on Home, the next ride Thu 22 Oct 8:40 AM.
///
/// The rider never searches: the demo backend's hooks play Ravi and the
/// other drivers, and the app finds out at its next read (Home opening, the
/// 10-second Track ride poll, or a push).
///
/// =====================================================================
/// NAMES THE R4 TESTS RELY ON (agreed with the implementer)
/// =====================================================================
///
/// FakeRiderApi hooks (each acts at the shared clock's now; returns the Ride):
///   Ride driverCantMakeIt(String rideId)
///       Ravi gives the ride up: `needs_driver`, driver null, finding = true,
///       reasonLine "Ravi can't make this ride", regularDriver = Ravi;
///       push ride_needs_driver. Other rides stay with Ravi.
///   Ride coverPicked(String rideId, String name)
///       the one-ride offer picks [name] (e.g. 'Suresh'): `assigned`,
///       driver.name starts with [name] (with a vehicle, plate and rating),
///       isCover = true, finding = false, regularDriver = Ravi,
///       regularDriverNextDate = Ravi's next ride of the series (not before
///       this ride's date).
///   Ride noCover(String rideId)
///       nobody fitted after 3 rounds: `failed`, failReason 'no_driver',
///       finding = false.
///   (R2's driverOnMyWay / arrive and R3's skipRides are used as before.)
///
/// Ride fields (core/models.dart; read from the API's is_cover, finding,
/// regular_driver, regular_driver_next_date, reason_line):
///   bool isCover; bool finding; Driver? regularDriver;
///   DateTime? regularDriverNextDate (date only); String? reasonLine.
///   A ride JSON without them reads as isCover false, finding false, nulls.
///
/// Screens (R4.x are states of Home's NextRideCard and Track ride, plus one
/// pushed screen); everything is found by the spec's copy:
///   R4.1  Home card: chip "Finding another driver"; the reason line
///         (Ride.reasonLine); "We're finding you another driver. We'll tell
///         you as soon as someone is confirmed."; buttons "Skip this ride"
///         (key skip_this_ride; the 1-hour cutoff applies) and "Details"
///         (key details).
///   R4.2  Home card for a cover ride: the cover's name, a "Cover" tag and the
///         cover line "{cover} is covering … {regular} is back on {date}".
///         Tapping the card's "Details" (key details), or the cover's name
///         when there is no Details button, opens the "Replacement found"
///         screen: "{…} {cover} will drive you.", "Same time, same vehicle
///         type. {regular} is back on {next date}.", the driver card with
///         "{rating} rating", "Same fare, paid to {cover}.", buttons "Okay"
///         (key okay: back to Home) and "Skip that ride instead" (key
///         skip_that_ride_instead: skips that ride, back to Home).
///   R4.3  Home card: chip "No driver found"; "We couldn't find a driver for
///         {day} {time}. Please make your own way. Nothing is owed."; no
///         "Book a one-time ride" (one-time rides are off); "Got it" (key
///         got_it) dismisses the card.
///   R4.5  Track ride: an orange banner "{driver} is running about {n} min
///         late" with Call, when the live ETA lands more than 10 minutes after
///         pickup; gone once the driver has arrived.
///   "Skip this ride" either skips at once or opens R3's SkipScreen with that
///   ride ticked; the robot handles both ([skipThisRide]).
class R4Robot {
  R4Robot._(this.r3);

  final R3Robot r3;

  R2Robot get r2 => r3.r2;
  WidgetTester get tester => r3.tester;
  FakeRiderApi get api => r3.api;
  TestClock get clock => r3.clock;
  DateTime get now => clock.value;

  /// The demo commute with Ravi, on Home at Wed 21 Oct 9:15 AM.
  static Future<R4Robot> start(WidgetTester tester,
          {Size size = phoneSize, PushService push = const NoPush(), FakeRiderApi Function(DateTime Function() now)? backend}) async =>
      R4Robot._(await R3Robot.start(tester, size: size, push: push, backend: backend));

  Finder key(String k) => find.byKey(Key(k));
  Future<void> tap(String k) => r3.tap(k);
  Future<void> tapFinder(Finder f) => r3.tapFinder(f);
  Future<void> settle([int frames = 10]) => r3.settle(frames);
  Future<T> read<T>(Future<T> Function() call) => r3.read(call);
  bool tappable(String k) => isTappable(tester, key(k));
  Future<void> reopenHome() => r3.reopenHome();

  /// Waits (bounded) for [f] and scrolls it into view.
  Future<void> see(Finder f) => r3.see(f);

  /// Whether some text on screen contains [s] (scrolls to it first).
  Future<bool> shows(String s) async {
    final f = find.textContaining(s);
    await see(f);
    return f.evaluate().isNotEmpty;
  }

  Future<Ride> nextRide() => r2.nextRide();
  Future<Ride> rideById(String id) => r2.rideById(id);

  /// Thursday 22 Oct's morning ride, as the backend has it now.
  Future<Ride> firstRide() => r3.rideOn(thu22Oct);

  // ------------------------------------------------------------ hooks

  /// Ravi gives up [rideId] (default: the first ride) and Home reads again.
  Future<Ride> driverCantMakeIt([String? rideId]) async {
    final id = rideId ?? (await firstRide()).id;
    final r = api.driverCantMakeIt(id);
    await reopenHome();
    return r;
  }

  /// The offer for [rideId] picks [name]; Home reads again.
  Future<Ride> coverPicked(String rideId, [String name = coverName]) async {
    final r = api.coverPicked(rideId, name);
    await reopenHome();
    return r;
  }

  /// Nobody fitted for [rideId]; Home reads again.
  Future<Ride> noCover(String rideId) async {
    final r = api.noCover(rideId);
    await reopenHome();
    return r;
  }

  // ------------------------------------------------------------ actions

  /// R4.1's "Skip this ride": at once, or through R3's SkipScreen.
  Future<void> skipThisRide() async {
    await tap('skip_this_ride');
    await settle();
    final skipScreen = R3Robot.screen('SkipScreen');
    if (skipScreen.evaluate().isNotEmpty) {
      final confirm = R3Robot.buttonStarting('Skip ');
      if (confirm.evaluate().isNotEmpty && isTappable(tester, confirm)) {
        await tapFinder(confirm.first);
      }
    }
    await settle();
  }

  /// Opens R4.2 "Replacement found" from Home's cover card.
  Future<void> openReplacement() async {
    await see(key('details'));
    if (key('details').evaluate().isNotEmpty) {
      await tap('details');
    } else {
      await tapFinder(find.textContaining(coverName).first);
    }
    await see(find.textContaining('will drive you'));
    expect(find.textContaining('will drive you'), findsWidgets, reason: 'R4.2 Replacement found');
  }
}

/// The cover driver the tests pick.
const coverName = 'Suresh';
