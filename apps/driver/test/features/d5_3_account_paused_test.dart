import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart';
import '../helpers/driver_harness.dart';

/// D5.3 Account paused, shown on the Today tab instead of the run while
/// Ravi is paused: before the hold date (riders held until Fri 11 Dec, each
/// with "{n} of {m} rides covered") and after it ("Your riders have been
/// offered to other drivers."). Ravi missed December's fee; the 5 Dec sweep
/// paused him. Priya has 3 rides in the hold (7, 9, 11 Dec), Ankit 5.
void main() {
  group('D5.3 Account paused', () {
    testWidgets('6 Dec: chip, Off duty, title, why, riders held with cover status, warning, amount, button', (tester) async {
      final r = await d5Paused(tester);
      await r.openTodayTab();
      final q = await r.read(r.api.plan);

      expect(D4Robot.screen('PausedBanner'), findsWidgets);
      expect(D5Robot.text('Paused since 5 Dec'), findsWidgets);
      expect(D5Robot.text('Off duty'), findsWidgets);
      expect(D5Robot.text('Your account is paused'), findsWidgets);
      expect(
          await r.showsText(
              "We haven't received December's plan fee, so you can't take rides. Pay and tell us to get your riders back."),
          isTrue);
      expect(await r.showsText('Your riders'), isTrue);
      expect(await r.showsText('Held for you until Fri 11 Dec'), isTrue);
      expect(await r.showsText('Priya'), isTrue);
      expect(await r.showsText('0 of 3 rides covered'), isTrue);
      expect(await r.showsText('Ankit'), isTrue);
      expect(await r.showsText('0 of 5 rides covered'), isTrue);
      expect(D5Robot.text('With a backup driver'), findsNothing, reason: 'old copy');
      expect(
          await r.showsText('After 11 Dec, your riders are offered other regular drivers and may not come back.'), isTrue);
      expect(await r.showsText(q.reference), isTrue);
      expect(find.textContaining(priceRe), findsWidgets);
      await r.see(D5Robot.ivePaid);
      final label = tester.widget<PrimaryButton>(D5Robot.ivePaid.first).label;
      expect(label.endsWith('reactivate'), isTrue, reason: "I've paid ₹1199, reactivate: $label");
      expect(r.enabledButton(D5Robot.ivePaid), isTrue);
      expect(D5Robot.text('Switch to a cheaper plan'), findsNothing, reason: 'one plan only');
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('a cover picked for one of Priya\'s held rides: "1 of 3 rides covered"', (tester) async {
      final r = await d5SignedIn(tester);
      final priyaWed = (await r.heldOn('Priya', DateTime(2026, 12, 9)))!;
      await r.at(dec5Sweep);
      r.api.lapseNow();
      r.api.coverTaken(priyaWed.id, 'Suresh M.');
      await r.at(dec6);
      await r.openTodayTab();
      expect(await r.showsText('1 of 3 rides covered'), isTrue);
      expect(await r.showsText('0 of 5 rides covered'), isTrue);
      await leave(tester);
    });

    testWidgets('12 Dec, after the hold date: "Your riders have been offered to other drivers."', (tester) async {
      final r = await d5Paused(tester, at: DateTime(2026, 12, 12, 8));
      await r.openTodayTab();
      expect(D5Robot.text('Your account is paused'), findsWidgets);
      expect(await r.showsText('Your riders have been offered to other drivers.'), isTrue);
      expect(D5Robot.text('your riders are offered other regular drivers and may not come back'), findsNothing);
      final q = await r.read(r.api.plan);
      expect(q.renewal!.holdPassed, isTrue);
      await leave(tester);
    });

    testWidgets("I've paid ₹1199, reactivate: the checking state; Today stays paused until confirmed", (tester) async {
      final r = await d5Paused(tester);
      await r.openTodayTab();
      await r.claimInApp();
      expect(D5Robot.text('Checking your payment'), findsWidgets);
      expect(D5Robot.text('Paid on'), findsWidgets);
      final q = await r.read(r.api.plan);
      expect(isNamed(q.state, 'paused'), isTrue, reason: 'paused even with a claim waiting');
      expect(q.renewal!.claimOpen, isTrue);
      await r.openTodayTab();
      expect(D5Robot.text('Your account is paused'), findsWidgets);
      await leave(tester);
    });

    testWidgets('Pay and reactivate on the Earnings plan card opens the same screen', (tester) async {
      final r = await d5Paused(tester);
      await r.openPausedFromEarnings();
      expect(await r.showsText('Held for you until Fri 11 Dec'), isTrue);
      await r.see(D5Robot.ivePaid);
      expect(r.enabledButton(D5Robot.ivePaid), isTrue);
      await leave(tester);
    });
  });
}
