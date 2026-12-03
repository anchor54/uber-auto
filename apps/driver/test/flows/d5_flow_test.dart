import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart';
import '../helpers/driver_harness.dart';

/// Flow D5 on the demo backend (spec "The monthly calendar" and the
/// app-level test), two ways:
///   renewal on time: 27 Nov paid → 28 Nov due (Today chip, plan card) →
///     I've paid → claimed → the admin confirms → paid till 31 Dec;
///   lapse: no payment → 1 Dec due, rides still go ahead → 5 Dec sweep
///     pauses → 6 Dec Today shows Account paused (riders held, offers
///     hidden) → I've paid, reactivate → the admin confirms → Today returns
///     and the held rides come back.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
  };

  for (final entry in sizes.entries) {
    testWidgets('renewal on time: 27 Nov paid → 28 Nov due → I\'ve paid → confirmed → paid till 31 Dec, on ${entry.key}',
        (tester) async {
      final r = await d5SignedIn(tester, size: entry.value);

      // 27 Nov: paid through 30 Nov; no chip.
      await r.openEarnings();
      expect(await r.showsText('Paid till 30 Nov · next fee due 1 Dec'), isTrue);
      await r.openTodayTab();
      expect(D5Robot.text('fee due'), findsNothing);

      // 28 Nov 10:00: due. The reminder shows as Today's chip and the card.
      await r.at(nov28);
      await r.openTodayTab();
      expect(D5Robot.text('December fee due · 6 days left'), findsOneWidget);
      await r.openEarnings();
      expect(await r.showsText('December fee due · 6 days left'), isTrue);

      // Pay now → D5.2 → I've paid ₹1199.
      await r.backToTabs();
      await r.see(r.keyOrText('pay_now', 'Pay now'));
      await r.tapFinder(r.keyOrText('pay_now', 'Pay now').first);
      await r.waitFor(D5Robot.text('Your December plan fee is due'));
      expect(D5Robot.text('Due · 6 days left'), findsWidgets);
      await r.claimInApp();
      expect(D5Robot.text("We'll confirm soon."), findsWidgets);
      var q = await r.read(r.api.plan);
      expect(isNamed(q.state, 'claimed'), isTrue);
      expect(sameDate(q.latestClaim!.periodStart, dec1), isTrue);

      // Back on Earnings: checking.
      await r.openEarnings();
      expect(await r.showsText('Checking your payment · paid on 28 Nov'), isTrue);

      // The admin confirms.
      r.api.adminConfirmPayment();
      await r.openEarnings();
      expect(await r.showsText('Paid till 31 Dec · next fee due 1 Jan'), isTrue);
      q = await r.read(r.api.plan);
      expect(isNamed(q.state, 'paid'), isTrue);
      expect(q.status, DriverStatus.live);
      expect(sameDate(q.subscriptionUntil, dec31), isTrue);

      // 1 Dec: nothing due; Ravi still gets offers.
      await r.at(DateTime(2026, 12, 1, 7));
      await r.openTodayTab();
      expect(D5Robot.text('fee due'), findsNothing);
      expect(await r.errorCode(r.api.offers), isNull);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('lapse: unpaid → 5 Dec paused → 6 Dec Account paused, offers hidden, rides held → pay → live again, on ${entry.key}',
        (tester) async {
      final r = await d5SignedIn(tester, size: entry.value);
      final ankitMon = (await r.heldOn('Ankit', DateTime(2026, 12, 7)))!;
      final priyaWed = (await r.heldOn('Priya', DateTime(2026, 12, 9)))!;

      // 1 Dec 07:00: due, 3 days left; today's ride goes ahead.
      await r.at(DateTime(2026, 12, 1, 7));
      await r.openTodayTab();
      expect(D5Robot.text('December fee due · 3 days left'), findsOneWidget);
      expect(await r.showsText('Ankit'), isTrue);

      // 5 Dec 00:05: the first sweep after the grace pauses Ravi.
      await r.at(dec5Sweep);
      r.api.lapseNow();
      var q = await r.read(r.api.plan);
      expect(q.status, DriverStatus.paused);
      expect(sameDate(q.holdUntil, dec11), isTrue);

      // 6 Dec: Today shows Account paused with the riders held for him.
      await r.at(dec6);
      await r.openTodayTab();
      expect(D4Robot.screen('PausedBanner'), findsWidgets);
      expect(D5Robot.text('Your account is paused'), findsWidgets);
      expect(D5Robot.text('Paused since 5 Dec'), findsWidgets);
      expect(await r.showsText('Held for you until Fri 11 Dec'), isTrue);
      expect(await r.showsText('0 of 3 rides covered'), isTrue);
      expect(await r.showsText('0 of 5 rides covered'), isTrue);

      // Rides held: none of the next week's rides is Ravi's to drive now.
      expect(await r.heldOn('Ankit', DateTime(2026, 12, 7)), isNull);
      expect(await r.heldOn('Priya', DateTime(2026, 12, 9)), isNull);

      // Offers hidden: a new request for auto drivers doesn't reach him.
      final offer = r.api.addRideOffer();
      expect(await r.errorCode(r.api.offers), 'not_eligible');
      await r.openTab('tab.requests');
      expect(r.key('requests.interested.${offer.id}'), findsNothing);

      // Pay: I've paid ₹1199, reactivate.
      await r.openTodayTab();
      await r.claimInApp();
      expect(D5Robot.text('Checking your payment'), findsWidgets);

      // The admin confirms: live, paid till 31 Dec, Today returns, rides back.
      r.api.adminConfirmPayment();
      await r.openTodayTab();
      expect(D5Robot.text('Your account is paused'), findsNothing);
      expect(D4Robot.screen('PausedBanner'), findsNothing);
      expect(find.byType(TodayScreen), findsOneWidget);
      q = await r.read(r.api.plan);
      expect(q.status, DriverStatus.live);
      expect(sameDate(q.subscriptionUntil, dec31), isTrue);
      expect((await r.heldOn('Ankit', DateTime(2026, 12, 7)))?.id, ankitMon.id);
      expect((await r.heldOn('Priya', DateTime(2026, 12, 9)))?.id, priyaWed.id);
      expect(await r.errorCode(r.api.offers), isNull);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });
  }
}
