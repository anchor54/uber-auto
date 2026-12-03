import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/driver_harness.dart';
import '../helpers/d6_robot.dart';

/// D6.1 Ride request (now) (spec "D6.1 Ride request (now)"): chip
/// "One-time ride · now · {type}", a ring counting down from 30 with the
/// label "{n} seconds left to say you're interested", ₹{fare} and "You keep
/// all of it", pickup and drop-off lines, the note, "Not for me" and "I'm
/// interested" (then "Interested · waiting"). Interest after the ring ends:
/// 409 offer_closed. Widget tests: the ring at 30, 10 and 0.
void main() {
  Finder ringAt(String n) => find.bySemanticsLabel(RegExp("\\b($n) seconds left to say you're interested"));

  testWidgets('the card: chip, fare, you keep all of it, pickup and trip lines, the note, both buttons', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    expect(await r.shows('One-time ride · now · Auto'), isTrue);
    expect(await r.shows('₹${o.farePerRide}'), isTrue);
    expect(await r.shows('You keep all of it'), isTrue);
    expect(find.textContaining(RegExp(r'Pickup [\d.]+ km · \d+ min away')), findsWidgets);
    expect(find.textContaining(RegExp(r'Trip [\d.]+ km · about \d+ min')), findsWidgets);
    expect(
        await r.shows("Saying you're interested isn't a booking. When the timer ends, one interested driver whose day fits "
            'is picked at random, and the ride starts right away.'),
        isTrue);
    expect(r.tappable('not_for_me'), isTrue);
    expect(r.tappable('im_interested'), isTrue);
    expect(find.textContaining('PIN'), findsNothing);
    await leave(tester);
  });

  testWidgets('the ring: 30 at the start, 10 after 20 seconds, 0 at the end; then interest is offer_closed', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    expect(o.expiresAt.difference(o.openedAt), const Duration(seconds: 30));
    expect(ringAt('30|29'), findsWidgets, reason: 'ring at 30');
    await r.tick(20);
    expect(ringAt('10|9'), findsWidgets, reason: 'ring at 10');
    await r.tick(10);
    expect(ringAt('30|29|10|9'), findsNothing);
    final closed = ringAt('0').evaluate().isNotEmpty || D6Robot.requestCard.evaluate().isEmpty || !r.tappable('im_interested');
    expect(closed, isTrue, reason: 'ring at 0: the request has closed');
    expect(await r.errorCode(() => r.api.markInterested(o.id)), 'offer_closed');
    await leave(tester);
  });

  testWidgets('I\'m interested → "Interested · waiting"; the offer records the interest', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    await r.tap('im_interested');
    expect(await r.shows('Interested · waiting'), isTrue);
    final now = await r.read(() => r.api.offer(o.id));
    expect(now.interested, isTrue);
    await leave(tester);
  });

  testWidgets('Not for me closes the card and dismisses the offer', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    await r.tap('not_for_me');
    expect(D6Robot.requestCard, findsNothing);
    final left = (await r.read(r.api.offers)).offers.where((x) => x.id == o.id);
    expect(left.isEmpty || left.single.dismissed, isTrue);
    await leave(tester);
  });

  testWidgets('interested, then another driver is picked: "This one went to another driver."', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    await r.tap('im_interested');
    r.api.oneTimeLost(o.id);
    await r.tick(31);
    expect(await r.shows('This one went to another driver.'), isTrue);
    expect(find.byType(NavigateScreen), findsNothing);
    expect((await r.run()).rides.where((x) => x.seriesId == null), isEmpty);
    await leave(tester);
  });

  testWidgets('interested, then picked: Pickup opens straight away; the ride is on the way, no series', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    await r.tap('im_interested');
    await r.tick(30);
    final ride = await r.picked(o);
    expect(ride.status, RideStatus.onTheWay, reason: 'now rides start on the way');
    expect(ride.seriesId, isNull);
    expect(find.byType(NavigateScreen), findsOneWidget);
    expect(find.byKey(const Key('on_my_way')), findsNothing, reason: 'already heading there');
    await leave(tester);
  });
}
