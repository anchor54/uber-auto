import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r4_robot.dart';

/// R4.5 Driver running late (spec "R4.5 Driver running late (banner)"): an
/// orange banner on Track ride, "{driver} is running about {n} min late" with
/// Call, while the live ETA lands more than 10 minutes after pickup. The old
/// full screen ("Send the nearest backup", "Wait") is gone.
void main() {
  Finder banner() => find.textContaining('is running about');

  testWidgets('on time: no banner', (tester) async {
    final r = await R4Robot.start(tester);
    await r.r2.trackWithDriverOnTheWay();
    expect(find.byType(TrackRideScreen), findsOneWidget);
    expect(banner(), findsNothing);
    await leave(tester);
  });

  testWidgets('12 minutes past pickup and still on the way: "Ravi is running about {n} min late" with Call; no backup choice', (tester) async {
    final r = await R4Robot.start(tester);
    await r.r2.trackWithDriverOnTheWay();
    r.clock.value = firstPickup.add(const Duration(minutes: 12));
    await r.r2.poll();
    await r.r2.poll();
    expect(banner(), findsOneWidget);
    expect(find.textContaining('Ravi is running about'), findsOneWidget);
    expect(find.textContaining('min late'), findsWidgets);
    expect(r.key('call'), findsWidgets);
    expect(find.textContaining('Send the nearest backup'), findsNothing);
    expect(find.textContaining("we'll send the backup"), findsNothing);
    await leave(tester);
  });

  testWidgets('the banner goes once Ravi has arrived', (tester) async {
    final r = await R4Robot.start(tester);
    await r.r2.trackWithDriverOnTheWay();
    r.clock.value = firstPickup.add(const Duration(minutes: 12));
    await r.r2.poll();
    await r.r2.poll();
    expect(banner(), findsOneWidget);
    await r.r2.driver(r.api.arrive);
    await r.r2.poll();
    expect(banner(), findsNothing);
    expect((await r.nextRide()).status, RideStatus.onTheWay);
    await leave(tester);
  });
}
