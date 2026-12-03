import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'd3_robot.dart';
import 'driver_harness.dart';

export 'd3_robot.dart';

/// Drives flow D6 ("R6 and D6: One-Time Rides", driver side) the way Ravi
/// would, on the D3 demo run (Wed 18 Nov 2026: Priya 08:30 Koramangala →
/// Whitefield, Ankit 09:50). The clock starts at 7:00 AM: a free stretch
/// before Priya's ride. HLD: NO PIN (I've arrived → Start ride).
///
/// Screens and widgets are found by their class NAME (no import of their
/// files), so the file layout doesn't matter; only the names do.
///
/// =====================================================================
/// NAMES THE D6 TESTS RELY ON
/// (agreed: the class / method / hook names; the rest is this file's
/// assumption, kept here so a different choice is fixed in one place)
/// =====================================================================
///
/// Widgets and screens (runtimeType names):
///   OneTimeSwitch        D6.0, on Today's free stretch: "{from} – {to} ·
///                        Free", a Switch "Take one-time rides", and when on
///                        "Requests stop at {time} so you're on time for
///                        {rider} at {next pickup}." Holds one Material Switch.
///   OneTimeRequestCard   D6.1, full screen over the app while a now-request
///                        rings: chip "One-time ride · now · {type}", a ring
///                        counting down from 30 whose semantics label is "{n}
///                        seconds left to say you're interested", ₹{fare},
///                        "You keep all of it", pickup / drop-off lines, the
///                        note, "Not for me" (not_for_me) and "I'm interested"
///                        (im_interested; then "Interested · waiting").
///   OneTimeSummaryScreen D6.2, opened by End ride on a one-time ride.
///   Picked: the app opens D3's NavigateScreen (Pickup) straight away.
///
/// DriverApi (core/api.dart), FakeDriverApi and HttpDriverApi:
///   oneTimeRequests()             GET /v1/driver/one-time-requests
///   setOneTimeRequests(bool open) PUT /v1/driver/one-time-requests {open}; 409 not_eligible
///   sendLocationIdle(double lat, double lng, double accuracy)
///                                 POST /v1/driver/location {lat, lng, accuracy}; 409 not_on_the_way
///   Both switch calls answer the switch object; fields used:
///     open (bool), requestsStopAt (DateTime?), today.count (int), today.received (int)
///   One-time offers come through offers() / offer(id) as kind ride (rideId set).
///
/// FakeDriverApi hooks (act at the shared clock's now):
///   addOneTimeRequest({bool later = false})
///       a one-time ride offer to Ravi: now → 30-second window (rings, the
///       app shows OneTimeRequestCard); later → 5-minute window, a "One-time
///       ride" card on Requests. Return value unused (read via offers()).
///   oneTimePicked(String offerId)  Ravi is picked: the ride is his,
///       `on_the_way` (now) with seriesId null; offer result picked.
///   oneTimeLost(String offerId)    another driver got it: "This one went to
///       another driver."
///   The switch turns off on On my way for a regular ride.
///
/// Keys (labelKey of the button's label): im_interested, not_for_me,
///   ive_arrived, start_ride, end_ride, received_by_upi, received_in_cash,
///   not_paid_yet, back_to_todays_run; D2's requests.interested.{offerId}
///   and requests.card.{offerId}; tab.*; on_my_way.
class D6Robot extends D3Robot {
  D6Robot(super.tester, super.h);

