import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r2_robot.dart';

/// Flow R2 end to end on the demo backend (spec "How it works end to end",
/// rider side, HLD: no PIN): Home card Driver confirmed → Track ride before
/// On my way → on the way → arrived → in the ride → You're there → paid and
/// rated → Home with the next ride. Plus the give-up and no-show branches.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
    'Pixel 7 412x915': Size(412, 915),
  };

  for (final entry in sizes.entries) {
    testWidgets('R2 one ride from the evening before to paid and rated, on ${entry.key}', (tester) async {
      final r = await R2Robot.start(tester, size: entry.value);
      final id = (await r.nextRide()).id;

      // The evening before: Driver confirmed, Skip open, Track ride not yet.
      await r.minutesBeforePickup(12 * 60 + 40); // Wed 8:00 PM
      expect(find.text('Driver confirmed'), findsWidgets);
      expect(r.tappable('track_ride'), isFalse);
      expect(r.tappable('skip'), isTrue);

      // 7:40: Track ride opens, Skip closes; Ravi hasn't set off yet.
      await r.minutesBeforePickup(60);
      expect(r.tappable('skip'), isFalse);
      await r.openTrack();
      expect(find.textContaining('usually sets off by'), findsOneWidget);

      // 8:09: On my way.
      r.clock.value = DateTime(2026, 10, 22, 8, 9);
      await r.driver(r.api.driverOnMyWay);
      expect(find.textContaining(RegExp('^$driverName is \\d+ min away\$')), findsOneWidget);
      expect(find.textContaining('PIN'), findsNothing);

      // 8:29: I've arrived.
      r.clock.value = DateTime(2026, 10, 22, 8, 29);
      await r.driver(r.api.arrive);
      expect(find.text('$driverName has arrived'), findsOneWidget);

      // 8:31: Start ride (no PIN): In the ride.
      r.clock.value = DateTime(2026, 10, 22, 8, 31);
      await r.driver(r.api.start);
      expect(find.byType(InRideScreen), findsOneWidget);
      expect(find.text('Morning ride · in progress'), findsOneWidget);

      // 9:22: End ride: You're there.
      r.clock.value = DateTime(2026, 10, 22, 9, 22);
      await r.driver(r.api.end);
      expect(find.byType(ArrivedScreen), findsOneWidget);
      expect(find.text("You're there"), findsOneWidget);
      expect(find.text('Dropped at 9:22 AM'), findsOneWidget);

      await r.tap('paid_by_upi');
      await r.tap('star_5');
      await r.tapText('On time');
      await r.tap('done');
      expect(find.byType(NextRideCard), findsOneWidget);

      final done = await r.rideById(id);
      expect(done.status, RideStatus.completed);
      expect(done.riderPaidMark, PaymentMethod.upi);
      expect(done.riderStars, 5);
      expect(done.riderTags, ['on_time']);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });
  }

  testWidgets('the return ride: "You\'re home"', (tester) async {
    final r = await R2Robot.start(tester);
    // Play the morning ride out on the backend, then the return.
    r.clock.value = DateTime(2026, 10, 22, 8, 20);
    r.api
      ..driverOnMyWay()
      ..arrive()
      ..start();
    r.clock.value = DateTime(2026, 10, 22, 9, 30);
    r.api.end();
    r.clock.value = DateTime(2026, 10, 22, 18, 10);
    await r.reopenHome();
    final ret = await r.nextRide();
    expect(ret.direction, RideDirection.returnLeg);
    r.api.driverOnMyWay(rideId: ret.id);
    await r.reopenHome();
    await r.openTrack();
    await r.driver(() => r.api.arrive(rideId: ret.id));
    await r.driver(() => r.api.start(rideId: ret.id));
    expect(find.text('Evening ride · in progress'), findsOneWidget);
    r.clock.value = DateTime(2026, 10, 22, 19, 5);
    await r.driver(() => r.api.end(rideId: ret.id));
    expect(find.text("You're home"), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Ravi gives the ride up: the card says "Finding another driver"', (tester) async {
    final r = await R2Robot.start(tester);
    r.api.driverGivesUp();
    await r.reopenHome();
    expect(find.text('Finding another driver'), findsOneWidget);
    expect(find.text('Driver confirmed'), findsNothing);
    await leave(tester);
  });

  testWidgets('a no-show: Home shows the R2.5 notice; the return ride stays booked', (tester) async {
    final r = await R2Robot.start(tester);
    await r.trackWithDriverOnTheWay();
    await r.driver(r.api.arrive);
    r.clock.value = firstPickup.add(const Duration(minutes: 12));
    r.api.driverNoShow();
    await r.tap('back');
    await r.reopenHome();
    expect(find.textContaining('This ride is marked as missed.'), findsOneWidget);
    await r.tap('got_it');
    expect(find.textContaining('This ride is marked as missed.'), findsNothing);
    // rides.next keeps the no-show for an hour (API.md); the return ride is in the schedule.
    final next = (await r.read(() => r.api.rides())).firstWhere((x) => x.direction == RideDirection.returnLeg);
    expect(next.direction, RideDirection.returnLeg);
    expect(next.status, RideStatus.assigned);
    await leave(tester);
  });
}
