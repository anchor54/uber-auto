import 'dart:convert';

import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// HttpDriverApi's D6 calls on the wire (backend/API.md, "One-time rides":
/// GET/PUT /v1/driver/one-time-requests, POST /v1/driver/location, and the
/// one-time fields of the offer object). Running example: Imran's next
/// regular ride is at 17:30 IST (12:00 UTC).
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

  Map<String, dynamic> bodyOf(http.Request r) => r.body.isEmpty ? {} : jsonDecode(r.body) as Map<String, dynamic>;

  Map<String, Object?> switchJson({bool open = true, String? stopAt = '2026-11-24T11:20:00Z', int count = 0, int received = 0}) => {
        'enabled': open, 'open': open, 'on_at': open ? '2026-11-24T05:40:00Z' : null,
        'requests_stop_at': stopAt, 'requests_stop_time': stopAt == null ? null : '16:50',
        'next_regular': {
          'ride_id': 'r-17', 'pickup_at': '2026-11-24T12:00:00Z', 'local_pickup_time': '17:30', 'rider': 'Priya',
          'from': 'Koramangala', 'to': 'Whitefield', 'distance_km': 3.2,
        },
        'today': {'count': count, 'received': received, 'fares': received},
        'commission': 0, 'location_at': '2026-11-24T05:39:45Z',
      };

  group('one_time.switch', () {
    test('GET /v1/driver/one-time-requests reads open and requests_stop_at', () async {
      final api = apiWith((_) => json(switchJson(count: 2, received: 206)));
      final s = await api.oneTimeRequests();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/driver/one-time-requests');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(s.open, isTrue);
      expect((s.requestsStopAt as DateTime).isAtSameMomentAs(DateTime.utc(2026, 11, 24, 11, 20)), isTrue);
      expect(s.today.count, 2);
      expect(s.today.received, 206);
    });

    test('PUT {open: true} turns it on', () async {
      final api = apiWith((_) => json(switchJson()));
      final s = await api.setOneTimeRequests(true);
      expect(sent.single.method, 'PUT');
      expect(sent.single.url.path, '/v1/driver/one-time-requests');
      expect(bodyOf(sent.single)['open'], isTrue);
      expect(s.open, isTrue);
    });

    test('PUT {open: false} turns it off; no stop time', () async {
      final api = apiWith((_) => json(switchJson(open: false, stopAt: null)));
      final s = await api.setOneTimeRequests(false);
      expect(bodyOf(sent.single)['open'], isFalse);
      expect(s.open, isFalse);
      expect(s.requestsStopAt, isNull);
    });

    test('no regular ride left: next_regular and requests_stop_at null', () async {
      final api = apiWith((_) => json({...switchJson(stopAt: null), 'next_regular': null}));
      final s = await api.oneTimeRequests();
      expect(s.requestsStopAt, isNull);
    });

    test('409 not_eligible is an ApiException', () async {
      final api = apiWith((_) => json({'code': 'not_eligible', 'message': 'Your plan has lapsed.', 'state': null}, 409));
      expect(() => api.setOneTimeRequests(true), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'not_eligible')));
    });
  });

  group('location without a ride', () {
    test('POST /v1/driver/location {lat, lng, accuracy} → 204', () async {
      final api = apiWith((_) => http.Response('', 204));
      await api.sendLocationIdle(12.899, 77.6389, 12);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/location');
      final b = bodyOf(sent.single);
      expect(b['lat'], 12.899);
      expect(b['lng'], 77.6389);
      expect(b['accuracy'], 12);
    });

    test('409 not_on_the_way (switch off, no ride) is an ApiException', () async {
      final api = apiWith((_) => json({'code': 'not_on_the_way', 'message': '…', 'state': null}, 409));
      expect(() => api.sendLocationIdle(12.899, 77.6389, 12),
          throwsA(isA<ApiException>().having((e) => e.code, 'code', 'not_on_the_way')));
    });
  });

  group('one-time offers', () {
    Map<String, Object?> offerJson({String bookedFor = 'now', int window = 30}) => {
          'id': 'of-77', 'kind': 'ride', 'series_id': '00000000-0000-0000-0000-000000000000', 'ride_id': 'r-900',
          'round': 1, 'status': 'open', 'outcome': null,
          'opened_at': '2026-11-24T05:40:00Z', 'expires_at': bookedFor == 'now' ? '2026-11-24T05:40:30Z' : '2026-11-24T05:45:00Z',
          'seconds_left': window, 'can_respond': true, 'interested': false, 'interested_at': null, 'dismissed': false,
          'result': null, 'one_time': true, 'booked_for': bookedFor, 'window_seconds': window,
          'radius_km': bookedFor == 'now' ? 5 : null, 'trip_minutes': 22, 'pickup_km': 1.4, 'pickup_minutes': 5,
          'keep_all': true, 'local_date': '2026-11-24', 'pickup_at': '2026-11-24T05:46:00Z', 'local_pickup_time': '11:16',
          'rider': {'first_name': 'Kavya', 'name': 'Kavya Nair', 'rating': 4.8},
          'pickup': {'label': '14th Main, HSR Layout', 'lat': 12.9121, 'lng': 77.6446},
          'drop': {'label': 'Forum Mall', 'lat': 12.9346, 'lng': 77.6113},
          'start_date': '2026-11-24', 'travel_minutes': 22, 'fare_per_ride': 103, 'rides_per_month': 1,
          'fare_per_month': 103, 'usual_payment': 'upi', 'slots': <Object>[], 'vehicle_type': 'auto',
        };

    test('GET /v1/offers reads a now one-time offer: kind ride, ride_id, 30-second window, the fare', () async {
      final api = apiWith((_) => json({'offers': [offerJson()], 'results': <Object>[]}));
      final o = (await api.offers()).offers.single;
      expect(o.kind, OfferKind.ride);
      expect(o.rideId, 'r-900');
      expect(o.expiresAt.difference(o.openedAt), const Duration(seconds: 30));
      expect(o.farePerRide, 103);
      expect(o.rider.firstName, 'Kavya');
      expect(o.canRespond, isTrue);
    });

    test('a later one-time offer: a 5-minute window', () async {
      final api = apiWith((_) => json(offerJson(bookedFor: 'later', window: 300)));
      final o = await api.offer('of-77');
      expect(sent.single.url.path, '/v1/offers/of-77');
      expect(o.expiresAt.difference(o.openedAt), const Duration(minutes: 5));
    });

    test('interest after the window: 409 offer_closed', () async {
      final api = apiWith((_) => json({'code': 'offer_closed', 'message': 'This request has closed.', 'state': offerJson()}, 409));
      await expectLater(api.markInterested('of-77'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'offer_closed')));
      expect(sent.single.url.path, '/v1/offers/of-77/mark-interested');
    });
  });
}
