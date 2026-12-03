import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r4_robot.dart';

/// R4.2 Replacement found (spec "R4.2 Replacement found"; Home card "the
/// cover driver's name with a Cover tag"): Ravi can't make Thursday's ride
/// and Suresh's interest is picked.
void main() {
  Future<(R4Robot, Ride)> covered(WidgetTester tester) async {
    final r = await R4Robot.start(tester);
    final ride = await r.driverCantMakeIt();
    await r.coverPicked(ride.id);
    return (r, ride);
  }

  testWidgets('Home card: the cover\'s name, a Cover tag and "… is back on …"; no longer finding', (tester) async {
    final (r, _) = await covered(tester);
    expect(find.text('Finding another driver'), findsNothing);
    expect(await r.shows(coverName), isTrue);
    expect(find.text('Cover'), findsWidgets, reason: 'the Cover tag');
    expect(await r.shows('Ravi is back on'), isTrue, reason: 'the cover line');
    await leave(tester);
  });

  testWidgets('the ride as read: assigned to Suresh, is_cover, Ravi regular, his next date', (tester) async {
    final (r, ride) = await covered(tester);
    final now = await r.rideById(ride.id);
    expect(now.status, RideStatus.assigned);
    expect(now.isCover, isTrue);
    expect(now.finding, isFalse);
    expect(now.driver?.name, startsWith(coverName));
    expect(now.regularDriver?.name, startsWith('Ravi'));
    expect(now.regularDriverNextDate, isNotNull);
    expect(now.regularDriverNextDate!.isBefore(ride.date), isFalse);
    await leave(tester);
  });

  testWidgets('R4.2 screen: who drives, Ravi back on, the driver card, same fare, Okay / Skip that ride instead', (tester) async {
    final (r, _) = await covered(tester);
    await r.openReplacement();
    expect(find.textContaining('$coverName will drive you.'), findsWidgets);
    expect(await r.shows('Same time, same vehicle type. Ravi is back on'), isTrue);
    expect(await r.shows('rating'), isTrue, reason: '"{rating} rating" on the driver card');
    expect(await r.shows('Same fare, paid to $coverName.'), isTrue);
    expect(find.textContaining('PIN'), findsNothing, reason: 'the old "your PIN works as usual" copy is gone');
    await r.see(r.key('okay'));
    expect(r.tappable('okay'), isTrue);
    await r.see(r.key('skip_that_ride_instead'));
    expect(r.tappable('skip_that_ride_instead'), isTrue);
    await leave(tester);
  });

  testWidgets('Okay goes back to Home and changes nothing', (tester) async {
    final (r, ride) = await covered(tester);
    await r.openReplacement();
    await r.tap('okay');
    expect(find.byType(NextRideCard), findsOneWidget);
    expect((await r.rideById(ride.id)).status, RideStatus.assigned);
    await leave(tester);
  });

  testWidgets('Skip that ride instead skips the covered ride', (tester) async {
    final (r, ride) = await covered(tester);
    await r.openReplacement();
    await r.tap('skip_that_ride_instead');
    await r.settle();
    final skipScreen = R3Robot.screen('SkipScreen');
    if (skipScreen.evaluate().isNotEmpty) await r.tapFinder(R3Robot.buttonStarting('Skip ').first);
    expect((await r.rideById(ride.id)).status, RideStatus.skipped);
    await leave(tester);
  });
}
