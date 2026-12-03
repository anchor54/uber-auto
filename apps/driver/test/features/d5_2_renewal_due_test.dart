import 'package:driver/core/models.dart';
import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart';
import '../helpers/driver_harness.dart';

/// D5.2 Renewal due (opened by "Pay now" on the Earnings plan card): before
/// a claim, after it ("Checking your payment") and after a rejection (the
/// reason and the button active again). Ravi paid through 30 Nov.
void main() {
  group('D5.2 Renewal due', () {
    testWidgets('1 Dec, before a claim: chip, title, line, amount card, pay-by, UPI and reference, warning, button', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 1, 10));
      await r.openRenewalDue();
      final q = await r.read(r.api.plan);

      expect(D5Robot.text('Due · 3 days left'), findsWidgets);
      expect(D5Robot.text('Your December plan fee is due'), findsOneWidget);
      expect(await r.showsText('Your rides go ahead. New requests pause until you pay.'), isTrue);
      expect(D5Robot.text('You can keep driving while you pay'), findsNothing, reason: 'old copy');
      expect(await r.showsText('Auto plan · December'), isTrue);
      expect(find.textContaining(priceRe), findsWidgets);
      expect(await r.showsText('Pay by'), isTrue);
      expect(await r.showsText('Fri 4 Dec, 11:59 PM'), isTrue);
      expect(await r.showsText(q.payeeUpi), isTrue);
      expect(await r.showsText(q.reference), isTrue);
      expect(find.text('Copy'), findsWidgets);
      expect(
          await r.showsText(
              "If we haven't received it by 4 Dec, your account pauses and your riders' rides go to other drivers until you pay."),
          isTrue);
      expect(D5Robot.text('move to backup drivers'), findsNothing, reason: 'old copy');
      await r.see(D5Robot.ivePaid);
      expect(D5Robot.ivePaid, findsOneWidget);
      expect(r.enabledButton(D5Robot.ivePaid), isTrue);
      expect(RegExp("I've paid ${priceRe.pattern}").hasMatch(tester.widget<PrimaryButton>(D5Robot.ivePaid.first).label.replaceAll('’', "'")), isTrue,
          reason: "I've paid ₹1199");
      expect(await r.showsText('Bank transfer details'), isTrue);
      expect(D5Robot.text('Checking your payment'), findsNothing);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('28 Nov: "Due · 6 days left"', (tester) async {
      final r = await d5SignedIn(tester, at: nov28);
      await r.openRenewalDue();
      expect(D5Robot.text('Due · 6 days left'), findsWidgets);
      await leave(tester);
    });

    testWidgets('4 Dec: "Due today"', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 4, 9));
      await r.openRenewalDue();
      expect(D5Robot.text('Due today'), findsWidgets);
      await leave(tester);
    });

    testWidgets("I've paid: Checking your payment, Paid on {date}, We'll confirm soon; the claim is December's", (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 1, 10));
      await r.openRenewalDue();
      await r.claimInApp();
      expect(D5Robot.text('Checking your payment'), findsWidgets);
      expect(D5Robot.text('Paid on'), findsWidgets);
      expect(D5Robot.text("We'll confirm soon."), findsWidgets);
      final q = await r.read(r.api.plan);
      expect(isNamed(q.state, 'claimed'), isTrue);
      final c = q.latestClaim!;
      expect(c.status, PaymentStatus.claimed);
      expect(sameDate(c.periodStart, dec1), isTrue);
      expect(sameDate(c.periodEnd, dec31), isTrue);
      expect(c.amount, 1199);
      expect(r.enabledButton(D5Robot.ivePaid), isFalse, reason: 'one claim per month');
      await leave(tester);
    });

    testWidgets('after a rejection: an orange note with the reason, the button active again', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 1, 10));
      await r.read(() => r.api.claimPayment());
      r.api.adminRejectPayment('No payment with this reference');
      await r.openRenewalDue();
      expect(await r.showsText('No payment with this reference'), isTrue);
      await r.see(D5Robot.ivePaid);
      expect(r.enabledButton(D5Robot.ivePaid), isTrue);
      await r.claimInApp();
      expect(isNamed((await r.read(r.api.plan)).state, 'claimed'), isTrue);
      await leave(tester);
    });
  });
}
