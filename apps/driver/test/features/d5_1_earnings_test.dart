import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart';
import '../helpers/driver_harness.dart';

/// D5.1 Earnings: this month's fares as marked, commission ₹0, the unpaid
/// rides, the regular riders, and the plan card in each of its four states
/// (paid, due, claimed, paused). Ravi, auto, ₹1199 a month, paid through
/// 30 Nov; Ankit's 09:50 ride on Fri 27 Nov is done and marked UPI (₹156).
void main() {
  group('D5.1 Earnings', () {
    testWidgets('title, month, fares as marked, commission ₹0 (27 Nov)', (tester) async {
      final r = await d5SignedIn(tester);
      await r.openEarnings();
      expect(find.text('Earnings'), findsWidgets);
      expect(D5Robot.text('November'), findsWidgets);
      expect(await r.showsText('Fares received this month · as you marked'), isTrue);
      final e = await r.read(() => r.api.earnings(DateTime(2026, 11)));
      expect(e.upi, 156);
      expect(e.cash, 0);
      expect(e.total, 156);
      expect(e.commission, 0);
      expect(find.textContaining(rupees(156)), findsWidgets);
      expect(await r.showsText('Received by UPI · cash'), isTrue);
      expect(await r.showsText('Commission'), isTrue);
      expect(find.textContaining(rupees(0)), findsWidgets, reason: 'commission ₹0');
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('regular riders: one row each with days, ways, since and fare', (tester) async {
      final r = await d5SignedIn(tester);
      await r.openEarnings();
      expect(await r.showsText('Regular riders'), isTrue);
      expect(await r.showsText('Priya'), isTrue);
      expect(await r.showsText('Mon, Wed, Fri · one way · since'), isTrue);
      expect(find.textContaining(rupees(197)), findsWidgets, reason: "Priya's fare per ride");
      expect(await r.showsText('Ankit'), isTrue);
      final e = await r.read(() => r.api.earnings(DateTime(2026, 11)));
      expect(e.regularRiders.map((x) => x.name.split(' ').first).toSet(), containsAll(['Priya', 'Ankit']));
      await leave(tester);
    });

    testWidgets('Not paid yet: an unmarked ride counts; tapping lists it with Mark paid', (tester) async {
      // 09:00: Ankit's 09:50 is still ahead; Ravi drives it and marks nothing.
      final r = await d5SignedIn(tester, now: DateTime(2026, 11, 27, 9));
      final ride = await r.ankitRide();
      await r.at(DateTime(2026, 11, 27, 9, 30));
      await r.read(() => r.api.onMyWay(ride.id));
      await r.at(DateTime(2026, 11, 27, 9, 50));
      await r.read(() => r.api.arrived(ride.id));
      await r.read(() => r.api.start(ride.id));
      await r.at(DateTime(2026, 11, 27, 10, 30));
      await r.read(() => r.api.end(ride.id));

      await r.openEarnings();
      final e = await r.read(() => r.api.earnings(DateTime(2026, 11)));
      expect(e.notPaidCount, 1);
      expect(e.notPaid, 156);
      expect(e.total, 0);
      final row = D5Robot.text('Not paid yet');
      expect(await r.showsText('Not paid yet · 1 ride'), isTrue);
      await r.tapFinder(row.first);
      expect(D5Robot.text('Mark paid'), findsWidgets);
      await leave(tester);
    });

    testWidgets('plan card, paid: "Auto plan", "Paid till 30 Nov · next fee due 1 Dec", Manage', (tester) async {
      final r = await d5SignedIn(tester);
      await r.openEarnings();
      expect(await r.showsText('Auto plan'), isTrue);
      expect(await r.showsText('Paid till 30 Nov · next fee due 1 Dec'), isTrue);
      expect(r.keyOrText('manage', 'Manage'), findsWidgets);
      expect(D5Robot.text('Pro plan'), findsNothing);
      expect(D5Robot.text('fee due ·'), findsNothing);
      expect(await r.planState(), 'paid');
      await leave(tester);
    });

    testWidgets('plan card, due (28 Nov): "December fee due · 6 days left", ₹1199, Pay now opens D5.2', (tester) async {
      final r = await d5SignedIn(tester, at: nov28);
      await r.openEarnings();
      expect(await r.showsText('December fee due · 6 days left'), isTrue);
      expect(find.textContaining(priceRe), findsWidgets);
      expect(await r.planState(), 'due');
      await r.see(r.keyOrText('pay_now', 'Pay now'));
      await r.tapFinder(r.keyOrText('pay_now', 'Pay now').first);
      await r.waitFor(D5Robot.text('Your December plan fee is due'));
      expect(D5Robot.text('Your December plan fee is due'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('plan card, claimed: "Checking your payment · paid on 28 Nov"', (tester) async {
      final r = await d5SignedIn(tester, at: nov28);
      await r.read(() => r.api.claimPayment());
      await r.openEarnings();
      expect(await r.showsText('Checking your payment · paid on 28 Nov'), isTrue);
      expect(r.key('pay_now'), findsNothing);
      expect(await r.planState(), 'claimed');
      await leave(tester);
    });

    testWidgets('plan card, paused: "Paused since 5 Dec", Pay and reactivate opens D5.3', (tester) async {
      final r = await d5Paused(tester);
      await r.openEarnings();
      expect(await r.showsText('Paused since 5 Dec'), isTrue);
      expect(await r.planState(), 'paused');
      await r.see(r.keyOrText('pay_and_reactivate', 'Pay and reactivate'));
      await r.tapFinder(r.keyOrText('pay_and_reactivate', 'Pay and reactivate').first);
      await r.waitFor(D5Robot.text('Your account is paused'));
      expect(D5Robot.text('Your account is paused'), findsWidgets);
      await leave(tester);
    });

    testWidgets('after the admin confirms December: "Paid till 31 Dec · next fee due 1 Jan"', (tester) async {
      final r = await d5SignedIn(tester, at: nov28);
      await r.read(() => r.api.claimPayment());
      r.api.adminConfirmPayment();
      await r.openEarnings();
      expect(await r.showsText('Paid till 31 Dec · next fee due 1 Jan'), isTrue);
      final q = await r.read(r.api.plan);
      expect(sameDate(q.subscriptionUntil, dec31), isTrue);
      expect(q.status, DriverStatus.live);
      await leave(tester);
    });
  });
}
