import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.3 Finding a driver (spec "R6.3 Finding a driver" and its design
/// change): "Finding your {type}", the summary, "Cancel search · free"; the
/// no-driver state "No {type} available right now" with "Try again" and
/// "Try another ride type" (back to R6.2). 30-second rounds, polled every 3 s.
void main() {
  testWidgets('searching: title, promise, summary and a free cancel', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookNow();
    expect(await r.shows('Finding your auto'), isTrue);
    expect(await r.shows('Asking drivers near you. This usually takes under a minute.'), isTrue);
    expect(await r.shows('Auto, now'), isTrue, reason: 'Ride "{type}, now"');
    expect(await r.shows(forumMall), isTrue, reason: 'To "{drop-off}"');
    expect(await r.shows('₹${ride.fare} · pay driver'), isTrue, reason: 'Fare "₹{fare} · pay driver"');
    await r.see(r.key('cancel_search_free'));
    expect(r.tappable('cancel_search_free'), isTrue);
    expect(find.textContaining('PIN'), findsNothing, reason: 'HLD: no PIN');
    await leave(tester);
  });

  testWidgets('the booked ride: one-time (no series), needs_driver, the picked type', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookNow();
    expect(ride.seriesId, isNull);
    expect(ride.status, RideStatus.needsDriver);
    expect(ride.rideType, RideType.auto);
    expect(ride.drop.title, forumMall);
    expect(ride.driver, isNull);
    await leave(tester);
  });

  testWidgets('still searching after a few polls (no clock moved): the screen stays', (tester) async {
    final r = await R6Robot.start(tester);
    await r.bookNow();
    for (var i = 0; i < 3; i++) {
      await r.poll(const Duration(seconds: 3));
    }
    expect(R6Robot.finding, findsOneWidget);
    expect(await r.shows('Finding your auto'), isTrue);
    await leave(tester);
  });

  testWidgets('Cancel search · free: the ride is cancelled and the screen closes', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookNow();
    await r.tap('cancel_search_free');
    await r.confirmCancel();
    await r.settle();
    expect(R6Robot.finding, findsNothing);
    expect((await r.rideById(ride.id)).status, RideStatus.cancelled);
    await leave(tester);
  });

  testWidgets('no driver: "No auto available right now", Try again and Try another ride type', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookNow();
    final failed = await r.nobodyNearby(ride.id);
    expect(failed.status, RideStatus.failed);
    expect(failed.failReason, 'no_driver');
    expect(await r.shows('No auto available right now'), isTrue);
    expect(find.text('Finding your auto'), findsNothing);
    await r.see(r.key('try_again'));
    expect(r.tappable('try_again'), isTrue);
    await r.see(r.key('try_another_ride_type'));
    expect(r.tappable('try_another_ride_type'), isTrue);
    await leave(tester);
  });

  testWidgets('Try again: a fresh ride searches; the failed one stays failed', (tester) async {
    final r = await R6Robot.start(tester);
    final first = await r.bookNow();
    await r.nobodyNearby(first.id);
    await r.tap('try_again');
    await r.see(find.textContaining('Finding your auto'));
    expect(await r.shows('Finding your auto'), isTrue);
    final again = await r.latestOneTime();
    expect(again.id, isNot(first.id));
    expect(again.status, RideStatus.needsDriver);
    expect(again.drop.title, forumMall);
    expect(again.rideType, RideType.auto);
    expect((await r.rideById(first.id)).status, RideStatus.failed);
    await leave(tester);
  });

  testWidgets('Try another ride type goes back to R6.2', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookNow();
    await r.nobodyNearby(ride.id);
    await r.tap('try_another_ride_type');
    await r.see(R6Robot.quote);
    expect(R6Robot.quote, findsOneWidget);
    expect(find.text('Choose a ride'), findsWidgets);
    await leave(tester);
  });
}
