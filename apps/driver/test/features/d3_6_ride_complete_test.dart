import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// D3.6 Ride complete (spec "Screen designs" D3.6; "Other tests": D3.6
/// payment buttons; R2-I17 payment marks).
void main() {
  testWidgets('"Ride complete", "{rider} dropped at {time}", "Collect from Priya" ₹197, how they usually pay', (tester) async {
    final r = await d3App(tester);
    await r.toRideComplete();
    expect(find.text('Ride complete'), findsOneWidget);
    expect(find.text('Priya dropped at 9:22 AM'), findsOneWidget);
    expect(find.text('Collect from Priya'), findsOneWidget);
    expect(find.text('₹197'), findsOneWidget);
    expect(find.text('They usually pay by UPI'), findsOneWidget);
    for (final k in ['received_by_upi', 'received_in_cash', 'not_paid_yet']) {
      expect(r.tappable(k), isTrue, reason: k);
    }
    await leave(tester);
  });

  testWidgets('payment buttons save the mark, and it can be changed (not paid → cash)', (tester) async {
    final r = await d3App(tester);
    await r.toRideComplete();
    final id = (await r.priyaRide()).id;
    await r.tap('not_paid_yet');
    expect((await r.rideNow(id))!.driverPaidMark, PaymentMark.notPaid);
    await r.tap('received_in_cash');
    expect((await r.rideNow(id))!.driverPaidMark, PaymentMark.cash);
    await r.tap('received_by_upi');
    expect((await r.rideNow(id))!.driverPaidMark, PaymentMark.upi);
    await leave(tester);
  });

  testWidgets('"Anything to flag about the rider?": chips save the flag; Report a problem is there', (tester) async {
    final r = await d3App(tester);
    await r.toRideComplete();
    final id = (await r.priyaRide()).id;
    expect(find.text('Anything to flag about the rider?'), findsOneWidget);
    for (final chip in ['All good', 'Kept me waiting', 'Pickup point unclear']) {
      expect(find.text(chip), findsOneWidget, reason: chip);
    }
    expect(r.tappable('report_problem'), isTrue);
    await r.tapText('Kept me waiting');
    expect((await r.rideNow(id))!.driverFlags, contains('kept_me_waiting'));
    await leave(tester);
  });

  testWidgets('the next ride: "Next · 9:50 AM", distance and time, Ankit\'s route, "Leave in {n} minutes to be on time"', (tester) async {
    final r = await d3App(tester);
    await r.toRideComplete();
    expect(find.text('Next · 9:50 AM'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^[\d.]+ km · about \d+ min$')), findsOneWidget);
    expect(find.textContaining('Ankit · '), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Leave in \d+ minutes to be on time$')), findsOneWidget);
    expect(r.tappable('navigate_to_next_pickup'), isTrue);
    expect(r.tappable('back_to_todays_run'), isTrue);
    await leave(tester);
  });

  testWidgets('Back to today\'s run: Priya\'s row reads "Dropped 9:22 AM", Ankit is next', (tester) async {
    final r = await d3App(tester);
    await r.toRideComplete();
    await r.tap('back_to_todays_run');
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(find.text('Dropped 9:22 AM'), findsOneWidget);
    expect(r.key('on_my_way'), findsOneWidget, reason: 'Ankit\'s card is the next one');
    await leave(tester);
  });

  group('API: payment marks until midnight (R2-I17)', () {
    testWidgets('not_paid, then cash before midnight; upi at 00:05 is too_late', (tester) async {
      final r = await d3App(tester, now: DateTime(2026, 11, 18, 8, 9));
      await r.read(() => r.api.sendOtp(FakeDriverApi.demoPhone));
      await r.read(() => r.api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp));
      final id = (await r.priyaRide()).id;
      expect(await r.errorCode(() => r.api.markPayment(id, PaymentMark.upi)), 'not_completed');
      expect(await r.errorCode(() => r.api.flag(id, ['all_good'])), 'not_completed');
      await r.read(() => r.api.onMyWay(id));
      await r.read(() => r.api.arrived(id));
      await r.read(() => r.api.start(id));
      r.h.clock.value = DateTime(2026, 11, 18, 9, 22);
      await r.read(() => r.api.end(id));
      expect(await r.errorCode(() => r.api.markPayment(id, PaymentMark.notPaid)), isNull);
      r.h.clock.value = DateTime(2026, 11, 18, 23, 59);
      expect(await r.errorCode(() => r.api.markPayment(id, PaymentMark.cash)), isNull);
      r.h.clock.value = DateTime(2026, 11, 19, 0, 5);
      expect(await r.errorCode(() => r.api.markPayment(id, PaymentMark.upi)), 'too_late');
      final wed = await r.read(() => r.api.run(from: DateTime(2026, 11, 18), days: 1));
      expect(wed.rides.firstWhere((x) => x.id == id).driverPaidMark, PaymentMark.cash);
      await leave(tester);
    });
  });
}
