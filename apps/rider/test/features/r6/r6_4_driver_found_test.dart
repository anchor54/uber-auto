import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.4 Driver on the way (spec "R6.4 Driver on the way" and its design
/// change), on R2's Track ride: "One-time ride · driver found"; "{driver} is
/// {n} min away"; the driver card; Call and Cancel; "Fare · pay {driver}
/// after the ride"; "Free to cancel until {driver} arrives." HLD: no PIN
/// card. Cancel is free until I've arrived; after that it needs a reason.
void main() {
  Future<(R6Robot, Ride)> found(WidgetTester tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookNow();
    final ride = await r.driverFound(booked.id);
    return (r, ride);
  }

  testWidgets('driver found: on the way, the label, "{driver} is {n} min away", the card, no PIN', (tester) async {
    final (r, ride) = await found(tester);
    expect(ride.status, RideStatus.onTheWay);
    expect(ride.driver?.name, startsWith(imran));
    expect(R6Robot.finding, findsNothing);
    expect(find.byType(TrackRideScreen), findsOneWidget);
    expect(await r.shows('One-time ride · driver found'), isTrue);
    expect(find.textContaining(RegExp('$imran is \\d+ min away')), findsWidgets);
    expect(await r.shows('${ride.driver!.rating} rating'), isTrue);
    expect(await r.shows(ride.driver!.plate), isTrue);
    expect(find.textContaining('PIN'), findsNothing, reason: 'HLD: no PIN anywhere');
    expect(await r.shows('Free to cancel until $imran arrives.'), isTrue);
    expect(await r.shows('pay $imran after the ride'), isTrue);
    expect(await r.shows('₹${ride.fare}'), isTrue);
    expect(find.textContaining('Message'), findsNothing, reason: 'Message removed');
    await r.see(r.key('call'));
    expect(r.tappable('call'), isTrue);
    await r.see(r.key('cancel'));
    expect(r.tappable('cancel'), isTrue);
    await leave(tester);
  });

  testWidgets('Call dials the driver', (tester) async {
    final (r, ride) = await found(tester);
    final calls = r.recordCalls();
    await r.tap('call');
    expect(calls.single.scheme, 'tel');
    expect(calls.single.path, contains(ride.driver!.phone!));
    await leave(tester);
  });

  testWidgets('Cancel before arrival is free: no reason needed; the ride is cancelled', (tester) async {
    final (r, ride) = await found(tester);
    await r.tap('cancel');
    await r.confirmCancel();
    await r.settle();
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.cancelled);
    expect(find.byType(TrackRideScreen), findsNothing);
    await leave(tester);
  });

  testWidgets('after I\'ve arrived Cancel needs a reason', (tester) async {
    final (r, ride) = await found(tester);
    await r.driverArrives(ride.id);
    expect(find.textContaining('Free to cancel until'), findsNothing, reason: 'no longer free once arrived');
    await r.tap('cancel');
    await r.see(R6Robot.cancelSheet);
    expect(R6Robot.cancelSheet, findsOneWidget, reason: 'a reason is needed after arrival');
    expect(isTappable(tester, r.sheetConfirm), isFalse, reason: 'no reason picked yet');
    expect(await r.errorCode(() => r.api.cancelRide(ride.id)), 'reason_required');
    await r.pickReason();
    expect(isTappable(tester, r.sheetConfirm), isTrue);
    await r.tapFinder(r.sheetConfirm);
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.cancelled);
    await leave(tester);
  });
}

