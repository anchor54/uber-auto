import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// HttpRiderApi's one-time calls on the wire (backend/API.md, "One-time
/// rides (R6 rider, D6 driver)" and GET /v1/me): paths, methods, bodies and
/// the answers read back. Running example: Kavya, 14th Main HSR Layout →
/// Forum Mall, an auto now; Imran found.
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

  Map<String, dynamic> bodyOf(http.Request r) => r.body.isEmpty ? {} : jsonDecode(r.body) as Map<String, dynamic>;

  const hsr = Place(id: 'home', title: '14th Main, HSR Layout', detail: 'HSR Layout', lat: 12.9121, lng: 77.6446);
  const forum = Place(id: 'forum', title: 'Forum Mall', detail: 'Koramangala', lat: 12.9346, lng: 77.6113);

  const imran = {
    'id': 'd-imran', 'name': 'Imran Khan', 'first_name': 'Imran', 'phone': '9000000211', 'vehicle_type': 'auto',
    'vehicle_number': 'KA 01 AB 4321', 'plate': 'KA 01 AB 4321', 'vehicle_desc': 'Green auto · 3 seats',
    'rating': 4.9, 'upi_id': 'imran@okaxis',
  };

  Map<String, Object?> rideJson({
    String id = 'r-900',
    String status = 'needs_driver',
    String label = 'Finding a driver',
    Map<String, Object?>? driver,
    String bookedFor = 'now',
    String? failReason,
    Map<String, Object?> extra = const {},
  }) =>
      {
        'id': id, 'series_id': null, 'slot_id': null, 'kind': 'one_time', 'booked_for': bookedFor,
        'local_date': '2026-11-24', 'weekday': 2, 'day': 'TUE', 'direction': 'outbound',
        'pickup_at': '2026-11-24T05:46:00Z', 'drop_at': '2026-11-24T06:08:00Z', 'busy_until': '2026-11-24T06:18:00Z',
        'local_pickup_time': '11:16', 'local_drop_time': '11:38', 'time_zone': 'Asia/Kolkata',
        'status': status, 'state_label': label, 'fare': 103, 'usual_payment': 'upi', 'vehicle_type': 'auto',
        'ride_type': 'auto', 'cab_class': null, 'travel_minutes': 22, 'trip_minutes': 22, 'distance_km': 6.8,
        'pickup': {'lat': 12.9121, 'lng': 77.6446, 'label': '14th Main, HSR Layout'},
        'drop': {'lat': 12.9346, 'lng': 77.6113, 'label': 'Forum Mall'},
        'rider_id': 'u-kavya', 'rider': {'id': 'u-kavya', 'name': 'Kavya Rao', 'first_name': 'Kavya', 'phone': '9000000111'},
        'driver_id': driver?['id'], 'driver': driver, 'version': 1,
        'reminder_sent_at': null, 'on_the_way_at': driver == null ? null : '2026-11-24T05:40:31Z', 'arrived_at': null,
        'picked_up_at': null, 'completed_at': null, 'no_show_at': null,
        'failed_at': failReason == null ? null : '2026-11-24T05:42:00Z', 'late_notice_at': null, 'running_late': false,
        'on_my_way_opens_at': null, 'sets_off_by': null, 'no_show_opens_at': null, 'give_up_reason': null,
        'fail_reason': failReason, 'close_reason': null, 'driver_paid_mark': null, 'rider_paid_mark': null,
        'payment_status': 'unmarked', 'rider_stars': null, 'rider_tags': <String>[], 'rider_note': null,
        'driver_flags': <String>[], 'pin': null, 'eta_minutes': driver == null ? null : 6, 'can_cancel': true,
        'cancel_needs_reason': false, 'cancel_until': null, 'cancel_reason': null, 'cancelled_at': null,
        'cancelled_by': null, 'retry_of': null, 'make_it_weekly': null, 'book_one_time': false,
        'is_cover': false, 'finding': status == 'needs_driver', 'reason_line': null, 'regular_driver': null,
        ...extra,
      };

  Map<String, Object?> option(String type, String label, int fare, {int? minAway, bool none = false}) => {
        'ride_type': type, 'label': label, 'description': '', 'seats': 3, 'fare': fare, 'trip_minutes': 22,
        'distance_km': 6.8, 'available': !none, 'none_nearby': none, 'min_away': minAway, 'nearest_km': none ? null : 1.4,
        'away_line': none ? 'None nearby' : '$minAway min away · up to 3',
      };

  group('one_time.quote', () {
    test('now: POST /v1/one-time-rides/quote {pickup, drop, when: now}; reads every type', () async {
      final api = apiWith((_) => json({
            'booked_for': 'now', 'pickup_at': null, 'distance_km': 6.8, 'trip_minutes': 22,
            'pickup': {'lat': 12.9121, 'lng': 77.6446, 'label': '14th Main, HSR Layout'},
            'drop': {'lat': 12.9346, 'lng': 77.6113, 'label': 'Forum Mall'},
            'ride_types': [
              option('auto', 'Auto', 103, minAway: 6),
              option('cab_suv', 'Cab · SUV', 280, none: true),
            ],
          }));
      final q = await api.oneTimeQuote(pickup: hsr, drop: forum);
      final r = sent.single;
      expect(r.method, 'POST');
      expect(r.url.path, '/v1/one-time-rides/quote');
      expect(r.headers['authorization'], 'Bearer tok');
      final b = bodyOf(r);
      expect(b['when'], 'now');
      expect(b.containsKey('pickup_at') ? b['pickup_at'] : null, isNull);
      expect(b['pickup'], {'lat': 12.9121, 'lng': 77.6446, 'label': '14th Main, HSR Layout'});
      expect((b['drop'] as Map)['label'], 'Forum Mall');
      expect((b['drop'] as Map)['lat'], 12.9346);

      expect(q.distanceKm, 6.8);
      expect(q.tripMinutes, 22);
      final auto = q.rideTypes.firstWhere((o) => o.type == RideType.auto);
      expect(auto.fare, 103);
      expect(auto.minAway, 6);
      expect(auto.noneNearby, isFalse);
      final suv = q.rideTypes.firstWhere((o) => o.type == RideType.cabSuv);
      expect(suv.noneNearby, isTrue);
      expect(suv.minAway, isNull);
    });

    test('later: when "later" with pickup_at in UTC', () async {
      final api = apiWith((_) => json({
            'booked_for': 'later', 'pickup_at': '2026-11-28T03:30:00Z', 'distance_km': 6.8, 'trip_minutes': 22,
            'pickup': {'lat': 12.9121, 'lng': 77.6446, 'label': '14th Main, HSR Layout'},
            'drop': {'lat': 12.9346, 'lng': 77.6113, 'label': 'Forum Mall'},
            'ride_types': [option('auto', 'Auto', 103)],
          }));
      final at = DateTime.utc(2026, 11, 28, 3, 30);
      final q = await api.oneTimeQuote(pickup: hsr, drop: forum, pickupAt: at);
      final b = bodyOf(sent.single);
      expect(b['when'], 'later');
      expect(DateTime.parse(b['pickup_at'] as String).isAtSameMomentAs(at), isTrue);
      expect((b['pickup_at'] as String).endsWith('Z'), isTrue, reason: 'times are UTC RFC 3339');
      expect(q.rideTypes.single.minAway, isNull);
    });

    test('422 bad_time is an ApiException', () async {
      final api = apiWith((_) => json({'code': 'bad_time', 'message': 'Pick a time 1 hour to 7 days ahead.', 'state': null}, 422));
      expect(() => api.oneTimeQuote(pickup: hsr, drop: forum, pickupAt: DateTime.utc(2026, 11, 24, 6)),
          throwsA(isA<ApiException>().having((e) => e.code, 'code', 'bad_time')));
    });
  });

  group('one_time.book', () {
    test('POST /v1/one-time-rides with ride_type and payment_method; reads the answer\'s ride', () async {
      final api = apiWith((_) => json({
            'ride': rideJson(),
            'offer': {'id': 'of-1', 'kind': 'ride', 'round': 1, 'status': 'open', 'expires_at': '2026-11-24T05:40:30Z'},
          }, 201));
      final r = await api.bookOneTime(pickup: hsr, drop: forum, rideType: RideType.auto, payment: PaymentMethod.cash);
      final req = sent.single;
      expect(req.method, 'POST');
      expect(req.url.path, '/v1/one-time-rides');
      final b = bodyOf(req);
      expect(b['ride_type'], 'auto');
      expect(b['payment_method'], 'cash');
      expect(b['when'], 'now');
      expect((b['pickup'] as Map)['label'], '14th Main, HSR Layout');
      expect((b['drop'] as Map)['label'], 'Forum Mall');
      expect(r.id, 'r-900');
      expect(r.seriesId, isNull);
      expect(r.status, RideStatus.needsDriver);
      expect(r.rideType, RideType.auto);
      expect(r.fare, 103);
      expect(r.drop.title, 'Forum Mall');
      expect(r.driver, isNull);
    });

    test('a cab type goes as its config key; later carries pickup_at', () async {
      final api = apiWith((_) => json({'ride': rideJson(bookedFor: 'later'), 'offer': null}, 201));
      await api.bookOneTime(
          pickup: hsr, drop: forum, rideType: RideType.cabSedan, pickupAt: DateTime.utc(2026, 11, 28, 3, 30), payment: PaymentMethod.upi);
      final b = bodyOf(sent.single);
      expect(b['ride_type'], 'cab_sedan');
      expect(b['when'], 'later');
      expect(DateTime.parse(b['pickup_at'] as String).isAtSameMomentAs(DateTime.utc(2026, 11, 28, 3, 30)), isTrue);
      expect(b['payment_method'], 'upi');
    });

    for (final c in ['none_nearby', 'active_one_time_exists', 'one_time_off']) {
      test('409 $c is an ApiException with that code', () async {
        final api = apiWith((_) => json({'code': c, 'message': '…', 'state': null}, 409));
        expect(() => api.bookOneTime(pickup: hsr, drop: forum, rideType: RideType.auto),
            throwsA(isA<ApiException>().having((e) => e.code, 'code', c)));
      });
    }
  });

  group('one_time.retry and ride.cancel', () {
    test('retry: POST /v1/one-time-rides/{id}/retry → the new ride', () async {
      final api = apiWith((_) => json({
            'ride': rideJson(id: 'r-901', extra: {'retry_of': 'r-900'}),
            'offer': {'id': 'of-2', 'kind': 'ride', 'round': 1, 'status': 'open', 'expires_at': '2026-11-24T05:43:30Z'},
          }, 201));
      final r = await api.retryOneTime('r-900');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/one-time-rides/r-900/retry');
      expect(r.id, 'r-901');
      expect(r.status, RideStatus.needsDriver);
    });

    test('retry 409 not_failed', () async {
      final api = apiWith((_) => json({'code': 'not_failed', 'message': '…', 'state': rideJson()}, 409));
      expect(() => api.retryOneTime('r-900'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'not_failed')));
    });

    test('cancel: POST /v1/rides/{id}/cancel, no reason while free', () async {
      final api = apiWith((_) => json(rideJson(status: 'cancelled', label: 'Cancelled')));
      final r = await api.cancelRide('r-900');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/rides/r-900/cancel');
      expect(bodyOf(sent.single)['reason'], isNull);
      expect(r.status, RideStatus.cancelled);
    });

    test('cancel with a reason sends it', () async {
      final api = apiWith((_) => json(rideJson(status: 'cancelled', label: 'Cancelled', extra: {'cancel_reason': 'Plans changed'})));
      await api.cancelRide('r-900', reason: 'Plans changed');
      expect(bodyOf(sent.single)['reason'], 'Plans changed');
    });

    for (final (status, c) in [(422, 'reason_required'), (409, 'too_close_to_pickup'), (409, 'wrong_status')]) {
      test('cancel $status $c', () async {
        final api = apiWith((_) => json({'code': c, 'message': '…', 'state': rideJson(driver: imran, status: 'on_the_way')}, status));
        expect(() => api.cancelRide('r-900'), throwsA(isA<ApiException>().having((e) => e.code, 'code', c)));
      });
    }
  });

  group('reading one-time rides', () {
    test('ride.get on the way: the driver, no PIN, no series', () async {
      final api = apiWith((_) => json(rideJson(status: 'on_the_way', label: 'Imran is on the way', driver: imran)));
      final r = await api.ride('r-900');
      expect(r.seriesId, isNull);
      expect(r.status, RideStatus.onTheWay);
      expect(r.driver?.name, 'Imran Khan');
      expect(r.driver?.plate, 'KA 01 AB 4321');
      expect(r.driver?.upiId, 'imran@okaxis');
      expect(r.rideType, RideType.auto);
    });

    test('rides.next lists a one-time ride beside series rides; a failed one reads no_driver', () async {
      final api = apiWith((_) => json({
            'rides': [rideJson(status: 'failed', label: 'No driver found', failReason: 'no_driver', extra: {'book_one_time': true})],
          }));
      final r = (await api.nextRides()).single;
      expect(r.seriesId, isNull);
      expect(r.status, RideStatus.failed);
      expect(r.failReason, 'no_driver');
    });

    test('a cab_sedan one-time ride reads its type', () async {
      final api = apiWith((_) => json(rideJson(extra: {'vehicle_type': 'cab_sedan', 'ride_type': 'cab_sedan', 'cab_class': 'sedan'})));
      expect((await api.ride('r-900')).rideType, RideType.cabSedan);
    });
  });

  group('GET /v1/me', () {
    test('one_time_rides_enabled true / false', () async {
      for (final on in [true, false]) {
        final api = apiWith((_) => json({
              'id': 'u-kavya', 'phone': '9000000111', 'role': 'rider', 'name': 'Kavya Rao',
              'one_time_rides_enabled': on, 'features': {'one_time_rides': on},
            }));
        final me = await api.me();
        expect(sent.single.method, 'GET');
        expect(sent.single.url.path, '/v1/me');
        expect(me.oneTimeRidesEnabled, on);
      }
    });
  });
}
