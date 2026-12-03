import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r4_robot.dart';

/// Flow R4 on the demo backend (spec "Rider flow (R4)" and app-level tests:
/// "the rider app shows 'Finding another driver' and then the 'Suresh will
/// drive you' screen; with nobody interested, the rider app shows 'No driver
/// found'"). The rider does nothing to get a replacement.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
  };

  for (final entry in sizes.entries) {
    testWidgets('Ravi gives up → finding card → Suresh picked → cover line → Replacement found → Okay, on ${entry.key}', (tester) async {
      final r = await R4Robot.start(tester, size: entry.value);
      final ride = await r.firstRide();
      expect(ride.driver?.name, startsWith('Ravi'));

      // Ravi can't make it: the card says so, with the reason.
      await r.driverCantMakeIt(ride.id);
      expect(find.text('Finding another driver'), findsWidgets);
      expect(await r.shows("Ravi can't make this ride"), isTrue);

      // A few minutes later Suresh is picked.
      r.clock.advance(const Duration(minutes: 6));
      await r.coverPicked(ride.id);
      expect(find.text('Finding another driver'), findsNothing);
      expect(await r.shows(coverName), isTrue);
      expect(await r.shows('Ravi is back on'), isTrue);

      await r.openReplacement();
      expect(await r.shows('Same fare, paid to $coverName.'), isTrue);
      await r.tap('okay');
      expect(find.byType(NextRideCard), findsOneWidget);

      final now = await r.rideById(ride.id);
      expect(now.isCover, isTrue);
      expect(now.driver?.name, startsWith(coverName));
      // Friday is Ravi's as usual.
      final fri = await r.r3.rideOn(fri23Oct);
      expect(fri.driver?.name, startsWith('Ravi'));
      expect(fri.isCover, isFalse);
      await leave(tester);
    });
  }

  testWidgets('Ravi gives up → finding → no driver found → make your own way → Got it → next ride with Ravi', (tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.firstRide();
    await r.driverCantMakeIt(ride.id);
    expect(find.text('Finding another driver'), findsWidgets);

    r.clock.advance(const Duration(minutes: 16));
    await r.noCover(ride.id);
    expect(find.text('No driver found'), findsWidgets);
    expect(await r.shows('Please make your own way. Nothing is owed.'), isTrue);
    await r.tap('got_it');
    await r.reopenHome();
    expect(find.text('No driver found'), findsNothing);

    final failed = await r.rideById(ride.id);
    expect(failed.status, RideStatus.failed);
    expect(failed.failReason, 'no_driver');
    final next = (await r.read(r.api.nextRides)).firstWhere((x) => x.status == RideStatus.assigned);
    expect(next.id, isNot(ride.id));
    expect(next.driver?.name, startsWith('Ravi'));
    await leave(tester);
  });

  testWidgets('Ravi gives up, the rider skips while the offer runs: skipped, no longer finding', (tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.firstRide();
    await r.driverCantMakeIt(ride.id);
    await r.skipThisRide();
    final skipped = await r.rideById(ride.id);
    expect(skipped.status, RideStatus.skipped);
    expect(skipped.finding, isFalse);
    await leave(tester);
  });
}
