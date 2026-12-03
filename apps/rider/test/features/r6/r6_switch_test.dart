import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r4_robot.dart';
import '../../helpers/r6_robot.dart';

/// The one-time rides feature switch (HLD ruling): GET /v1/me returns
/// one_time_rides_enabled; while it is false every one-time entry point is
/// hidden: Home's "Where to?" and R4.3's "Book a one-time ride".
void main() {
  testWidgets('on: Home shows "Where to?"; me() says enabled', (tester) async {
    final r = await R6Robot.start(tester);
    expect(r.key('home.whereTo'), findsOneWidget);
    expect((await r.read(r.api.me)).oneTimeRidesEnabled, isTrue);
    await leave(tester);
  });

  testWidgets('off: no "Where to?" on Home; me() says disabled; one-time calls answer one_time_off', (tester) async {
    final r = await R6Robot.start(tester, enabled: false);
    expect(r.key('home.whereTo'), findsNothing);
    expect(find.text('Where to?'), findsNothing);
    expect((await r.read(r.api.me)).oneTimeRidesEnabled, isFalse);
    final places = await r.read(() => r.api.searchPlaces('Forum'));
    final home = (await r.read(() => r.api.searchPlaces('HSR'))).firstWhere((p) => p.id == 'home');
    final forum = places.firstWhere((p) => p.id == 'forum');
    expect(await r.errorCode(() => r.api.oneTimeQuote(pickup: home, drop: forum)), 'one_time_off');
    await leave(tester);
  });

  testWidgets('R4.3 with one-time rides on: "Book a one-time ride" opens R6.1', (tester) async {
    final r = await R4Robot.start(tester, backend: (now) => FakeRiderApi(now: now)..setOneTimeEnabled(true));
    final ride = await r.driverCantMakeIt();
    await r.noCover(ride.id);
    expect(find.text('No driver found'), findsWidgets);
    await r.see(r.key('book_one_time_ride'));
    expect(r.key('book_one_time_ride'), findsWidgets);
    await r.tap('book_one_time_ride');
    await r.settle();
    expect(R6Robot.bookRide, findsOneWidget);
    await leave(tester);
  });

  testWidgets('R4.3 with one-time rides off: no "Book a one-time ride"', (tester) async {
    final r = await R4Robot.start(tester, backend: (now) => FakeRiderApi(now: now)..setOneTimeEnabled(false));
    final ride = await r.driverCantMakeIt();
    await r.noCover(ride.id);
    expect(find.text('No driver found'), findsWidgets);
    expect(find.text('Book a one-time ride'), findsNothing);
    expect(r.key('book_one_time_ride'), findsNothing);
    expect(r.key('home.whereTo'), findsNothing);
    await leave(tester);
  });
}
