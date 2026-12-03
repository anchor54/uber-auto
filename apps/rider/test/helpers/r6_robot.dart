import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/dialer.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';
import 'package:rider/ui/widgets.dart' show PrimaryButton;

import 'app_harness.dart';
import 'r1_robot.dart';
import 'r2_robot.dart' show isTappable;

export 'r2_robot.dart' show isTappable, time12, InRideScreen, ArrivedScreen, TrackRideScreen, NextRideCard;

/// Drives flow R6 ("R6 and D6: One-Time Rides", rider side): Home's
/// "Where to?" → R6.1 Plan a ride → R6.2 Choose a ride → R6.3 Finding a
/// driver → R6.4 driver on the way (R2's Track ride) → R6.5 in the ride →
/// R6.6 arrived, pay and rate; R6.7 the Home card of a ride booked for later.
/// The demo backend's hooks play the drivers; the shared clock is moved by
/// the test. HLD: NO PIN anywhere (the rider never sees one).
///
/// Running example: the rider books an auto now from where they are (Home,
/// 14th Main, HSR Layout) to Forum Mall, Koramangala; Imran takes it.
/// Widget tests start at the harness clock, Wed 21 Oct 2026 9:00 AM.
///
/// =====================================================================
/// NAMES THE R6 TESTS RELY ON
/// (agreed: the class / method / hook names; the rest is this file's
/// assumption, kept in this one file so a different choice is fixed here)
/// =====================================================================
///
/// Screens and sheets, found by class name only (no import paths needed):
///   BookRideScreen      R6.1 "One-time ride" / "Where to?"
///   OneTimeQuoteScreen  R6.2 "Choose a ride"
///   FindingDriverScreen R6.3 "Finding your {type}" and its no-driver state
///   CancelRideSheet     the cancel sheet (reasons; a reason is needed once
///                       the driver has arrived)
///   R6.4/R6.5 reuse R2's TrackRideScreen / InRideScreen; R6.6 R2's
///   ArrivedScreen with the "make it weekly" card.
///
/// RiderApi (core/api.dart), FakeRiderApi and HttpRiderApi:
///   Future<OneTimeQuote> oneTimeQuote({required Place pickup, required Place drop, DateTime? pickupAt})
///       POST /v1/one-time-rides/quote; pickupAt null = now ("when":"now"),
///       else "when":"later" with pickup_at UTC. 422 bad_time.
///   Future<Ride> bookOneTime({required Place pickup, required Place drop, required RideType rideType,
///       DateTime? pickupAt, PaymentMethod? payment})
///       POST /v1/one-time-rides (ride_type, payment_method) → the answer's `ride`.
///       409 none_nearby, active_one_time_exists; 422 bad_time.
///   Future<Ride> retryOneTime(String id)          POST /v1/one-time-rides/{id}/retry → the new ride
///   Future<Ride> cancelRide(String id, {String? reason})  POST /v1/rides/{id}/cancel {reason?}
///       422 reason_required (after arrival), 409 too_close_to_pickup, wrong_status
///   Future<Me> me()   GET /v1/me; [Me].oneTimeRidesEnabled from one_time_rides_enabled
///       (the return type's name is free; only the field is used)
///   Feature off: every one-time call throws ApiException one_time_off.
/// Models (assumed field names):
///   OneTimeQuote{rideTypes: List<OneTimeOption>, distanceKm, tripMinutes}
///   OneTimeOption{type: RideType, fare: int, minAway: int?, noneNearby: bool}
///   Ride: seriesId null for a one-time ride; status/driver/failReason as before.
///
/// FakeRiderApi hooks (act at the shared clock's now):
///   oneTimeDriverFound(String rideId, String name)   (return value unused)
///       the pick: `on_the_way` with driver [name] (e.g. 'Imran'), a vehicle,
///       plate, rating and UPI ID; eta a few minutes. R2's arrive / start /
///       end (rideId:) then play the ride. For a later ride: `assigned`.
///   noneNearby()   (return value unused)
///       the rider's searching one-time ride (now or later) runs out of
///       rounds: `failed`, fail_reason `no_driver` (R6.3 "No {type} available
///       right now"; R6.7 "No driver found").
///   void setOneTimeEnabled(bool on)
///       the feature switch; off hides every one-time entry point.
///   FakeRiderApi(noDriverTypes: {...}) as before: those types read
///       "None nearby" on R6.2 (now) and can't be booked now.
///   nextRides() lists one-time rides (searching, booked, on the way, or
///       ended/failed in the last hour), as rides.next does.
///
/// Keys (labelKey of the button's label; the rest by the spec's copy):
///   home.whereTo            Home's "Where to?" (exists; hidden when off)
///   book_one_time_ride      R4.3's "Book a one-time ride" (only when on)
///   see_ride_options        R6.1
///   place.query, place.{id} the place search (as R1); "Drop-off" is tapped by text
///   "Schedule for later" (by text) opens the picker: day.YYYY-MM-DD and
///                           time.HH:MM options (as R1's time picker)
///   rideType.{configKey}    an R6.2 row (else the row's title text)
///   "Book {type}" / "Book {type} for {day} {time}": the PrimaryButton
///                           whose label starts with "Book"
///   cancel_search_free      R6.3 "Cancel search · free"
///   try_again, try_another_ride_type   R6.3 no-driver
///   cancel, call            R6.4 / R6.7
///   reason.{code}           a reason row on CancelRideSheet (else its
///                           first ListTile / chip)
///   paid_by_upi, star_5, done   R6.6 (R2's)
class R6Robot extends R1Robot {
  R6Robot._(super.tester, this.api, TestClock clock) : super(clock: clock);

