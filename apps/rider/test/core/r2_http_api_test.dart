import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// HttpRiderApi's R2 calls against canned responses in the shapes of
/// backend/API.md ("The daily ride", Rider).
void main() {
  late List<http.Request> sent;
  final store = MemorySessionStore()..token = 'tok';

  HttpRiderApi apiWith(http.Response Function(http.Request r) respond) {
    sent = [];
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

  Map<String, Object?> rideJson({
    String status = 'assigned',
    String label = 'Driver confirmed',
    String? arrivedAt,
    String? pickedUpAt,
    String? completedAt,
    String? riderPaidMark,
    int? riderStars,
    bool runningLate = false,
  }) =>
      {
        'id': 'r-102', 'series_id': 's-17', 'slot_id': 'sl-3', 'local_date': '2026-11-18', 'weekday': 3, 'day': 'WED',
        'direction': 'outbound', 'pickup_at': '2026-11-18T03:00:00Z', 'drop_at': '2026-11-18T03:51:00Z',
        'busy_until': '2026-11-18T04:01:00Z', 'local_pickup_time': '08:30', 'local_drop_time': '09:21',
        'time_zone': 'Asia/Kolkata', 'status': status, 'state_label': label,
        'fare': 197, 'usual_payment': 'upi', 'vehicle_type': 'auto', 'travel_minutes': 51, 'distance_km': 15.1,
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'rider_id': 'u-priya', 'rider': {'id': 'u-priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'phone': '9000000101'},
        'driver_id': 'd-ravi',
        'driver': {
          'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi', 'phone': '9000000201', 'vehicle_type': 'auto',
          'vehicle_number': 'KA 05 AB 1234', 'plate': 'KA 05 AB 1234', 'vehicle_desc': 'Green auto · 3 seats',
          'rating': 4.8, 'upi_id': 'ravi@okaxis',
        },
        'version': 3, 'reminder_sent_at': null, 'on_the_way_at': status == 'assigned' ? null : '2026-11-18T02:39:00Z',
        'arrived_at': arrivedAt, 'picked_up_at': pickedUpAt, 'completed_at': completedAt, 'no_show_at': null,
        'failed_at': null, 'late_notice_at': runningLate ? '2026-11-18T02:45:00Z' : null, 'running_late': runningLate,
        'on_my_way_opens_at': '2026-11-18T02:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z', 'no_show_opens_at': null,
        'give_up_reason': null, 'fail_reason': null, 'close_reason': null, 'driver_paid_mark': null,
        'rider_paid_mark': riderPaidMark, 'payment_status': 'unmarked', 'rider_stars': riderStars,
        'rider_tags': <String>[], 'rider_note': null, 'driver_flags': <String>[], 'pin': null,
      };

  Map<String, Object?> err(String code, String message, Object? state) => {'code': code, 'message': message, 'state': state};

  test('rides.next: GET /v1/rides/next with the session, rides with driver and state', () async {
    final api = apiWith((r) => json({'rides': [rideJson()]}));
    final rides = await api.nextRides();
    expect(sent.single.method, 'GET');
    expect(sent.single.url.path, '/v1/rides/next');
    expect(sent.single.headers['authorization'], 'Bearer tok');
    final r = rides.single;
    expect(r.id, 'r-102');
    expect(r.status, RideStatus.assigned);
    expect(r.stateLabel, 'Driver confirmed');
    expect(r.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 3));
    expect(r.fare, 197);
    expect(r.pickup.title, 'Koramangala');
    expect(r.drop.title, 'Whitefield');
    expect(r.driver!.firstName, 'Ravi');
    expect(r.driver!.plate, 'KA 05 AB 1234');
    expect(r.driver!.upiId, 'ravi@okaxis');
    expect(r.direction, RideDirection.outbound);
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
      final api = apiWith((r) => json(rideJson(status: key)));
      expect((await api.ride('r-102')).status, value, reason: key);
    }
  });

  test('ride.get: GET /v1/rides/{id}; picked up and arrived timestamps', () async {
    final api = apiWith((r) => json(rideJson(
        status: 'on_the_way', label: 'In the ride', arrivedAt: '2026-11-18T02:59:00Z', pickedUpAt: '2026-11-18T03:01:00Z')));
    final r = await api.ride('r-102');
    expect(sent.single.url.path, '/v1/rides/r-102');
    expect(r.status, RideStatus.onTheWay);
    expect(r.arrivedAt!.toUtc(), DateTime.utc(2026, 11, 18, 2, 59));
    expect(r.pickedUpAt!.toUtc(), DateTime.utc(2026, 11, 18, 3, 1));
  });

  test('ride.live: GET /v1/rides/{id}/live; position, age, stale, ETA; no PIN', () async {
    final api = apiWith((r) => json({
          'ride_id': 'r-102', 'status': 'on_the_way', 'state_label': 'Ravi is on the way',
          'pickup_at': '2026-11-18T03:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z',
          'on_the_way_at': '2026-11-18T02:39:00Z', 'arrived_at': null, 'picked_up_at': null,
          'position': {'lat': 12.9397, 'lng': 77.6245, 'accuracy_m': 12, 'recorded_at': '2026-11-18T02:50:00Z', 'age_seconds': 80},
          'driver_position': {'lat': 12.9397, 'lng': 77.6245, 'accuracy_m': 12, 'recorded_at': '2026-11-18T02:50:00Z', 'age_seconds': 80},
          'position_age_seconds': 80, 'stale': true, 'eta_minutes': 2, 'arrival_at': '2026-11-18T02:53:00Z',
          'pin': null, 'running_late': false,
          'driver': (rideJson()['driver']), 'pickup': (rideJson()['pickup']), 'drop': (rideJson()['drop']),
          'ride': rideJson(status: 'on_the_way', label: 'Ravi is on the way'),
        }));
    final l = await api.live('r-102');
    expect(sent.single.url.path, '/v1/rides/r-102/live');
    expect(l.status, RideStatus.onTheWay);
    expect(l.stateLabel, 'Ravi is on the way');
    expect(l.position!.lat, 12.9397);
    expect(l.positionAgeSeconds, 80);
    expect(l.stale, isTrue);
    expect(l.etaMinutes, 2);
    expect(l.arrivalAt!.toUtc(), DateTime.utc(2026, 11, 18, 2, 53));
    expect(l.pin, isNull);
    expect(l.ride.id, 'r-102');
  });

  test('ride.live before On my way: no position, no ETA', () async {
    final api = apiWith((r) => json({
          'ride_id': 'r-102', 'status': 'assigned', 'state_label': 'Driver confirmed',
          'pickup_at': '2026-11-18T03:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z',
          'on_the_way_at': null, 'arrived_at': null, 'picked_up_at': null,
          'position': null, 'driver_position': null, 'position_age_seconds': null, 'stale': false,
          'eta_minutes': null, 'arrival_at': null, 'pin': null, 'running_late': false,
          'driver': (rideJson()['driver']), 'pickup': (rideJson()['pickup']), 'drop': (rideJson()['drop']),
          'ride': rideJson(),
        }));
    final l = await api.live('r-102');
    expect(l.position, isNull);
    expect(l.etaMinutes, isNull);
    expect(l.stale, isFalse);
  });

  test('ride.live: 403 forbidden and 404 not_found become ApiExceptions', () async {
    var api = apiWith((r) => json(err('forbidden', 'Not your ride.', null), 403));
    await expectLater(api.live('r-102'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'forbidden')));
    api = apiWith((r) => json(err('not_found', 'No such ride.', null), 404));
    await expectLater(api.live('r-x'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'not_found')));
  });

  test('running late: POST /v1/rides/{id}/running-late → 204; 409 already_sent and wrong_status', () async {
    var api = apiWith((r) => http.Response('', 204));
    await api.runningLate('r-102');
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/v1/rides/r-102/running-late');

    api = apiWith((r) => json(err('already_sent', 'Already sent.', rideJson(status: 'on_the_way', runningLate: true)), 409));
    await expectLater(api.runningLate('r-102'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'already_sent')));
    api = apiWith((r) => json(err('wrong_status', 'Not on the way.', rideJson()), 409));
    await expectLater(api.runningLate('r-102'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'wrong_status')));
  });

  test('paid: POST /v1/rides/{id}/paid {"mark"}; upi and cash', () async {
    for (final (method, mark) in [(PaymentMethod.upi, 'upi'), (PaymentMethod.cash, 'cash')]) {
      final api = apiWith((r) => json(rideJson(status: 'completed', label: 'Completed', completedAt: '2026-11-18T03:52:00Z', riderPaidMark: mark)));
      final r = await api.markPaid('r-102', method);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/rides/r-102/paid');
      expect(jsonDecode(sent.single.body), {'mark': mark});
      expect(r.riderPaidMark, method);
    }
  });

  test('paid before completion: 409 not_completed', () async {
    final api = apiWith((r) => json(err('not_completed', 'Not completed yet.', rideJson()), 409));
    await expectLater(api.markPaid('r-102', PaymentMethod.upi), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'not_completed')));
  });

  test('rate: POST /v1/rides/{id}/rate {stars, tags, note}; 409 already_rated', () async {
    var api = apiWith((r) => json(rideJson(status: 'completed', label: 'Completed', riderStars: 5)));
    final r = await api.rate('r-102', stars: 5, tags: ['on_time', 'smooth_driving'], note: 'Thanks');
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/v1/rides/r-102/rate');
    final body = jsonDecode(sent.single.body) as Map<String, Object?>;
    expect(body['stars'], 5);
    expect(body['tags'], ['on_time', 'smooth_driving']);
    expect(body['note'], 'Thanks');
    expect(r.riderStars, 5);

    api = apiWith((r) => json(err('already_rated', 'Already rated.', rideJson(status: 'completed')), 409));
    await expectLater(api.rate('r-102', stars: 4), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'already_rated')));
  });
}
