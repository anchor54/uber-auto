import 'dart:convert';

import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// HttpDriverApi's D3 calls against canned responses in the shapes of
/// backend/API.md ("The daily ride", Driver). HLD: no PIN.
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

  Map<String, Object?> rideJson({
    String id = 'r-102',
    String status = 'assigned',
    String rider = 'Priya',
    String pickupAt = '2026-11-18T03:00:00Z',
    String time = '08:30',
    String? arrivedAt,
    String? pickedUpAt,
    String? completedAt,
    String? noShowOpensAt,
    String? driverPaidMark,
    List<String> flags = const [],
    String? giveUpReason,
  }) =>
      {
        'id': id, 'series_id': 's-17', 'slot_id': 'sl-3', 'local_date': '2026-11-18', 'weekday': 3, 'day': 'WED',
        'direction': 'outbound', 'pickup_at': pickupAt, 'drop_at': '2026-11-18T03:51:00Z',
        'busy_until': '2026-11-18T04:01:00Z', 'local_pickup_time': time, 'local_drop_time': '09:21',
        'time_zone': 'Asia/Kolkata', 'status': status, 'state_label': 'Driver confirmed',
        'fare': 197, 'usual_payment': 'upi', 'vehicle_type': 'auto', 'travel_minutes': 51, 'distance_km': 15.1,
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'rider_id': 'u-$rider', 'rider': {'id': 'u-$rider', 'name': '$rider Sharma', 'first_name': rider, 'phone': '9000000101'},
        'driver_id': 'd-ravi', 'driver': null, 'version': 1,
        'reminder_sent_at': null, 'on_the_way_at': null, 'arrived_at': arrivedAt, 'picked_up_at': pickedUpAt,
        'completed_at': completedAt, 'no_show_at': null, 'failed_at': null, 'late_notice_at': null, 'running_late': false,
        'on_my_way_opens_at': '2026-11-18T02:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z',
        'no_show_opens_at': noShowOpensAt, 'give_up_reason': giveUpReason, 'fail_reason': null, 'close_reason': null,
        'driver_paid_mark': driverPaidMark, 'rider_paid_mark': null, 'payment_status': 'unmarked',
        'rider_stars': null, 'rider_tags': <String>[], 'rider_note': null, 'driver_flags': flags, 'pin': null,
      };

  Map<String, Object?> err(String code, Object? state, {Map<String, Object?> extra = const {}}) =>
      {'code': code, 'message': 'msg', 'state': state, ...extra};

  Matcher apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

  test('rides.schedule: GET /v1/driver/run?from=&days=; plan, counts and rides in order', () async {
    final api = apiWith((r) => json({
          'from': '2026-11-18', 'to': '2026-11-18', 'days': 1, 'plan_paid_till': '2026-12-31',
          'ride_count': 2, 'regular_riders': 2,
          'rides': [
            rideJson(),
            rideJson(id: 'r-103', rider: 'Ankit', pickupAt: '2026-11-18T04:20:00Z', time: '09:50'),
          ],
        }));
    final run = await api.run(from: DateTime(2026, 11, 18), days: 1);
    expect(sent.single.method, 'GET');
    expect(sent.single.url.path, '/v1/driver/run');
    expect(sent.single.url.queryParameters, {'from': '2026-11-18', 'days': '1'});
    expect(sent.single.headers['authorization'], 'Bearer tok');
    expect(run.planPaidTill, DateTime(2026, 12, 31));
    expect(run.rideCount, 2);
    expect(run.regularRiders, 2);
    expect(run.rides.map((x) => x.riderFirstName), ['Priya', 'Ankit']);
    final p = run.rides.first;
    expect(p.id, 'r-102');
    expect(p.status, RideStatus.assigned);
    expect(p.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 3));
    expect(p.pickupLabel, 'Koramangala');
    expect(p.dropLabel, 'Whitefield');
    expect(p.fare, 197);
    expect(p.usualPayment, PaymentMethod.upi);
    expect(p.onMyWayOpensAt!.toUtc(), DateTime.utc(2026, 11, 18, 2));
  });

  test('every ride status of API.md is read', () async {
    const statuses = {
      'assigned': RideStatus.assigned,
      'needs_driver': RideStatus.needsDriver,
      'on_the_way': RideStatus.onTheWay,
      'completed': RideStatus.completed,
      'rider_no_show': RideStatus.riderNoShow,
      'failed': RideStatus.failed,
      'skipped': RideStatus.skipped,
      'cancelled': RideStatus.cancelled,
    };
    for (final MapEntry(:key, :value) in statuses.entries) {
      final api = apiWith((r) => json({
            'from': '2026-11-18', 'to': '2026-11-18', 'days': 1, 'plan_paid_till': null,
            'ride_count': 1, 'regular_riders': 1, 'rides': [rideJson(status: key)],
          }));
      expect((await api.run()).rides.single.status, value, reason: key);
    }
  });

  test('on my way: POST …/on-my-way → the ride on_the_way; 409 too_early, ride_reassigned', () async {
    var api = apiWith((r) => json(rideJson(status: 'on_the_way')));
    final ride = await api.onMyWay('r-102');
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/v1/driver/rides/r-102/on-my-way');
    expect(ride.status, RideStatus.onTheWay);

    api = apiWith((r) => json(err('too_early', rideJson(), extra: {'opens_at': '2026-11-18T02:00:00Z'}), 409));
    await expectLater(api.onMyWay('r-102'), apiError('too_early'));
    api = apiWith((r) => json(err('ride_reassigned', rideJson(status: 'needs_driver')), 409));
    await expectLater(api.onMyWay('r-102'), apiError('ride_reassigned'));
  });

  test('location: POST …/location {lat, lng, accuracy} → 204; 409 not_on_the_way', () async {
    var api = apiWith((r) => http.Response('', 204));
    await api.sendLocation('r-102', 12.9397, 77.6245, 12);
    expect(sent.single.url.path, '/v1/driver/rides/r-102/location');
    expect(jsonDecode(sent.single.body), {'lat': 12.9397, 'lng': 77.6245, 'accuracy': 12});
    api = apiWith((r) => json(err('not_on_the_way', rideJson(status: 'completed')), 409));
    await expectLater(api.sendLocation('r-102', 1, 2, 3), apiError('not_on_the_way'));
  });

  test('arrived: POST …/arrived → arrived_at and when no-show opens', () async {
    final api = apiWith((r) => json(rideJson(
        status: 'on_the_way', arrivedAt: '2026-11-18T03:03:00Z', noShowOpensAt: '2026-11-18T03:13:00Z')));
    final ride = await api.arrived('r-102');
    expect(sent.single.url.path, '/v1/driver/rides/r-102/arrived');
    expect(ride.arrivedAt!.toUtc(), DateTime.utc(2026, 11, 18, 3, 3));
    expect(ride.noShowOpensAt!.toUtc(), DateTime.utc(2026, 11, 18, 3, 13));
  });

  test('start: POST …/start with {} (no PIN) → picked_up_at', () async {
    final api = apiWith((r) => json(rideJson(status: 'on_the_way', pickedUpAt: '2026-11-18T03:01:00Z')));
    final ride = await api.start('r-102');
    expect(sent.single.url.path, '/v1/driver/rides/r-102/start');
    final body = sent.single.body.isEmpty ? <String, Object?>{} : jsonDecode(sent.single.body) as Map<String, Object?>;
    expect(body.containsKey('pin'), isFalse);
    expect(ride.pickedUpAt!.toUtc(), DateTime.utc(2026, 11, 18, 3, 1));
  });

  test('no-show: POST …/no-show → rider_no_show; 409 too_soon', () async {
    var api = apiWith((r) => json(rideJson(status: 'rider_no_show')));
    expect((await api.noShow('r-102')).status, RideStatus.riderNoShow);
    expect(sent.single.url.path, '/v1/driver/rides/r-102/no-show');
    api = apiWith((r) => json(err('too_soon', rideJson(status: 'on_the_way'), extra: {'opens_at': '2026-11-18T03:13:00Z'}), 409));
    await expectLater(api.noShow('r-102'), apiError('too_soon'));
  });

  test('end: POST …/end → completed; 409 not_started', () async {
    var api = apiWith((r) => json(rideJson(status: 'completed', completedAt: '2026-11-18T03:52:00Z')));
    final ride = await api.end('r-102');
    expect(sent.single.url.path, '/v1/driver/rides/r-102/end');
    expect(ride.status, RideStatus.completed);
    expect(ride.completedAt!.toUtc(), DateTime.utc(2026, 11, 18, 3, 52));
    api = apiWith((r) => json(err('not_started', rideJson(status: 'on_the_way')), 409));
    await expectLater(api.end('r-102'), apiError('not_started'));
  });

  test('payment: POST …/payment {mark: upi | cash | not_paid}; 409 too_late', () async {
    for (final (mark, wire) in [(PaymentMark.upi, 'upi'), (PaymentMark.cash, 'cash'), (PaymentMark.notPaid, 'not_paid')]) {
      final api = apiWith((r) => json(rideJson(status: 'completed', driverPaidMark: wire)));
      final ride = await api.markPayment('r-102', mark);
      expect(sent.single.url.path, '/v1/driver/rides/r-102/payment');
      expect(jsonDecode(sent.single.body), {'mark': wire});
      expect(ride.driverPaidMark, mark);
    }
    final api = apiWith((r) => json(err('too_late', rideJson(status: 'completed'), extra: {'closed_at': '2026-11-18T18:30:00Z'}), 409));
    await expectLater(api.markPayment('r-102', PaymentMark.upi), apiError('too_late'));
  });

  test('flag: POST …/flag {tags}', () async {
    final api = apiWith((r) => json(rideJson(status: 'completed', flags: ['kept_me_waiting'])));
    final ride = await api.flag('r-102', ['kept_me_waiting']);
    expect(sent.single.url.path, '/v1/driver/rides/r-102/flag');
    expect(jsonDecode(sent.single.body), {'tags': ['kept_me_waiting']});
    expect(ride.driverFlags, ['kept_me_waiting']);
  });

  test('can\'t make it: POST …/cant-make-it {reason} → needs_driver; 409 too_late, wrong_status', () async {
    var api = apiWith((r) => json(rideJson(status: 'needs_driver', giveUpReason: 'vehicle')));
    final ride = await api.cantMakeIt('r-102', reason: 'vehicle');
    expect(sent.single.url.path, '/v1/driver/rides/r-102/cant-make-it');
    expect(jsonDecode(sent.single.body), {'reason': 'vehicle'});
    expect(ride.status, RideStatus.needsDriver);
    expect(ride.giveUpReason, 'vehicle');

    api = apiWith((r) => json(rideJson(status: 'needs_driver')));
    await api.cantMakeIt('r-102');
    final body = sent.single.body.isEmpty ? <String, Object?>{} : jsonDecode(sent.single.body) as Map<String, Object?>;
    expect(body['reason'], isNull, reason: 'the reason is optional');

    api = apiWith((r) => json(err('too_late', rideJson()), 409));
    await expectLater(api.cantMakeIt('r-102'), apiError('too_late'));
    api = apiWith((r) => json(err('wrong_status', rideJson(status: 'on_the_way')), 409));
    await expectLater(api.cantMakeIt('r-102'), apiError('wrong_status'));
  });
}
