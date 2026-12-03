@Tags(['contract'])
library;

import 'dart:io';

import 'package:driver/core/api.dart';
import 'package:driver/core/fake_api.dart';
import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart' show flat;

/// One script of D5 DriverApi calls (subscription.get with its renewal
/// block, a too-early renewal claim, earnings.month) against the demo
/// backend and, when DRIVER_API_URL is set, the real backend (backend/API.md,
/// "Subscription renewal (D5)"). Both must answer with the same shapes and
/// codes. Read-only apart from claims the backend refuses.
///
///   DRIVER_API_URL=http://localhost:8080 flutter test --tags contract
///
/// The backend must run with FIXED_OTP=123456 and the spec seed (live auto
/// driver Ravi, 9000000201, unless DRIVER_PHONE says otherwise).
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['DRIVER_API_URL'] ?? '';
  final driverPhone = Platform.environment['DRIVER_PHONE'] ?? '9000000201';

  final backends = <String, DriverApi Function()>{
    'demo backend': () => FakeDriverApi(seed: false, seedRun: true),
    if (url.isNotEmpty) 'real backend ($url)': () => HttpDriverApi(baseUrl: url, store: MemorySessionStore()),
  };

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('D5 $name', () {
      late DriverApi api;

      setUpAll(() async {
        api = make();
        final phone = api is FakeDriverApi ? FakeDriverApi.demoPhone : driverPhone;
        await api.sendOtp(phone);
        await api.verifyOtp(phone, FakeDriverApi.demoOtp);
      });

      test('subscription.get: a state, the renewal block, the full monthly price for a whole month', () async {
        final q = await api.plan();
        expect(['paid', 'due', 'claimed', 'paused'], contains(flat(q.state)));
        expect([DriverStatus.live, DriverStatus.paused], contains(q.status));
        expect(q.monthlyPrice, greaterThan(0));
        expect(q.amountDue, q.monthlyPrice, reason: 'a renewal is the full month');
        expect(q.periodStart.day, 1);
        expect(q.periodEnd.month, q.periodStart.month);
        expect(q.periodEnd.add(const Duration(days: 1)).day, 1, reason: 'the month end');
        expect(q.subscriptionUntil, isNotNull);
        expect(q.dueDate, isNotNull);
        expect(q.graceEnd!.difference(q.dueDate!).inDays, 3, reason: 'grace to the 4th');
        final r = q.renewal!;
        expect(flat(r.state), flat(q.state));
        expect(r.month, isNotEmpty);
        expect(r.label, isNotEmpty);
        expect(r.payByLabel, endsWith('11:59 PM'));
        if (flat(q.state) == 'due') {
          expect(r.daysLeftToPay, isNotNull);
          expect(r.chip, isNotNull);
        }
        if (flat(q.state) == 'paused') {
          expect(q.holdUntil, isNotNull);
          for (final x in r.riders) {
            expect(x.coverLine, '${x.covered} of ${x.rides} rides covered');
          }
        } else {
          expect(r.riders, isEmpty);
        }
      });

      test('driver.claim_payment for a month far ahead: refused (not_due), nothing saved', () async {
        final before = await api.plan();
        final far = DateTime(before.periodStart.year, before.periodStart.month + 3, 1);
        try {
          await api.claimPayment(periodStart: far);
          fail('expected a refusal');
        } on ApiException catch (e) {
          expect(['not_due', 'already_claimed'], contains(e.code));
        }
        final after = await api.plan();
        expect(after.latestClaim?.id, before.latestClaim?.id);
      });

      test('earnings.month (this month): totals add up, commission 0', () async {
        final now = DateTime.now();
        final e = await api.earnings(DateTime(now.year, now.month));
        expect(e.monthName, isNotEmpty);
        expect(e.commission, 0);
        expect(e.total, e.upi + e.cash);
        expect(e.notPaidCount, greaterThanOrEqualTo(0));
        expect(e.unpaidRides.length, e.notPaidCount);
        expect(e.rides, greaterThanOrEqualTo(e.upiCount + e.cashCount + e.notPaidCount));
        for (final x in e.regularRiders) {
          expect(x.name, isNotEmpty);
          expect(['one way', 'both ways'], contains(x.ways));
        }
      });
    });
  }
}