  final FakeRiderApi api;

  DateTime get now => clock.value;

  /// Signed in on Home (no regular ride) at [at] (default the harness
  /// clock's Wed 21 Oct 9:00 AM). [enabled] sets the feature switch first.
  static Future<R6Robot> start(
    WidgetTester tester, {
    Size size = phoneSize,
    bool enabled = true,
    Set<RideType>? noDriverTypes,
    DateTime? at,
    PushService push = const NoPush(),
  }) async {
    final clock = TestClock(at ?? testNow);
    final api = FakeRiderApi(now: clock.now, noDriverTypes: noDriverTypes);
    api.setOneTimeEnabled(enabled);
    await pumpRiderApp(tester, api: api, size: size, push: push, clock: clock);
    final r = R6Robot._(tester, api, clock);
    await r.signIn();
    return r;
  }

  // ------------------------------------------------------------ finders

  static Finder screen(String typeName) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == typeName, description: typeName);

  static Finder get bookRide => screen('BookRideScreen');
  static Finder get quote => screen('OneTimeQuoteScreen');
  static Finder get finding => screen('FindingDriverScreen');
  static Finder get cancelSheet => screen('CancelRideSheet');

  /// The [PrimaryButton] whose label starts with [prefix].
  static Finder buttonStarting(String prefix) =>
      find.byWidgetPredicate((w) => w is PrimaryButton && w.label.startsWith(prefix), description: 'PrimaryButton "$prefix…"');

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

  // ------------------------------------------------------------ pumping

  /// Bounded settle: the finding screen pulses and polls every 3 s.
  Future<void> settle([int frames = 10]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  @override
  Future<void> tapFinder(Finder f) async {
    await see(f);
    await tester.ensureVisible(f.first);
    await settle(3);
    await tester.tap(f.first);
    await settle();
  }

  @override
  Future<void> type(String k, String text) async {
    await tester.enterText(key(k), text);
    // Place search waits 300 ms after typing.
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
  }

  /// Waits (bounded, 3 s) for [f] and scrolls it into view when it is in a
  /// scrollable but off screen.
  Future<void> see(Finder f) async {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (f.evaluate().isEmpty) await scrollTo(f);
  }

  /// Tries every scrollable on screen, topmost (last built) first, down then
  /// up, until [f] is built. Leaves the screen as it is when it never is.
  Future<void> scrollTo(Finder f) async {
    final scrollables = find.byType(Scrollable).evaluate().toList().reversed.toList();
    for (final s in scrollables) {
      for (final delta in [200.0, -200.0]) {
        if (f.evaluate().isNotEmpty) return;
        try {
          await tester.scrollUntilVisible(f, delta, scrollable: find.byElementPredicate((e) => e == s), maxScrolls: 30);
        } catch (_) {}
      }
    }
  }

  /// Whether some text on screen contains [s] (waits and scrolls first).
  Future<bool> shows(String s) async {
    final f = find.textContaining(s);
    await see(f);
    return f.evaluate().isNotEmpty;
  }

  /// One poll of the open screen: the finding screen asks every 3 s, Track
  /// ride every 10 s (fake time only; the clock stays).
  Future<void> poll([Duration d = const Duration(seconds: 10)]) async {
    await tester.pump(d);
    await settle(5);
  }

  /// Taps the first of [options] that is on screen (after a bounded wait).
  Future<void> tapFirstOf(List<Finder> options, {String? what}) async {
    for (var i = 0; i < 30; i++) {
      for (final f in options) {
        if (f.evaluate().isNotEmpty) return tapFinder(f.first);
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    fail('none of ${what ?? options} on screen');
  }

  /// Reads the demo backend outside the test's fake async zone.
  Future<T> read<T>(Future<T> Function() call) async => (await tester.runAsync(call)) as T;

  /// The code of the ApiException [call] throws, or null when it succeeds.
  Future<String?> errorCode(Future<Object?> Function() call) => read(() async {
        try {
          await call();
          return null;
        } on ApiException catch (e) {
          return e.code;
        }
      });

  Future<Ride> rideById(String id) => read(() => api.ride(id));

  /// The rider's newest one-time ride (no series), as the backend has it.
  Future<Ride> latestOneTime() async {
    final rides = await read(() async => [...await api.nextRides(), ...await api.rides(days: 8)]);
    final mine = [for (final r in rides) if (r.seriesId == null) r];
    expect(mine, isNotEmpty, reason: 'a one-time ride was booked');
    // Newest booking last; a retry is a new id.
    final byId = {for (final r in mine) r.id: r};
    final searching = byId.values.where((r) => r.status == RideStatus.needsDriver || r.status == RideStatus.onTheWay || r.status == RideStatus.assigned);
    return searching.isNotEmpty ? searching.last : byId.values.last;
  }

  /// Leaves Home for Schedule and back (Home reads again when it opens).
  Future<void> reopenHome() async {
    await tap('tab.schedule');
    await tap('tab.home');
  }

  // ------------------------------------------------------------ R6.1

  /// Home → R6.1.
  Future<void> openBooking() async {
    await tap('home.whereTo');
    await see(bookRide);
    expect(bookRide, findsOneWidget, reason: 'R6.1 Plan a ride');
  }

  /// Sets the drop-off to [placeId] through the place search (or a saved /
  /// recent row with [title]).
  Future<void> chooseDrop({String query = 'Forum', String placeId = 'forum', String title = 'Forum Mall'}) async {
    await tapFirstOf([key('oneTime.drop'), key('book.drop'), find.text('Drop-off')], what: 'the Drop-off field');
    if (key('place.query').evaluate().isNotEmpty) {
      await type('place.query', query);
      await tap('place.$placeId');
    } else {
      await tapFinder(find.textContaining(title));
    }
    expect(await shows(title), isTrue, reason: 'the drop-off reads $title');
  }

  /// R6.1 "Schedule for later" at [at] (on a 5-minute step).
  Future<void> scheduleFor(DateTime at) async {
    await tapFinder(find.text('Schedule for later'));
    final day = 'day.${at.year}-${_2(at.month)}-${_2(at.day)}';
    if (key(day).evaluate().isNotEmpty || (await _appears(key(day)))) await tap(day);
    await tap('time.${_2(at.hour)}:${_2(at.minute)}');
    if (key('done').evaluate().isNotEmpty) await tap('done');
  }

  Future<bool> _appears(Finder f) async {
    for (var i = 0; i < 10 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return f.evaluate().isNotEmpty;
  }

  /// R6.1 → R6.2.
  Future<void> seeRideOptions() async {
    await tap('see_ride_options');
    await see(quote);
    expect(quote, findsOneWidget, reason: 'R6.2 Choose a ride');
  }

  /// Home → R6.1 (Forum Mall, now or [later]) → R6.2.
  Future<void> toQuote({DateTime? later}) async {
    await openBooking();
    await chooseDrop();
    if (later != null) await scheduleFor(later);
    await seeRideOptions();
  }

  // ------------------------------------------------------------ R6.2

  Future<void> pickType(RideType type) => tapFirstOf(
        [key('rideType.${type.configKey}'), find.descendant(of: quote, matching: find.text(type.label)), find.text(type.label)],
        what: 'the ${type.label} row',
      );

  /// The R6.2 "Book …" button.
  Finder get bookButton => buttonStarting('Book');

  /// R6.2: picks [type] and taps Book. Now: ends on R6.3.
  Future<void> book({RideType type = RideType.auto}) async {
    await pickType(type);
    await tapFinder(bookButton);
  }

  /// Home → … → Book an auto now → R6.3 "Finding your auto". Returns the ride.
  Future<Ride> bookNow({RideType type = RideType.auto}) async {
    await toQuote();
    await book(type: type);
    await see(finding);
    expect(finding, findsOneWidget, reason: 'R6.3 Finding a driver');
    final ride = await latestOneTime();
    expect(ride.status, RideStatus.needsDriver);
    return ride;
  }

  /// Home → … → Book an auto for [at]; ends back on Home with the R6.7
  /// card. Returns the ride.
  Future<Ride> bookLater(DateTime at, {RideType type = RideType.auto}) async {
    await toQuote(later: at);
    await book(type: type);
    await toHome();
    final ride = await latestOneTime();
    expect(ride.status, RideStatus.needsDriver);
    return ride;
  }

  /// Back to Home from a later booking's confirmation (or wherever it lands).
  Future<void> toHome() async {
    for (var i = 0; i < 4 && key('home.whereTo').evaluate().isEmpty; i++) {
      if (key('tab.home').evaluate().isNotEmpty) {
        await tap('tab.home');
      } else if (key('done').evaluate().isNotEmpty) {
        await tap('done');
      } else if (key('back').evaluate().isNotEmpty) {
        await tap('back');
      } else {
        await settle();
      }
    }
    await reopenHome();
  }

  // ------------------------------------------------------------ hooks

  /// Imran (or [name]) is picked for [rideId]; the open screen sees it at
  /// its next poll (3 s on R6.3; Home reads again).
  Future<Ride> driverFound(String rideId, [String name = imran]) async {
    api.oneTimeDriverFound(rideId, name);
    await poll(const Duration(seconds: 3));
    await poll(const Duration(seconds: 3));
    return rideById(rideId);
  }

  /// Nobody takes the searching ride: R6.3's no-driver state.
  Future<Ride> nobodyNearby(String rideId) async {
    api.noneNearby();
    await poll(const Duration(seconds: 3));
    await poll(const Duration(seconds: 3));
    return rideById(rideId);
  }

  /// The driver arrives / starts / ends the ride; Track ride polls.
  Future<void> driverArrives(String id) async {
    clock.advance(const Duration(minutes: 6));
    api.arrive(rideId: id);
    await poll();
  }

  Future<void> driverStarts(String id) async {
    clock.advance(const Duration(minutes: 2));
    api.start(rideId: id);
    await poll();
  }

  Future<void> driverEnds(String id) async {
    clock.advance(const Duration(minutes: 22));
    api.end(rideId: id);
    await poll();
  }

  // ------------------------------------------------------------ cancel

  /// On CancelRideSheet: picks a reason (when [reason]) and confirms.
  Future<void> confirmCancel({bool reason = false}) async {
    await see(cancelSheet);
    if (cancelSheet.evaluate().isEmpty) return; // cancelled straight away
    if (reason) await pickReason();
    await tapFinder(sheetConfirm);
  }

  /// The sheet's confirming button (its PrimaryButton).
  Finder get sheetConfirm => find.descendant(of: cancelSheet, matching: find.byType(PrimaryButton));

  Future<void> pickReason() async {
    final keyed = find.descendant(
      of: cancelSheet,
      matching: find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('reason.')),
    );
    final rows = find.descendant(
      of: cancelSheet,
      matching: find.byWidgetPredicate((w) => w is ListTile || w is RadioListTile || w is ChoiceChip || w is FilterChip),
    );
    await tapFirstOf([keyed, rows], what: 'a cancel reason');
  }
}

String _2(int n) => n.toString().padLeft(2, '0');

/// The driver the tests pick.
const imran = 'Imran';

/// The running example's drop-off (demo place `forum`).
const forumMall = 'Forum Mall';

/// Thu 22 Oct 2026 9:00 AM: a later booking 24 hours ahead of the harness clock.
final thu9am = DateTime(2026, 10, 22, 9);
