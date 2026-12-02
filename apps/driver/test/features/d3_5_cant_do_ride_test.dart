import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// D3.5 Can't do this ride (spec "Screen designs" D3.5; R2-I12, R2-I13;
/// app-level test 3).
void main() {
  Future<(D3Robot, DriverRide)> openFor(WidgetTester tester, {bool ankit = true}) async {
    final r = await d3App(tester);
    await r.signInToToday();
    final ride = ankit ? await r.ankitRide() : await r.priyaRide();
    await r.openCantDo(ride.id);
    return (r, ride);
  }

  testWidgets('title, what moves, the ride card, reasons, what happens next, both buttons', (tester) async {
    final (r, _) = await openFor(tester, ankit: false);
    expect(find.text("Can't do this ride?"), findsOneWidget);
    expect(find.text('Only this one ride moves to another driver. Your other rides with Priya stay yours.'), findsOneWidget);
    expect(find.text('Priya · Wed 18 Nov · 8:30 AM'), findsOneWidget);
    expect(find.text('Koramangala → Whitefield'), findsOneWidget);
    expect(find.text('Why? (optional)'), findsOneWidget);
    for (final reason in ['Vehicle problem', 'Personal reason', 'Something else']) {
      expect(find.text(reason), findsOneWidget, reason: reason);
    }
    expect(find.text('We offer the ride to other drivers straight away and tell Priya.'), findsOneWidget);
    expect(find.text('The sooner you tell us, the more likely they still get a ride.'), findsOneWidget);
    expect(find.text('A whole day off? Use Take time off in Your week instead.'), findsOneWidget);
    expect(r.tappable('give_up_this_ride'), isTrue);
    expect(r.tappable('keep_it'), isTrue);
    expect(r.key('back'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Keep it goes back to Today and changes nothing', (tester) async {
    final (r, ride) = await openFor(tester);
    await r.tap('keep_it');
    expect(find.byType(CantDoRideScreen), findsNothing);
    expect(find.byType(TodayScreen), findsOneWidget);
    expect((await r.rideNow(ride.id))!.status, RideStatus.assigned);
    expect(r.api.gaveUp, isEmpty);
    await leave(tester);
  });

  testWidgets('Give up this ride with "Vehicle problem": the ride leaves Today; the reason is sent', (tester) async {
    final (r, ride) = await openFor(tester);
    await r.tapText('Vehicle problem');
    await r.tap('give_up_this_ride');
    expect(find.byType(CantDoRideScreen), findsNothing);
    await r.openToday();
    expect(find.textContaining('Ankit · '), findsNothing, reason: 'a ride handed over drops out of the run');
    expect(find.text('Priya · Koramangala → Whitefield'), findsOneWidget);
    expect(r.api.gaveUp, {ride.id: 'vehicle'});
    expect(await r.rideNow(ride.id), isNull);
    await leave(tester);
  });

  testWidgets('with no reason chosen, none is sent', (tester) async {
    final (r, ride) = await openFor(tester);
    await r.tap('give_up_this_ride');
    expect(r.api.gaveUp.containsKey(ride.id), isTrue);
    expect(r.api.gaveUp[ride.id], isNull);
    await leave(tester);
  });

  testWidgets('only that one ride moves: Ankit\'s later rides stay with Ravi', (tester) async {
    final (r, ride) = await openFor(tester);
    await r.tapText('Personal reason');
    await r.tap('give_up_this_ride');
    expect(r.api.gaveUp[ride.id], 'personal');
    final later = (await r.run(days: 14)).rides.where((x) => x.riderFirstName == 'Ankit').toList();
    expect(later, isNotEmpty);
    expect(later.every((x) => x.status == RideStatus.assigned && x.id != ride.id), isTrue);
    await leave(tester);
  });

  group('API rules (R2-I12, R2-I13)', () {
    Future<(D3Robot, String)> signedIn(WidgetTester tester, DateTime now) async {
      final r = await d3App(tester, now: now);
      await r.read(() => r.api.sendOtp(FakeDriverApi.demoPhone));
      await r.read(() => r.api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp));
      return (r, (await r.priyaRide()).id);
    }

    testWidgets('the evening before: needs_driver; giving it up again is wrong_status', (tester) async {
      // Tue 17 Nov 18:00, Wednesday's ride.
      final r = await d3App(tester, now: DateTime(2026, 11, 17, 18));
      await r.read(() => r.api.sendOtp(FakeDriverApi.demoPhone));
      await r.read(() => r.api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp));
      final wed = (await r.run(days: 2)).rides.firstWhere((x) => x.riderFirstName == 'Priya' && x.pickupAt.day == 18);
      final given = await r.read(() => r.api.cantMakeIt(wed.id, reason: 'vehicle'));
      expect(given.status, RideStatus.needsDriver);
      expect(given.giveUpReason, 'vehicle');
      expect(await r.errorCode(() => r.api.cantMakeIt(wed.id)), anyOf('wrong_status', 'forbidden'));
      await leave(tester);
    });

    testWidgets('after pickup time: too_late', (tester) async {
      final (r, id) = await signedIn(tester, DateTime(2026, 11, 18, 8));
      r.h.clock.value = DateTime(2026, 11, 18, 8, 35);
      // too_late; if the demo backend runs the 15-minute check itself, the
      // ride has already left Ravi (wrong_status). Either way it isn't given up.
      expect(await r.errorCode(() => r.api.cantMakeIt(id, reason: 'other')), anyOf('too_late', 'wrong_status'));
      expect(r.api.gaveUp.containsKey(id), isFalse);
      await leave(tester);
    });

    testWidgets('once on the way: wrong_status', (tester) async {
      final (r, id) = await signedIn(tester, DateTime(2026, 11, 18, 8, 9));
      await r.read(() => r.api.onMyWay(id));
      expect(await r.errorCode(() => r.api.cantMakeIt(id)), 'wrong_status');
      await leave(tester);
    });
  });
}
