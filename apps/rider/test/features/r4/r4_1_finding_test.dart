import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r4_robot.dart';

/// R4.1 Finding another driver (spec "R4.1 Finding another driver"): the
/// Home card once Ravi can't make Thursday's 8:40 AM ride.
void main() {
  testWidgets('orange chip, date line, the reason, the promise, Skip this ride and Details', (tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.driverCantMakeIt();
    expect(ride.status, RideStatus.needsDriver);

    expect(find.text('Finding another driver'), findsWidgets);
    expect(await r.shows("Ravi can't make this ride"), isTrue, reason: 'the reason line');
    expect(await r.shows("We're finding you another driver. We'll tell you as soon as someone is confirmed."), isTrue);
    expect(await r.shows('$pickupTitle → $dropTitle'), isTrue, reason: '{day} {date} · {time} · {from} → {to}');
    expect(await r.shows(clock12(morningTime)), isTrue);
    await r.see(r.key('skip_this_ride'));
    expect(r.tappable('skip_this_ride'), isTrue);
    expect(r.key('details'), findsWidgets);
    await leave(tester);
  });

  testWidgets('the ride as read: needs_driver, finding, no driver, Ravi still the regular driver', (tester) async {
    final r = await R4Robot.start(tester);
    final before = await r.firstRide();
    await r.driverCantMakeIt(before.id);
    final now = await r.rideById(before.id);
    expect(now.status, RideStatus.needsDriver);
    expect(now.finding, isTrue);
    expect(now.driver, isNull);
    expect(now.isCover, isFalse);
    expect(now.reasonLine, contains("Ravi can't make this ride"));
    expect(now.regularDriver?.name, startsWith('Ravi'));
    await leave(tester);
  });

  testWidgets('Skip this ride (well before the cutoff) skips it; the card no longer says finding', (tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.driverCantMakeIt();
    await r.skipThisRide();
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.skipped);
    expect(now.finding, isFalse);
    await r.reopenHome();
    expect(find.text('Finding another driver'), findsNothing);
    await leave(tester);
  });

  testWidgets('within an hour of pickup, Skip this ride does not skip (1-hour cutoff)', (tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.driverCantMakeIt();
    r.clock.value = firstPickup.subtract(const Duration(minutes: 40));
    await r.reopenHome();
    if (r.tappable('skip_this_ride')) {
      await r.skipThisRide();
    }
    expect((await r.rideById(ride.id)).status, isNot(RideStatus.skipped));
    await leave(tester);
  });

  testWidgets('only that ride moves: the return and Friday stay with Ravi', (tester) async {
    final r = await R4Robot.start(tester);
    await r.driverCantMakeIt();
    final back = await r.r3.rideOn(thu22Oct, RideDirection.returnLeg);
    final fri = await r.r3.rideOn(fri23Oct);
    for (final x in [back, fri]) {
      expect(x.status, RideStatus.assigned);
      expect(x.driver?.name, startsWith('Ravi'));
      expect(x.isCover, isFalse);
      expect(x.finding, isFalse);
    }
    await leave(tester);
  });
}
