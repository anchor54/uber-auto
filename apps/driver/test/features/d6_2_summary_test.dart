import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/driver_harness.dart';
import '../helpers/d6_robot.dart';

/// D6.2 Ride complete (spec "D6.2 Ride complete"): "Ride complete"; "One-time
/// ride · the rider pays you directly"; "Collect from the rider" ₹{fare};
/// "Ask them to pay by UPI to {UPI ID} or in cash."; Received by UPI /
/// Received in cash / Not paid yet; "One-time rides today {n} · ₹{amount}
/// received"; "Commission ₹0"; the next regular ride card; "Keep taking
/// one-time rides"; "Back to today's run".
void main() {
  Future<(D6Robot, DriverRide)> complete(WidgetTester tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final o = await r.ring();
    await r.tap('im_interested');
    await r.tick(30);
    final ride = await r.picked(o);
    await r.driveIt();
    return (r, ride);
  }

  testWidgets('the summary: title, collect the fare, UPI or cash, commission 0, next regular ride, keep the switch', (tester) async {
    final (r, ride) = await complete(tester);
    expect(find.text('Ride complete'), findsWidgets);
    expect(await r.shows('One-time ride · the rider pays you directly'), isTrue);
    expect(await r.shows('Collect from the rider'), isTrue);
    expect(await r.shows('₹${ride.fare}'), isTrue);
    expect(await r.shows('Ask them to pay by UPI to '), isTrue);
    expect(await r.shows(' or in cash.'), isTrue);
    for (final k in ['received_by_upi', 'received_in_cash', 'not_paid_yet']) {
      await r.see(r.key(k));
      expect(r.tappable(k), isTrue, reason: k);
    }
    expect(await r.shows('Commission ₹0'), isTrue);
    expect(await r.shows('Next regular ride · 8:30 AM'), isTrue);
    expect(await r.shows('Priya · Koramangala → Whitefield'), isTrue);
    expect(await r.shows('Requests stop at'), isTrue);
    expect(await r.shows('Keep taking one-time rides'), isTrue);
    expect(await r.shows('Only rides that end in time for'), isTrue);
    await r.see(r.key('back_to_todays_run'));
    expect(r.key('back_to_todays_run'), findsWidgets);
    await leave(tester);
  });

  testWidgets('Received by UPI: the mark is saved; today\'s one-time count and amount go up', (tester) async {
    final (r, ride) = await complete(tester);
    await r.tap('received_by_upi');
    final saved = (await r.run()).rides.firstWhere((x) => x.id == ride.id);
    expect(saved.status, RideStatus.completed);
    expect(saved.driverPaidMark, PaymentMark.upi);
    expect(await r.shows('One-time rides today 1 · ₹${ride.fare} received'), isTrue);
    final s = await r.switchState();
    expect(s.today.count, 1);
    expect(s.today.received, ride.fare);
    await leave(tester);
  });

  testWidgets('Not paid yet: counted, nothing received', (tester) async {
    final (r, ride) = await complete(tester);
    await r.tap('not_paid_yet');
    final saved = (await r.run()).rides.firstWhere((x) => x.id == ride.id);
    expect(saved.driverPaidMark, PaymentMark.notPaid);
    expect(await r.shows('One-time rides today 1 · ₹0 received'), isTrue);
    await leave(tester);
  });

  testWidgets('the switch stays on after the ride; turning it off here turns it off', (tester) async {
    final (r, _) = await complete(tester);
    expect((await r.switchState()).open, isTrue, reason: 'one_time_on stays as it was');
    final sw = find.descendant(of: D6Robot.summary, matching: find.byWidgetPredicate((w) => w.runtimeType.toString().startsWith('Switch')));
    await r.see(sw);
    await tester.tap(sw.first);
    await r.settle(10);
    expect((await r.switchState()).open, isFalse);
    await leave(tester);
  });

  testWidgets('Back to today\'s run: Today with the one-time ride done and Priya next', (tester) async {
    final (r, _) = await complete(tester);
    await r.tap('received_in_cash');
    await r.tap('back_to_todays_run');
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(D6Robot.summary, findsNothing);
    expect(await r.shows('Priya'), isTrue);
    await leave(tester);
  });
}