  static Finder screen(String typeName) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == typeName, description: typeName);

  static Finder get oneTimeSwitch => screen('OneTimeSwitch');
  static Finder get requestCard => screen('OneTimeRequestCard');
  static Finder get summary => screen('OneTimeSummaryScreen');

  /// The Material switch inside [oneTimeSwitch].
  Finder get toggle => find.descendant(of: oneTimeSwitch, matching: find.byWidgetPredicate((w) => w is Switch || w is SwitchListTile));

  /// Whether the one-time switch on Today reads on.
  bool get switchOn {
    final w = tester.widget(toggle.first);
    return w is Switch ? w.value : (w as SwitchListTile).value;
  }

  /// Waits (bounded) for [f]; scrolls to it when it is in a list.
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

  Future<bool> shows(String s) async {
    final f = find.textContaining(s);
    await see(f);
    return f.evaluate().isNotEmpty;
  }

  /// Moves the shared clock and fake time together by [seconds] (the ring
  /// counts down on either), then a bounded settle.
  Future<void> tick(int seconds) async {
    h.clock.advance(Duration(seconds: seconds));
    await tester.pump(Duration(seconds: seconds));
    await settle(3);
  }

  // ------------------------------------------------------------ D6.0

  /// Today at [d6Now] (7:00 AM) with the switch on.
  Future<void> switchOnToday() async {
    await signInToToday();
    await see(oneTimeSwitch);
    expect(oneTimeSwitch, findsOneWidget, reason: 'D6.0 on the free stretch');
    if (!switchOn) await flipSwitch();
    expect(switchOn, isTrue);
  }

  Future<void> flipSwitch() async {
    await see(toggle);
    await tester.ensureVisible(toggle.first);
    await settle(2);
    await tester.tap(toggle.first);
    await settle(10);
  }

  // ------------------------------------------------------------ D6.1

  /// The newest open ride offer (a one-time request: the D3 run has no other offers).
  Future<Offer> latestRequest() async {
    final list = (await read(api.offers)).offers.where((o) => o.kind == OfferKind.ride).toList()
      ..sort((a, b) => a.openedAt.compareTo(b.openedAt));
    expect(list, isNotEmpty, reason: 'a one-time request is open');
    return list.last;
  }

  /// A now-request arrives; waits (bounded) for the full-screen card.
  Future<Offer> ring() async {
    api.addOneTimeRequest();
    final o = await latestRequest();
    await see(requestCard);
    if (requestCard.evaluate().isEmpty) {
      // The app shows it at its next read (push or poll).
      for (var i = 0; i < 6 && requestCard.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }
    if (requestCard.evaluate().isEmpty) await openToday();
    await see(requestCard);
    expect(requestCard, findsOneWidget, reason: 'D6.1 the full-screen request');
    return o;
  }

  /// Ravi is picked for [o]; the app opens Pickup.
  Future<DriverRide> picked(Offer o) async {
    api.oneTimePicked(o.id);
    for (var i = 0; i < 6 && find.byType(NavigateScreen).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(seconds: 1));
      await settle(2);
    }
    if (find.byType(NavigateScreen).evaluate().isEmpty) {
      await openToday();
      if (key('start_navigation').evaluate().isNotEmpty) await tap('start_navigation');
    }
    expect(find.byType(NavigateScreen), findsOneWidget, reason: 'picked: Pickup opens straight away');
    return oneTimeRide();
  }

  /// Ravi's one-time ride today (no series).
  Future<DriverRide> oneTimeRide() async => (await run()).rides.firstWhere((r) => r.seriesId == null);

  /// Pickup → I've arrived → Start ride (no PIN) → End ride: D6.2.
  Future<void> driveIt() async {
    await tick(5 * 60);
    await tap('ive_arrived');
    await tick(60);
    await tap('start_ride');
    await tick(22 * 60);
    await tap('end_ride');
    await see(summary);
    expect(summary, findsOneWidget, reason: 'D6.2 Ride complete');
  }

  /// The switch object as the backend has it.
  Future<dynamic> switchState() => read(() async => await api.oneTimeRequests());
}

/// Wed 18 Nov 2026, 7:00 AM: before Priya's 08:30 (a free stretch).
final d6Now = DateTime(2026, 11, 18, 7);

/// Ravi's demo run on [d6Now] (or [now]) with no open offers.
Future<D6Robot> d6App(WidgetTester tester, {DateTime? now, Size size = phoneSize, FakeDriverApi Function(DateTime Function() now)? backend}) async {
  final h = await pumpDriverApp(tester,
      now: now ?? d6Now, size: size, backend: backend ?? (clock) => FakeDriverApi(now: clock, seed: false, seedRun: true));
  return D6Robot(tester, h);
}
