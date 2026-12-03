import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r6_robot.dart';

/// Flow R6 on the demo backend (spec "Rider flow (R6)" and the app-level
/// tests: "the rider app books an auto now, sees 'Finding your auto', then
/// 'Imran is {n} min away' … shows the pay-and-rate screen and the 'make it
/// weekly' card. A second run with no driver interested shows 'No auto
/// available right now' and Try again."). HLD: no PIN.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
  };

  for (final entry in sizes.entries) {
    testWidgets('book now → finding → Imran found → tracking → in the ride → arrived → pay → rate → Home, on ${entry.key}', (tester) async {
      final r = await R6Robot.start(tester, size: entry.value);
      final booked = await r.bookNow();
      expect(await r.shows('Finding your auto'), isTrue);

      final found = await r.driverFound(booked.id);
      expect(found.status, RideStatus.onTheWay);
      expect(find.byType(TrackRideScreen), findsOneWidget);
      expect(find.textContaining(RegExp('$imran is \\d+ min away')), findsWidgets);
      expect(find.textContaining('PIN'), findsNothing);

      await r.driverArrives(booked.id);
      await r.driverStarts(booked.id);
      expect(find.byType(InRideScreen), findsOneWidget);

      await r.driverEnds(booked.id);
      expect(find.byType(ArrivedScreen), findsOneWidget);
      expect(await r.shows("You've arrived"), isTrue);
      expect(await r.shows('Take this ride often?'), isTrue);

      await r.tap('paid_by_upi');
      await r.tap('star_5');
      await r.tap('done');
      final done = await r.rideById(booked.id);
      expect(done.status, RideStatus.completed);
      expect(done.riderPaidMark, PaymentMethod.upi);
      expect(done.riderStars, 5);
      expect(r.key('home.whereTo'), findsOneWidget);
      await leave(tester);
    });
  }

  testWidgets('book for later → Home card "Finding a driver" → Farhan picked → "Farhan will pick you up"', (tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookLater(thu9am);
    expect(await r.shows('Finding a driver'), isTrue);
    expect(booked.pickupAt, thu9am);

    r.clock.advance(const Duration(minutes: 5));
    r.api.oneTimeDriverFound(booked.id, 'Farhan');
    await r.reopenHome();
    expect(await r.shows('Farhan will pick you up'), isTrue);
    final ride = await r.rideById(booked.id);
    expect(ride.status, RideStatus.assigned);
    expect(ride.driver?.name, startsWith('Farhan'));
    await leave(tester);
  });

  testWidgets('cancel: while searching (free), then a second booking cancelled after the driver is found', (tester) async {
    final r = await R6Robot.start(tester);
    final first = await r.bookNow();
    await r.tap('cancel_search_free');
    await r.confirmCancel();
    expect((await r.rideById(first.id)).status, RideStatus.cancelled);

    await r.toHome();
    final second = await r.bookNow();
    expect(second.id, isNot(first.id), reason: 'a cancelled ride doesn\'t block a new now-ride');
    await r.driverFound(second.id);
    await r.tap('cancel');
    await r.confirmCancel();
    expect((await r.rideById(second.id)).status, RideStatus.cancelled);
    await leave(tester);
  });

  testWidgets('none nearby → "No auto available right now" → Try again → Imran found', (tester) async {
    final r = await R6Robot.start(tester);
    final first = await r.bookNow();
    await r.nobodyNearby(first.id);
    expect(await r.shows('No auto available right now'), isTrue);

    await r.tap('try_again');
    expect(await r.shows('Finding your auto'), isTrue);
    final again = await r.latestOneTime();
    expect(again.id, isNot(first.id));

    await r.driverFound(again.id);
    expect(find.textContaining(RegExp('$imran is \\d+ min away')), findsWidgets);
    expect((await r.rideById(first.id)).status, RideStatus.failed, reason: 'the failed one stays in history');
    await leave(tester);
  });

  testWidgets('switch off hides every entry point', (tester) async {
    final r = await R6Robot.start(tester, enabled: false);
    expect(r.key('home.whereTo'), findsNothing);
    expect(find.text('Book a one-time ride'), findsNothing);
    await r.reopenHome();
    expect(r.key('home.whereTo'), findsNothing);
    await leave(tester);
  });
}
