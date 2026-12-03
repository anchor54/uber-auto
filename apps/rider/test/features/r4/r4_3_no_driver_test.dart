import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r4_robot.dart';

/// R4.3 No driver found (spec "R4.3 No driver found"): Ravi can't make
/// Thursday's ride and nobody fits after three rounds.
void main() {
  Future<(R4Robot, Ride)> failed(WidgetTester tester, {bool oneTime = false}) async {
    // One-time rides switched off (GET /v1/me one_time_rides_enabled false)
    // unless [oneTime]: R4.3 then has no "Book a one-time ride".
    final r = await R4Robot.start(tester, backend: (now) => FakeRiderApi(now: now)..setOneTimeEnabled(oneTime));
    final ride = await r.driverCantMakeIt();
    await r.noCover(ride.id);
    return (r, ride);
  }

  testWidgets('Home card: "No driver found", make your own way, nothing owed, Got it; no one-time ride', (tester) async {
    final (r, _) = await failed(tester);
    expect(find.text('No driver found'), findsWidgets);
    expect(find.text('Finding another driver'), findsNothing);
    expect(await r.shows("We couldn't find a driver for"), isTrue);
    expect(await r.shows('Please make your own way. Nothing is owed.'), isTrue);
    expect(find.text('Book a one-time ride'), findsNothing, reason: 'one-time rides are off');
    expect(r.key('book_one_time_ride'), findsNothing);
    await r.see(r.key('got_it'));
    expect(r.tappable('got_it'), isTrue);
    await leave(tester);
  });

  testWidgets('the ride as read: failed, no_driver, not finding', (tester) async {
    final (r, ride) = await failed(tester);
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.failed);
    expect(now.failReason, 'no_driver');
    expect(now.finding, isFalse);
    expect(now.driver, isNull);
    await leave(tester);
  });

  testWidgets('Got it dismisses the card; Home goes on to the next ride with Ravi', (tester) async {
    final (r, _) = await failed(tester);
    await r.tap('got_it');
    await r.reopenHome();
    expect(find.text('No driver found'), findsNothing);
    expect(find.byType(NextRideCard), findsOneWidget);
    final next = (await r.read(r.api.nextRides)).firstWhere((x) => x.status == RideStatus.assigned);
    expect(next.driver?.name, startsWith('Ravi'));
    await leave(tester);
  });
}
