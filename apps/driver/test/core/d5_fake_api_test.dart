import 'dart:async';

import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart' show d5Backend, sameDate, isNamed, flat, nov30, dec1, dec4, dec11, dec31;

/// The demo backend plays D5 the way backend/API.md ("Subscription renewal
/// (D5)") and the Go backend's renewal rules say: the plan's renewal state
/// and its copy by date; claims (not_due, already_claimed); confirmation;
/// the lapse after the grace (held off by a claim under 3 days old); the
/// pause (rides in the hold leave Ravi, riders keep him); reactivation; the
/// hold date; earnings by payment mark. Ravi, auto ₹1199, paid through
/// 30 Nov; Priya Mon/Wed/Fri 08:30 (₹197), Ankit weekdays 09:50 (₹156).
void main() {
  late DateTime now;
  late FakeDriverApi api;
  late List<String> pushes;
  late StreamSubscription<String> sub;

  setUp(() async {
    now = DateTime(2026, 11, 27, 10);
    api = d5Backend(() => now);
    pushes = [];
    sub = api.pushes.listen(pushes.add);
    await api.sendOtp(FakeDriverApi.demoPhone);
    await api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp);
  });

  tearDown(() => sub.cancel());

  Future<String?> code(Future<Object?> Function() call) async {
    try {
      await call();
      return null;
    } on ApiException catch (e) {
      return e.code;
    }
  }

  Future<DriverRide?> held(String rider, DateTime day) async {
    for (final r in (await api.run(from: day)).rides) {
      if (r.riderFirstName == rider && sameDate(r.date, day)) return r;
    }
    return null;
  }

  Future<void> pausedOn5Dec() async {
    now = DateTime(2026, 12, 5, 0, 5);
    api.lapseNow();
  }

  group('subscription.get by date', () {
    test('27 Nov: paid; period December, full price; may claim already', () async {
      final q = await api.plan();
      expect(flat(q.state), 'paid');
      expect(q.status, DriverStatus.live);
      expect(sameDate(q.subscriptionUntil, nov30), isTrue);
      expect(sameDate(q.dueDate, dec1), isTrue);
      expect(sameDate(q.graceEnd, dec4), isTrue);
      expect(q.holdUntil, isNull);
      expect(sameDate(q.periodStart, dec1), isTrue);
      expect(sameDate(q.periodEnd, dec31), isTrue);
      expect(q.amountDue, 1199);
      expect(q.monthlyPrice, 1199);
      final r = q.renewal!;
      expect(isNamed(r.state, 'paid'), isTrue);
      expect(r.month, 'December');
      expect(r.label, 'Paid till 30 Nov · next fee due 1 Dec');
      expect(r.chip, isNull);
      expect(r.daysLeftToPay, isNull);
      expect(r.canClaim, isTrue);
      expect(r.claimOpen, isFalse);
    });

    test('28 Nov: due, 6 days left; pay by Fri 4 Dec, 11:59 PM; the warning', () async {
      now = DateTime(2026, 11, 28, 10);
      final q = await api.plan();
      expect(flat(q.state), 'due');
      final r = q.renewal!;
      expect(r.daysLeftToPay, 6);
      expect(r.label, 'December fee due · 6 days left');
      expect(r.chip, 'Due · 6 days left');
      expect(r.payByLabel, 'Fri 4 Dec, 11:59 PM');
      expect(r.warning,
          "If we haven't received it by 4 Dec, your account pauses and your riders' rides go to other drivers until you pay.");
    });

    test('1 Dec: 3 days left; 3 Dec: "1 day left"; 4 Dec: due today', () async {
      now = DateTime(2026, 12, 1, 10);
      var r = (await api.plan()).renewal!;
      expect(r.label, 'December fee due · 3 days left');
      expect(r.chip, 'Due · 3 days left');
      now = DateTime(2026, 12, 3, 10);
      r = (await api.plan()).renewal!;
      expect(r.label, 'December fee due · 1 day left');
      expect(r.chip, 'Due · 1 day left');
      now = DateTime(2026, 12, 4, 23);
      r = (await api.plan()).renewal!;
      expect(r.daysLeftToPay, 0);
      expect(r.label, 'December fee due today');
      expect(r.chip, 'Due today');
    });

    test('grace: no offers (403 not_eligible), but the rides go ahead', () async {
      now = DateTime(2026, 12, 1, 7);
      expect(await code(api.offers), 'not_eligible');
      final ankit = await held('Ankit', dec1);
      expect(ankit, isNotNull);
      expect(ankit!.status, RideStatus.assigned);
      now = DateTime(2026, 12, 1, 9, 20);
      expect(await code(() => api.onMyWay(ankit.id)), isNull);
      expect((await api.me()).status, DriverStatus.live);
    });
  });

  group('driver.claim_payment (renewal)', () {
    test('26 Nov: 409 not_due (more than 4 days before December)', () async {
      now = DateTime(2026, 11, 26, 10);
      expect((await api.plan()).renewal!.canClaim, isFalse);
      expect(await code(() => api.claimPayment()), 'not_due');
    });

    test('27 Nov: claims December, the full month at the full price; claimed', () async {
      final p = await api.claimPayment(periodStart: dec1);
      expect(p.status, PaymentStatus.claimed);
      expect(sameDate(p.periodStart, dec1), isTrue);
      expect(sameDate(p.periodEnd, dec31), isTrue);
      expect(p.amount, 1199);
      final q = await api.plan();
      expect(flat(q.state), 'claimed');
      expect(q.latestClaim?.id, p.id);
      expect(q.renewal!.label, 'Checking your payment · paid on 27 Nov');
      expect(q.renewal!.claimOpen, isTrue);
      expect(q.renewal!.canClaim, isFalse);
    });

    test('omitted period = the month due; a second claim: 409 already_claimed with that payment', () async {
      now = DateTime(2026, 12, 1, 10);
      final p = await api.claimPayment();
      expect(sameDate(p.periodStart, dec1), isTrue);
      try {
        await api.claimPayment();
        fail('expected already_claimed');
      } on ApiException catch (e) {
        expect(e.code, 'already_claimed');
        expect(e.state, isA<SubscriptionPayment>());
        expect((e.state as SubscriptionPayment).id, p.id);
      }
    });

    test('December confirmed: claiming it again is already_claimed; January on 20 Dec is not_due', () async {
      await api.claimPayment();
      api.adminConfirmPayment();
      now = DateTime(2026, 12, 20, 10);
      expect(await code(() => api.claimPayment(periodStart: dec1)), 'already_claimed');
      expect(await code(() => api.claimPayment(periodStart: DateTime(2027, 1, 1))), 'not_due');
      now = DateTime(2026, 12, 28, 10);
      expect(await code(() => api.claimPayment(periodStart: DateTime(2027, 1, 1))), isNull);
    });
  });

  group('admin.confirm_payment (renewal)', () {
    test('on time: paid till 31 Dec, still live; push driver_payment_confirmed', () async {
      now = DateTime(2026, 12, 1, 10);
      await api.claimPayment();
      api.adminConfirmPayment();
      await pumpEventQueue();
      final q = await api.plan();
      expect(flat(q.state), 'paid');
      expect(q.status, DriverStatus.live);
      expect(sameDate(q.subscriptionUntil, dec31), isTrue);
      expect(q.renewal!.label, 'Paid till 31 Dec · next fee due 1 Jan');
      expect(sameDate((await api.me()).subscriptionUntil, dec31), isTrue);
      expect(pushes, contains('driver_payment_confirmed'));
      expect(await code(api.offers), isNull);
    });

    test('rejected: can claim again', () async {
      now = DateTime(2026, 12, 1, 10);
      await api.claimPayment();
      api.adminRejectPayment('No payment with this reference');
      final q = await api.plan();
      expect(flat(q.state), 'due');
      expect(q.renewal!.canClaim, isTrue);
      expect(q.latestClaim?.rejectReason, 'No payment with this reference');
      expect(await code(() => api.claimPayment()), isNull);
    });
  });

  group('subscription_lapse', () {
    test('4 Dec 23:00 (still in the grace): no pause', () async {
      now = DateTime(2026, 12, 4, 23);
      api.lapseNow();
      expect((await api.me()).status, DriverStatus.live);
    });

    test('5 Dec 00:05 unpaid: paused, hold until 11 Dec; push driver_paused; a repeat does nothing', () async {
      await pausedOn5Dec();
      await pumpEventQueue();
      var q = await api.plan();
      expect(q.status, DriverStatus.paused);
      expect(flat(q.state), 'paused');
      expect(sameDate(q.holdUntil, dec11), isTrue);
      expect(q.renewal!.label, 'Paused since 5 Dec');
      expect(q.renewal!.chip, 'Paused since 5 Dec');
      expect(q.renewal!.holdPassed, isFalse);
      expect(q.renewal!.warning, 'After 11 Dec, your riders are offered other regular drivers and may not come back.');
      expect(pushes.where((k) => k == 'driver_paused'), hasLength(1));

      now = DateTime(2026, 12, 5, 0, 6);
      api.lapseNow();
      await pumpEventQueue();
      q = await api.plan();
      expect(sameDate(q.holdUntil, dec11), isTrue);
      expect(pushes.where((k) => k == 'driver_paused'), hasLength(1));
    });

    test('a late first run on 7 Dec holds until 13 Dec', () async {
      now = DateTime(2026, 12, 7, 0, 5);
      api.lapseNow();
      final q = await api.plan();
      expect(q.status, DriverStatus.paused);
      expect(sameDate(q.holdUntil, DateTime(2026, 12, 13)), isTrue);
    });

    test('paused: the rides in the hold leave Ravi; riders listed with cover status; no offers', () async {
      await pausedOn5Dec();
      for (final day in [DateTime(2026, 12, 7), DateTime(2026, 12, 9), dec11]) {
        expect(await held('Priya', day), isNull, reason: 'Priya $day');
        expect(await held('Ankit', day), isNull, reason: 'Ankit $day');
      }
      final riders = (await api.plan()).renewal!.riders;
      final priya = riders.firstWhere((x) => x.name.startsWith('Priya'));
      final ankit = riders.firstWhere((x) => x.name.startsWith('Ankit'));
      expect((priya.rides, priya.covered, priya.coverLine), (3, 0, '0 of 3 rides covered'));
      expect((ankit.rides, ankit.covered, ankit.coverLine), (5, 0, '0 of 5 rides covered'));
      expect(await code(api.offers), 'not_eligible');
      expect(await code(() => api.setOneTimeRequests(true)), 'not_eligible');
    });

    test('a claim under 3 days old holds the pause off; once rejected, the next run pauses', () async {
      now = DateTime(2026, 12, 4, 23);
      await api.claimPayment();
      now = DateTime(2026, 12, 5, 0, 5);
      api.lapseNow();
      expect((await api.me()).status, DriverStatus.live);
      expect(flat((await api.plan()).state), 'claimed');
      now = DateTime(2026, 12, 6, 10);
      api.adminRejectPayment('No payment with this reference');
      api.lapseNow();
      expect((await api.me()).status, DriverStatus.paused);
    });

    test('a claim older than 3 days does not hold it off; paused even with the claim waiting', () async {
      now = DateTime(2026, 12, 1, 10);
      await api.claimPayment();
      await pausedOn5Dec();
      final q = await api.plan();
      expect(q.status, DriverStatus.paused);
      expect(flat(q.state), 'paused');
      expect(q.renewal!.claimOpen, isTrue);
    });

    test('12 Dec, after the hold: "Your riders have been offered to other drivers."', () async {
      await pausedOn5Dec();
      now = DateTime(2026, 12, 12, 8);
      final r = (await api.plan()).renewal!;
      expect(r.holdPassed, isTrue);
      expect(r.warning, 'Your riders have been offered to other drivers.');
    });
  });

  group('reactivation', () {
    test('within the hold: live, paid to 31 Dec; uncovered held rides come back, covered ones stay; push', () async {
      final priyaWed = (await held('Priya', DateTime(2026, 12, 9)))!;
      final priyaFri = (await held('Priya', dec11))!;
      final ankitMon = (await held('Ankit', DateTime(2026, 12, 7)))!;
      await pausedOn5Dec();
      api.coverTaken(priyaWed.id, 'Suresh M.');
      final priya = (await api.plan()).renewal!.riders.firstWhere((x) => x.name.startsWith('Priya'));
      expect(priya.coverLine, '1 of 3 rides covered');

      now = DateTime(2026, 12, 6, 10);
      final p = await api.claimPayment();
      expect(sameDate(p.periodStart, dec1), isTrue);
      api.adminConfirmPayment();
      await pumpEventQueue();
      final q = await api.plan();
      expect(q.status, DriverStatus.live);
      expect(flat(q.state), 'paid');
      expect(sameDate(q.subscriptionUntil, dec31), isTrue);
      expect(q.holdUntil, isNull);
      expect(pushes, contains('driver_reactivated'));
      expect((await held('Priya', dec11))?.id, priyaFri.id);
      expect((await held('Ankit', DateTime(2026, 12, 7)))?.id, ankitMon.id);
      expect(await held('Priya', DateTime(2026, 12, 9)), isNull, reason: 'covered by Suresh: stays with him');
      expect(await code(api.offers), isNull);
    });

    test('a paused driver may claim (renewal); 409 already_claimed for a second one', () async {
      await pausedOn5Dec();
      expect(await code(() => api.claimPayment()), isNull);
      expect(await code(() => api.claimPayment()), 'already_claimed');
    });
  });

  group('earnings.month', () {
    Future<DriverRide> drive(String rider, DateTime pickup, PaymentMark? mark) async {
      final r = (await held(rider, pickup))!;
      now = pickup.subtract(const Duration(minutes: 30));
      await api.onMyWay(r.id);
      now = pickup;
      await api.arrived(r.id);
      await api.start(r.id);
      now = pickup.add(const Duration(minutes: 45));
      final done = await api.end(r.id);
      if (mark != null) await api.markPayment(r.id, mark);
      return done;
    }

    test('five December rides marked upi, upi, cash, not_paid and none: totals by mark; commission 0', () async {
      await api.claimPayment();
      api.adminConfirmPayment();
      await drive('Ankit', DateTime(2026, 12, 1, 9, 50), PaymentMark.upi);
      await drive('Priya', DateTime(2026, 12, 2, 8, 30), PaymentMark.upi);
      await drive('Ankit', DateTime(2026, 12, 2, 9, 50), PaymentMark.cash);
      await drive('Ankit', DateTime(2026, 12, 3, 9, 50), PaymentMark.notPaid);
      final last = await drive('Priya', DateTime(2026, 12, 4, 8, 30), null);

      final e = await api.earnings(DateTime(2026, 12));
      expect(e.monthName, 'December');
      expect((e.upi, e.upiCount), (156 + 197, 2));
      expect((e.cash, e.cashCount), (156, 1));
      expect((e.notPaid, e.notPaidCount), (156 + 197, 2), reason: 'unmarked counts as not paid');
      expect(e.total, 156 + 197 + 156);
      expect(e.commission, 0);
      expect(e.rides, 5);
      expect(e.unpaidRides.map((x) => x.rideId), contains(last.id));
      expect(e.unpaidRides.map((x) => x.fare).toList()..sort(), [156, 197]);
    });

    test('regular riders with days, ways, since and fare', () async {
      final e = await api.earnings(DateTime(2026, 11));
      final priya = e.regularRiders.firstWhere((x) => x.name.startsWith('Priya'));
      expect(priya.days, 'Mon, Wed, Fri');
      expect(priya.ways, 'one way');
      expect(priya.fare, 197);
      expect(priya.initials, isNotEmpty);
      final ankit = e.regularRiders.firstWhere((x) => x.name.startsWith('Ankit'));
      expect(ankit.fare, 156);
      expect(e.commission, 0);
      expect(e.upi, 156, reason: "today's 09:50 Ankit ride, marked UPI by the seed");
    });

    test('a month with no rides: zeros', () async {
      final e = await api.earnings(DateTime(2026, 10));
      expect((e.total, e.upi, e.cash, e.notPaid, e.rides, e.commission), (0, 0, 0, 0, 0, 0));
      expect(e.unpaidRides, isEmpty);
    });
  });

  test('setSubscriptionUntil: driver.get shows Ravi paid through 30 Nov', () async {
    expect(sameDate((await api.me()).subscriptionUntil, nov30), isTrue);
  });
}
