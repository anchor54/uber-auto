import 'dart:convert';

import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/d4_robot.dart' show isNamed;

/// HttpDriverApi's D5 calls against canned responses in the shapes of
/// backend/API.md ("Subscription renewal (D5)"): GET /v1/driver/plan with
/// the renewal block, POST /v1/driver/payments for a month, GET
/// /v1/driver/earnings?month=YYYY-MM; paths, bodies and how each answer is
/// read. Ravi, auto ₹1199, paid through 30 Nov.
void main() {
  late List<http.Request> sent;
  final store = MemorySessionStore()..token = 'tok';

  HttpDriverApi apiWith(http.Response Function(http.Request r) respond) {
    sent = [];
    return HttpDriverApi(
      baseUrl: 'http://api.test',
      store: store,
      client: MockClient((r) async {
        sent.add(r);
        return respond(r);
      }),
    );
  }

  http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
      body == null ? const [] : utf8.encode(jsonEncode(body)), status,
      headers: {'content-type': 'application/json; charset=utf-8'});

  Map<String, Object?> bodyOf(http.Request r) => r.body.isEmpty ? {} : jsonDecode(r.body) as Map<String, Object?>;

  Matcher apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

  Map<String, Object?> paymentJson({String status = 'claimed', String? reason}) => {
        'id': 'p-dec', 'driver_id': 'd-ravi', 'driver_name': 'Ravi Kumar', 'period_start': '2026-12-01',
        'period_end': '2026-12-31', 'amount': 1199, 'reference': 'DRV-10003', 'status': status,
        'claimed_at': '2026-12-01T04:30:00Z', 'reviewed_at': null, 'reject_reason': reason,
      };

  Map<String, Object?> planJson({
    String state = 'due',
    String status = 'live',
    Map<String, Object?>? claim,
    String? holdUntil,
    Map<String, Object?> renewal = const {},
  }) =>
      {
        'plan': {'vehicle_type': 'auto', 'cab_class': '', 'ride_type': 'auto', 'label': 'Auto plan', 'monthly_price': 1199},
        'monthly_price': 1199, 'amount_due': 1199, 'period_start': '2026-12-01', 'period_end': '2026-12-31',
        'days_left': 31, 'days_in_month': 31, 'reference': 'DRV-10003', 'payee_upi': 'commuteride@icici',
        'status': status, 'latest_payment': claim,
        'state': state, 'price': 1199, 'subscription_until': '2026-11-30', 'due_date': '2026-12-01',
        'grace_end': '2026-12-04', 'hold_until': holdUntil, 'latest_claim': claim,
        'renewal': {
          'state': state, 'month': 'December', 'month_start': '2026-12-01', 'due_date': '2026-12-01',
          'grace_end': '2026-12-04', 'pay_by': '2026-12-04', 'pay_by_label': 'Fri 4 Dec, 11:59 PM',
          'days_left_to_pay': 3, 'label': 'December fee due · 3 days left', 'chip': 'Due · 3 days left',
          'paid_till': '2026-11-30', 'next_due_on': '2026-12-01', 'paused_at': null, 'paused_since': null,
          'hold_until': holdUntil, 'hold_passed': false, 'riders': <Object?>[], 'latest_claim': claim,
          'claim_open': claim != null && claim['status'] == 'claimed', 'can_claim': claim == null,
          'warning': "If we haven't received it by 4 Dec, your account pauses and your riders' rides go to other drivers until you pay.",
          ...renewal,
        },
      };

  group('subscription.get', () {
    test('due: GET /v1/driver/plan reads state, dates, price and the renewal block', () async {
      final api = apiWith((_) => json(planJson()));
      final q = await api.plan();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/driver/plan');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(isNamed(q.state, 'due'), isTrue);
      expect(q.status, DriverStatus.live);
      expect(q.monthlyPrice, 1199);
      expect(q.amountDue, 1199);
      expect(q.periodStart, DateTime(2026, 12, 1));
      expect(q.periodEnd, DateTime(2026, 12, 31));
      expect(q.subscriptionUntil, DateTime(2026, 11, 30));
      expect(q.dueDate, DateTime(2026, 12, 1));
      expect(q.graceEnd, DateTime(2026, 12, 4));
      expect(q.holdUntil, isNull);
      expect(q.latestClaim, isNull);
      final r = q.renewal!;
      expect(isNamed(r.state, 'due'), isTrue);
      expect(r.month, 'December');
      expect(r.label, 'December fee due · 3 days left');
      expect(r.chip, 'Due · 3 days left');
      expect(r.daysLeftToPay, 3);
      expect(r.payByLabel, 'Fri 4 Dec, 11:59 PM');
      expect(r.canClaim, isTrue);
      expect(r.claimOpen, isFalse);
      expect(r.holdPassed, isFalse);
      expect(r.riders, isEmpty);
      expect(r.warning, startsWith("If we haven't received it by 4 Dec"));
    });

    test('paid: no chip, no days left', () async {
      final api = apiWith((_) => json(planJson(state: 'paid', renewal: {
            'days_left_to_pay': null, 'chip': null, 'label': 'Paid till 30 Nov · next fee due 1 Dec', 'warning': null,
          })));
      final q = await api.plan();
      expect(isNamed(q.state, 'paid'), isTrue);
      expect(q.renewal!.chip, isNull);
      expect(q.renewal!.daysLeftToPay, isNull);
      expect(q.renewal!.label, 'Paid till 30 Nov · next fee due 1 Dec');
    });

    test('claimed: the latest claim is read', () async {
      final api = apiWith((_) => json(planJson(state: 'claimed', claim: paymentJson(), renewal: {
            'label': 'Checking your payment · paid on 1 Dec', 'chip': null, 'days_left_to_pay': null,
          })));
      final q = await api.plan();
      expect(isNamed(q.state, 'claimed'), isTrue);
      expect(q.latestClaim!.id, 'p-dec');
      expect(q.latestClaim!.status, PaymentStatus.claimed);
      expect(q.latestClaim!.amount, 1199);
      expect(q.renewal!.claimOpen, isTrue);
      expect(q.renewal!.canClaim, isFalse);
      expect(q.renewal!.label, 'Checking your payment · paid on 1 Dec');
    });

    test('paused: hold until, riders with cover lines, the warning', () async {
      final api = apiWith((_) => json(planJson(state: 'paused', status: 'paused', holdUntil: '2026-12-11', renewal: {
            'label': 'Paused since 5 Dec', 'chip': 'Paused since 5 Dec', 'days_left_to_pay': null,
            'paused_at': '2026-12-04T18:35:00Z', 'paused_since': '2026-12-05', 'hold_passed': false,
            'warning': 'After 11 Dec, your riders are offered other regular drivers and may not come back.',
            'riders': [
              {'rider_id': 'u-priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'rides': 3, 'covered': 1, 'cover_line': '1 of 3 rides covered'},
              {'rider_id': 'u-ankit', 'name': 'Ankit Rao', 'first_name': 'Ankit', 'rides': 5, 'covered': 0, 'cover_line': '0 of 5 rides covered'},
            ],
          })));
      final q = await api.plan();
      expect(q.status, DriverStatus.paused);
      expect(isNamed(q.state, 'paused'), isTrue);
      expect(q.holdUntil, DateTime(2026, 12, 11));
      final r = q.renewal!;
      expect(r.chip, 'Paused since 5 Dec');
      expect(r.riders, hasLength(2));
      expect(r.riders.first.name, 'Priya Sharma');
      expect(r.riders.first.firstName, 'Priya');
      expect(r.riders.first.rides, 3);
      expect(r.riders.first.covered, 1);
      expect(r.riders.first.coverLine, '1 of 3 rides covered');
      expect(r.warning, 'After 11 Dec, your riders are offered other regular drivers and may not come back.');
    });

    test('paused after the hold: hold_passed', () async {
      final api = apiWith((_) => json(planJson(state: 'paused', status: 'paused', holdUntil: '2026-12-11', renewal: {
            'hold_passed': true, 'warning': 'Your riders have been offered to other drivers.', 'chip': 'Paused since 5 Dec',
          })));
      final r = (await api.plan()).renewal!;
      expect(r.holdPassed, isTrue);
      expect(r.warning, 'Your riders have been offered to other drivers.');
    });

    test('an approved (pre-live) driver: no renewal block, D5 dates null', () async {
      final api = apiWith((_) => json({
            'plan': {'vehicle_type': 'auto', 'cab_class': '', 'label': 'Auto plan', 'monthly_price': 1199},
            'monthly_price': 1199, 'amount_due': 400, 'period_start': '2026-11-21', 'period_end': '2026-11-30',
            'days_left': 10, 'days_in_month': 30, 'reference': 'DRV-20417', 'payee_upi': 'commuteride@icici',
            'status': 'approved', 'latest_payment': null, 'state': 'due', 'price': 1199,
            'subscription_until': null, 'due_date': null, 'grace_end': null, 'hold_until': null, 'latest_claim': null,
          }));
      final q = await api.plan();
      expect(q.amountDue, 400);
      expect(q.subscriptionUntil, isNull);
      expect(q.dueDate, isNull);
      expect(q.renewal, isNull);
    });
  });

  group('driver.claim_payment (renewal)', () {
    test('POST /v1/driver/payments {period_start: 2026-12-01} → claimed, the whole month', () async {
      final api = apiWith((_) => json(paymentJson(), 201));
      final p = await api.claimPayment(periodStart: DateTime(2026, 12, 1));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/payments');
      expect(bodyOf(sent.single)['period_start'], '2026-12-01');
      expect(p.status, PaymentStatus.claimed);
      expect(p.periodStart, DateTime(2026, 12, 1));
      expect(p.periodEnd, DateTime(2026, 12, 31));
      expect(p.amount, 1199);
    });

    test('409 not_due', () async {
      final api = apiWith((_) => json({'code': 'not_due', 'message': 'Too early.', 'state': null}, 409));
      await expectLater(api.claimPayment(periodStart: DateTime(2027, 1, 1)), apiError('not_due'));
    });

    test('409 already_claimed carries the payment', () async {
      final api = apiWith((_) => json({'code': 'already_claimed', 'message': 'Already.', 'state': paymentJson()}, 409));
      await expectLater(
        api.claimPayment(),
        throwsA(isA<ApiException>()
            .having((e) => e.code, 'code', 'already_claimed')
            .having((e) => e.state, 'state', isA<SubscriptionPayment>().having((p) => p.id, 'id', 'p-dec'))),
      );
    });

    test('422 bad_period', () async {
      final api = apiWith((_) => json({'code': 'bad_period', 'message': 'Bad period.', 'state': null}, 422));
      await expectLater(api.claimPayment(periodStart: DateTime(2026, 12, 15)), apiError('bad_period'));
    });
  });

  group('earnings.month', () {
    Map<String, Object?> earningsJson() => {
          'month': '2026-12', 'month_name': 'December', 'total': 509, 'upi': 353, 'cash': 156, 'upi_count': 2,
          'cash_count': 1, 'commission': 0, 'not_paid': 353, 'not_paid_count': 2, 'rides': 5,
          'unpaid_rides': [
            {'ride_id': 'r-1', 'local_date': '2026-12-03', 'local_pickup_time': '09:50', 'rider_id': 'u-ankit',
             'rider_name': 'Ankit Rao', 'fare': 156, 'driver_paid_mark': 'not_paid'},
            {'ride_id': 'r-2', 'local_date': '2026-12-04', 'local_pickup_time': '08:30', 'rider_id': 'u-priya',
             'rider_name': 'Priya Sharma', 'fare': 197, 'driver_paid_mark': null},
          ],
          'regular_riders': [
            {'rider_id': 'u-priya', 'name': 'Priya Sharma', 'initials': 'PS', 'series_id': 's-1', 'days': 'Mon, Wed, Fri',
             'ways': 'one way', 'since': 'Nov', 'fare': 197, 'line': 'Mon, Wed, Fri · one way · since Nov'},
          ],
        };

    test('GET /v1/driver/earnings?month=2026-12: totals by mark, unpaid rides, regular riders', () async {
      final api = apiWith((_) => json(earningsJson()));
      final e = await api.earnings(DateTime(2026, 12));
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/driver/earnings');
      expect(sent.single.url.queryParameters['month'], '2026-12');
      expect(e.monthName, 'December');
      expect(e.total, 509);
      expect((e.upi, e.upiCount), (353, 2));
      expect((e.cash, e.cashCount), (156, 1));
      expect((e.notPaid, e.notPaidCount), (353, 2));
      expect(e.commission, 0);
      expect(e.rides, 5);
      expect(e.unpaidRides, hasLength(2));
      expect(e.unpaidRides.first.rideId, 'r-1');
      expect(e.unpaidRides.first.fare, 156);
      expect(e.unpaidRides.first.riderName, 'Ankit Rao');
      expect(e.unpaidRides.first.pickupTime, 9 * 60 + 50);
      expect(e.unpaidRides.first.date, DateTime(2026, 12, 3));
      expect(e.unpaidRides.first.mark, PaymentMark.notPaid);
      expect(e.unpaidRides.last.mark, isNull);
      final p = e.regularRiders.single;
      expect(p.name, 'Priya Sharma');
      expect(p.initials, 'PS');
      expect(p.days, 'Mon, Wed, Fri');
      expect(p.ways, 'one way');
      expect(p.since, 'Nov');
      expect(p.fare, 197);
      expect(p.line, 'Mon, Wed, Fri · one way · since Nov');
    });

    test('single-digit months are zero-padded: month=2027-01', () async {
      final api = apiWith((_) => json({...earningsJson(), 'month': '2027-01', 'month_name': 'January'}));
      await api.earnings(DateTime(2027, 1));
      expect(sent.single.url.queryParameters['month'], '2027-01');
    });

    test('422 bad_month', () async {
      final api = apiWith((_) => json({'code': 'bad_month', 'message': 'Bad month.', 'state': null}, 422));
      await expectLater(api.earnings(DateTime(2026, 12)), apiError('bad_month'));
    });
  });
}
