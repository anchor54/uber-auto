import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.5 In the ride and R6.6 Arrived, pay and rate (spec "R6.6 Arrived, pay
/// and rate"): "You've arrived"; "Pay {driver} directly" ₹{fare}; UPI with
/// Copy; Paid by UPI / Paid in cash; five stars; the card "Take this ride
/// often? Make it a weekly ride with a regular driver" (opens regular-ride
/// setup filled in); Done.
void main() {
  Future<(R6Robot, Ride)> inRide(WidgetTester tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookNow();
    final ride = await r.driverFound(booked.id);
    await r.driverArrives(ride.id);
    await r.driverStarts(ride.id);
    return (r, ride);
  }

  Future<(R6Robot, Ride)> arrived(WidgetTester tester) async {
    final (r, ride) = await inRide(tester);
    await r.driverEnds(ride.id);
    return (r, ride);
  }

  testWidgets('R6.5 in the ride: same as a regular ride (InRideScreen)', (tester) async {
    final (r, ride) = await inRide(tester);
    expect(find.byType(InRideScreen), findsOneWidget);
    expect((await r.rideById(ride.id)).pickedUpAt, isNotNull);
    expect(await r.shows(forumMall), isTrue);
    await leave(tester);
  });

  testWidgets('R6.6: You\'ve arrived, pay the driver directly, UPI with Copy, stars, the weekly card, Done', (tester) async {
    final (r, ride) = await arrived(tester);
    expect(find.byType(ArrivedScreen), findsOneWidget);
    expect(await r.shows("You've arrived"), isTrue);
    expect(await r.shows(forumMall), isTrue, reason: '"{drop-off} · {time}"');
    expect(await r.shows('Pay $imran directly'), isTrue);
    expect(await r.shows('₹${ride.fare}'), isTrue);
    expect(await r.shows('UPI · ${ride.driver!.upiId}'), isTrue);
    await r.see(r.key('paid_by_upi'));
    expect(r.tappable('paid_by_upi'), isTrue);
    await r.see(r.key('paid_in_cash'));
    expect(r.tappable('paid_in_cash'), isTrue);
    expect(await r.shows('How was your ride with $imran?'), isTrue);
    expect(await r.shows('Take this ride often?'), isTrue);
    expect(await r.shows('Make it a weekly ride'), isTrue);
    await r.see(r.key('done'));
    expect(r.key('done'), findsWidgets);
    expect(await r.shows('Report a problem with this ride'), isTrue);
    expect(find.textContaining('PIN'), findsNothing);
    await leave(tester);
  });

  testWidgets('Paid by UPI and five stars are saved; Done goes Home', (tester) async {
    final (r, ride) = await arrived(tester);
    await r.tap('paid_by_upi');
    await r.tap('star_5');
    await r.tap('done');
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.completed);
    expect(now.riderPaidMark, PaymentMethod.upi);
    expect(now.riderStars, 5);
    await r.see(r.key('home.whereTo'));
    expect(r.key('home.whereTo'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('"Make it a weekly ride" opens regular-ride setup filled in with this pickup and drop-off', (tester) async {
    final (r, _) = await arrived(tester);
    await r.tapFinder(find.textContaining('Take this ride often?'));
    await r.see(r.key('setup.continue'));
    expect(r.key('setup.continue'), findsWidgets, reason: 'R1.2 regular-ride setup');
    expect(await r.shows(forumMall), isTrue, reason: 'drop-off filled in');
    await leave(tester);
  });
}
