import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// HttpRiderApi's R5 calls against canned responses in the shapes of
/// backend/API.md ("Account and ending a series"): paths, methods, bodies and
/// how each answer is read. The spec's example: Priya's S-17, Mon/Wed/Fri
/// 08:30 and 18:30 with Ravi, ending after Fri 27 Nov 18:30 (13:00 UTC).
void main() {
  late List<http.Request> sent;
  late MemorySessionStore store;

  HttpRiderApi apiWith(http.Response Function(http.Request r) respond) {
    sent = [];
    store = MemorySessionStore()..token = 'tok';
    return HttpRiderApi(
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
  Matcher code(String c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));
  Map<String, Object?> err(String code, Object? state, [Map<String, Object?> extra = const {}]) =>
      {'code': code, 'message': 'Message for $code.', 'state': state, ...extra};

  const ravi = {
    'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi', 'phone': '9000000201', 'vehicle_type': 'auto',
    'vehicle_number': 'KA 05 AB 1234', 'plate': 'KA 05 AB 1234', 'vehicle_desc': 'Green auto · 3 seats',
    'rating': 4.8, 'upi_id': 'ravi@okaxis',
  };

  Map<String, Object?> slotJson(int weekday, String day, String direction, String time) => {
        'id': 'sl-$weekday-$direction', 'weekday': weekday, 'day': day, 'direction': direction, 'timing': 'pickup_at',
        'arrive_by_time': null, 'local_pickup_time': time, 'estimated_drop_time': null,
        'driver_id': 'd-ravi', 'driver': ravi, 'active': true, 'finding_driver': false,
      };

  const lastRide = {
    'ride_id': 'r-fri-ret', 'local_date': '2026-11-27', 'day': 'FRI', 'direction': 'return',
    'pickup_at': '2026-11-27T13:00:00Z', 'local_pickup_time': '18:30', 'label': 'Fri 27 Nov, 18:30',
  };

  Map<String, Object?> seriesJson({
    String status = 'active',
    String? endsOn,
    String? endReason,
    String? endedAt,
    String usualPayment = 'upi',
  }) =>
      {
        'id': 's-17', 'rider_id': 'u-priya', 'status': status, 'city': 'blr', 'vehicle_type': 'auto', 'ride_type': 'auto',
        'preferences': <String>[], 'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'}, 'time_zone': 'Asia/Kolkata',
        'start_date': '2026-11-16', 'distance_km': 15.1, 'travel_minutes': 51, 'suggested_fare': 197,
        'usual_payment': usualPayment, 'requested_at': '2026-11-10T04:30:00Z', 'created_at': '2026-11-10T04:30:00Z',
        'version': 5,
        'slots': [
          for (final (d, n) in const [(1, 'MON'), (3, 'WED'), (5, 'FRI')]) ...[
            slotJson(d, n, 'outbound', '08:30'),
            slotJson(d, n, 'return', '18:30'),
          ],
        ],
        'offer': null, 'pause': null,
        'ends_on': endsOn, 'end_reason': endReason, 'ended_at': endedAt,
        'last_ride': endsOn == null ? null : lastRide,
        'status_label': endsOn == null ? 'Active' : 'Ends Fri 27 Nov',
      };

  Map<String, Object?> card(Map<String, Object?> s, String chip, {bool past = false}) => {
        ...s,
        'chip': chip, 'route': 'Koramangala ⇄ Whitefield', 'days': 'Mon, Wed and Fri', 'fare': 197,
        'paid_to': 'Ravi', 'fare_line': 'Per ride, paid to Ravi', 'driver': ravi,
        'last_ride_line': s['ends_on'] == null ? null : 'Your last ride is Fri 27 Nov, 18:30.',
        'can_end': !past, 'can_keep': s['ends_on'] != null && !past, 'is_past': past,
      };

  group('account.get', () {
    test('GET /v1/account → name, phone, usual payment, cards with chips, past', () async {
      final api = apiWith((_) => json({
            'id': 'u-priya', 'name': 'Priya Sharma', 'phone': '9000000101', 'usual_payment': 'cash',
            'series': [card(seriesJson(endsOn: '2026-11-27', endReason: 'working_from_home'), 'Ends Fri 27 Nov')],
            'past': [
              card({...seriesJson(status: 'ended', endsOn: '2026-11-02', endedAt: '2026-11-02T05:00:00Z'), 'id': 's-9'}, 'Ended 2 Nov', past: true),
            ],
            'month': {
              'month': '2026-11', 'rides': 4, 'completed': 3, 'marked_paid': 2, 'paid_amount': 394, 'not_marked': 1,
              'not_marked_amount': 197, 'line': '4 rides · 1 not marked paid',
            },
            'month_rides': 4, 'month_not_marked': 1, 'has_series': true,
          }));
      final a = await api.account();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/account');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(a.name, 'Priya Sharma');
      expect(a.phone, '9000000101');
      expect(a.usualPayment, PaymentMethod.cash);
      expect(a.series.single.id, 's-17');
      expect(a.series.single.chip, 'Ends Fri 27 Nov');
      expect(a.series.single.lastRideLine, 'Your last ride is Fri 27 Nov, 18:30.');
      expect(a.past.single.id, 's-9');
      expect(a.past.single.chip, 'Ended 2 Nov');
    });
  });

  group('rides.history', () {
    test('GET /v1/rides/history?month=2026-11 → rows with outcome and paid mark', () async {
      Map<String, Object?> row(String id, String outcome, String? mark, String label, bool can) => {
            'id': id, 'series_id': 's-17', 'kind': 'series', 'local_date': '2026-11-20', 'day': 'FRI',
            'pickup_at': '2026-11-20T03:00:00Z', 'local_pickup_time': '08:30', 'direction': 'outbound',
            'from': 'Koramangala', 'to': 'Whitefield', 'route': 'Koramangala → Whitefield', 'driver': ravi,
            'driver_name': 'Ravi', 'status': outcome == 'completed' ? 'completed' : 'skipped', 'outcome': outcome,
            'outcome_label': outcome == 'completed' ? 'Completed' : 'Skipped', 'fare': 197, 'paid_mark': mark,
            'paid_label': label, 'can_mark_paid': can, 'mark_until': can ? '2026-11-27T03:51:00Z' : null,
          };
      final api = apiWith((_) => json({
            'month': '2026-11',
            'months': ['2026-11', '2026-10', '2026-09', '2026-08', '2026-07', '2026-06'],
            'summary': {
              'rides': 3, 'completed': 2, 'marked_paid': 1, 'paid_amount': 197, 'not_marked': 1, 'not_marked_amount': 197,
              'line': '3 rides · ₹197 marked paid · 1 not marked',
            },
            'rides': [row('r-3', 'completed', 'upi', 'UPI', true), row('r-2', 'completed', null, 'Not marked', true), row('r-1', 'skipped', null, 'Not marked', false)],
          }));
      final m = await api.history(DateTime(2026, 11));
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/rides/history');
      expect(sent.single.url.queryParameters['month'], '2026-11');
      expect(m.rides.map((r) => r.id).toList(), ['r-3', 'r-2', 'r-1']);
      expect(m.rides[0].paidMark, PaymentMethod.upi);
      expect(m.rides[0].paidLabel, 'UPI');
      expect(m.rides[1].paidMark, isNull);
      expect(m.rides[1].canMarkPaid, isTrue);
      expect(m.rides[2].canMarkPaid, isFalse);
    });

    test('422 bad_month', () async {
      final api = apiWith((_) => json(err('bad_month', null), 422));
      await expectLater(api.history(DateTime(2026, 1)), code('bad_month'));
      expect(sent.single.url.queryParameters['month'], '2026-01');
    });
  });

  group('ride.rider_paid', () {
    test('409 too_late', () async {
      final api = apiWith((_) => json(err('too_late', null), 409));
      await expectLater(api.markPaid('r-2', PaymentMethod.cash), code('too_late'));
      expect(sent.single.url.path, '/v1/rides/r-2/paid');
      expect(bodyOf(sent.single), {'mark': 'cash'});
    });
  });

  group('series.set_usual_payment', () {
    test('POST /v1/series/{id}/usual-payment {usual_payment} → the series', () async {
      final api = apiWith((_) => json(seriesJson(usualPayment: 'cash')));
      final s = await api.setUsualPayment('s-17', PaymentMethod.cash);
      expect(sent.single.method, anyOf('POST', 'PUT'));
      expect(sent.single.url.path, '/v1/series/s-17/usual-payment');
      expect(bodyOf(sent.single), {'usual_payment': 'cash'});
      expect(s.usualPayment, PaymentMethod.cash);
    });

    test('409 ended', () async {
      final api = apiWith((_) => json(err('ended', seriesJson(status: 'ended')), 409));
      await expectLater(api.setUsualPayment('s-17', PaymentMethod.upi), code('ended'));
    });
  });

  group('series.end.preview', () {
    test('POST /v1/series/{id}/end/preview → driver, line, last-ride choices', () async {
      Map<String, Object?> choice(String id, String date, String day, String dir, String at, String time, String label, int n) => {
            'ride_id': id, 'local_date': date, 'day': day, 'direction': dir, 'pickup_at': at, 'local_pickup_time': time,
            'label': label, 'ends_on': date, 'cancels': [for (var i = 0; i < n; i++) 'r-x$i'], 'cancel_count': n,
            'button_label': 'End after ${label.split(',').first}',
          };
      final api = apiWith((_) => json({
            'series': seriesJson(), 'driver_name': 'Ravi', 'line': 'Choose your last ride. Ravi is told right away.',
            'choices': [
              choice('r-wed-ret', '2026-11-25', 'WED', 'return', '2026-11-25T13:00:00Z', '18:30', 'Wed 25 Nov, 18:30', 9),
              choice('r-fri-ret', '2026-11-27', 'FRI', 'return', '2026-11-27T13:00:00Z', '18:30', 'Fri 27 Nov, 18:30', 6),
            ],
            'now': {'cancels': ['r-a', 'r-b'], 'cancel_count': 12, 'button_label': 'End now'},
            'reasons': [
              {'code': 'changing_job', 'label': 'Changing job or office'},
              {'code': 'working_from_home', 'label': 'Working from home more'},
            ],
            'pause_instead': true,
          }));
      final p = await api.endPreview('s-17');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/end/preview');
      expect(p.driverName, 'Ravi');
      expect(p.lastRideChoices.map((c) => c.rideId).toList(), ['r-wed-ret', 'r-fri-ret']);
      final fri = p.lastRideChoices.last;
      expect(fri.pickupAt, DateTime.utc(2026, 11, 27, 13));
      expect(fri.label, 'Fri 27 Nov, 18:30');
      expect(fri.buttonLabel, 'End after Fri 27 Nov');
      expect(fri.cancelCount, 6);
    });

    test('409 wrong_status', () async {
      final api = apiWith((_) => json(err('wrong_status', seriesJson(status: 'finding_driver')), 409));
      await expectLater(api.endPreview('s-17'), code('wrong_status'));
    });
  });

  group('series.end', () {
    test('with a last ride: {last_ride_id, reason} → ends_on, cancelled rides', () async {
      final api = apiWith((_) => json({
            'series': seriesJson(endsOn: '2026-11-27', endReason: 'working_from_home'), 'ends_on': '2026-11-27',
            'ended': false, 'last_ride': lastRide, 'rides_cancelled': ['r-30-out', 'r-30-ret'],
          }));
      final res = await api.endSeries('s-17', lastRideId: 'r-fri-ret', reason: 'working_from_home');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/end');
      expect(bodyOf(sent.single), {'last_ride_id': 'r-fri-ret', 'reason': 'working_from_home'});
      expect(res.endsOn, DateTime(2026, 11, 27));
      expect(res.ended, isFalse);
      expect(res.ridesCancelled, ['r-30-out', 'r-30-ret']);
      expect(res.series.endsOn, DateTime(2026, 11, 27));
      expect(res.series.endReason, 'working_from_home');
      expect(res.series.status, SeriesStatus.active);
    });

    test('now: {now: true} (no reason given: none sent or null) → ended', () async {
      final api = apiWith((_) => json({
            'series': seriesJson(status: 'ended', endsOn: '2026-11-23', endedAt: '2026-11-23T04:30:00Z'),
            'ends_on': '2026-11-23', 'ended': true, 'last_ride': null, 'rides_cancelled': ['r-1'],
          }));
      final res = await api.endSeries('s-17', now: true);
      final b = bodyOf(sent.single);
      expect(b['now'], isTrue);
      expect(b.containsKey('last_ride_id') ? b['last_ride_id'] : null, isNull);
      expect(b['reason'], isNull);
      expect(res.ended, isTrue);
      expect(res.series.status, SeriesStatus.ended);
      expect(res.series.endedAt, DateTime.utc(2026, 11, 23, 4, 30));
    });

    test('409 too_close_to_pickup, 409 wrong_status, 422 not_a_future_ride', () async {
      for (final (status, c) in const [(409, 'too_close_to_pickup'), (409, 'wrong_status'), (422, 'not_a_future_ride')]) {
        final api = apiWith((_) => json(err(c, seriesJson(), {'cutoff_at': '2026-11-23T02:00:00Z'}), status));
        await expectLater(api.endSeries('s-17', lastRideId: 'r-mon'), code(c));
      }
    });
  });

  group('series.keep', () {
    test('POST /v1/series/{id}/keep → series, rides restored and offered', () async {
      final api = apiWith((_) => json({
            'series': seriesJson(), 'rides_restored': ['r-30-ret'], 'rides_offered': ['r-30-out'], 'rides_paused': <String>[],
          }));
      final res = await api.keepSeries('s-17');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/keep');
      expect(res.series.endsOn, isNull);
      expect(res.ridesRestored, ['r-30-ret']);
      expect(res.ridesOffered, ['r-30-out']);
    });

    test('409 already_ended, no_end_scheduled', () async {
      for (final c in const ['already_ended', 'no_end_scheduled']) {
        final api = apiWith((_) => json(err(c, seriesJson()), 409));
        await expectLater(api.keepSeries('s-17'), code(c));
      }
    });
  });

  group('auth.sign_out', () {
    test('POST /v1/auth/sign-out → 204; the saved session is cleared', () async {
      final api = apiWith((_) => http.Response('', 204));
      await api.signOut();
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/auth/sign-out');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(store.token, isNull);
    });

    test('a failed sign-out still clears the session on this device', () async {
      final api = apiWith((_) => json(err('unauthorized', null), 401));
      try {
        await api.signOut();
      } on ApiException {
        // allowed
      }
      expect(store.token, isNull);
    });
  });
}
