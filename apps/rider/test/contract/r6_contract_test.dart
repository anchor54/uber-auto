@Tags(['contract'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:rider/core/api.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/fares.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// One script of R6 RiderApi calls (quote, book now / later, cancel, retry,
/// me) against the demo backend and, when RIDER_API_URL is set, the real
/// backend (backend/API.md, "One-time rides"). Both must answer with the
/// same shapes and the same error codes. Nothing here needs a driver: a
/// now-booking either searches (then is cancelled) or answers none_nearby.
///
///   RIDER_API_URL=http://localhost:8080 flutter test --tags contract
///   (backend with FIXED_OTP=123456 ENABLE_DEV_ROUTES=true; ONE_TIME_RIDES on)
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['RIDER_API_URL'] ?? '';

  final backends = <String, _Backend Function()>{
    'demo backend': _DemoBackend.new,
    if (url.isNotEmpty) 'real backend ($url)': () => _RealBackend(url),
  };

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('R6 $name', () {
      late _Backend b;
      late Place home;
      late Place forum;
      final rnd = Random();
      final phone = '9${rnd.nextInt(900000000) + 100000000}';

      Matcher code(Object c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

      /// A later pickup [days] ahead of the backend's clock, on a 5-minute step.
      Future<DateTime> later({int days = 2, int extraMinutes = 0}) async {
        final now = (await b.now()).toUtc();
        final base = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute - now.minute % 5).add(const Duration(minutes: 5));
        return base.add(Duration(days: days, minutes: extraMinutes + 5 * rnd.nextInt(12)));
      }

      setUpAll(() async {
        b = make();
        await b.api.sendOtp(phone);
        await b.api.verifyOtp(phone, FakeRiderApi.demoOtp);
        home = (await b.api.searchPlaces('HSR')).firstWhere((p) => p.id == 'home');
        forum = (await b.api.searchPlaces('Forum')).firstWhere((p) => p.id == 'forum');
      });

      test('me: one_time_rides_enabled is on', () async {
        expect((await b.api.me()).oneTimeRidesEnabled, isTrue);
      });

      test('quote now: every type with a fare from the fare rules; min away xor none nearby', () async {
        final q = await b.api.oneTimeQuote(pickup: home, drop: forum);
        expect(q.rideTypes, isNotEmpty);
        expect(q.distanceKm, closeTo(roadKm(home, forum), 0.2));
        expect(q.tripMinutes, greaterThan(0));
        for (final o in q.rideTypes) {
          expect(o.fare, closeTo(suggestedFare(o.type, q.distanceKm), 2), reason: '${o.type}');
          if (o.noneNearby) {
            expect(o.minAway, isNull);
          } else {
            expect(o.minAway, isNotNull);
          }
        }
      });

      test('quote later: no min away, none_nearby false; bad_time under 1 hour and over 7 days', () async {
        final q = await b.api.oneTimeQuote(pickup: home, drop: forum, pickupAt: await later());
        for (final o in q.rideTypes) {
          expect(o.minAway, isNull);
          expect(o.noneNearby, isFalse);
        }
        final now = (await b.now()).toUtc();
        final soon = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute - now.minute % 5).add(const Duration(minutes: 30));
        await expectLater(b.api.oneTimeQuote(pickup: home, drop: forum, pickupAt: soon), code('bad_time'));
        await expectLater(b.api.oneTimeQuote(pickup: home, drop: forum, pickupAt: await later(days: 8)), code('bad_time'));
      });

      test('book later: needs_driver, no series, the time and type; listed in rides.next; cancel; cancel again wrong_status', () async {
        final at = await later();
        final r = await b.api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: at, payment: PaymentMethod.upi);
        expect(r.seriesId, isNull);
        expect(r.status, RideStatus.needsDriver);
        expect(r.rideType, RideType.auto);
        expect(r.pickupAt.isAtSameMomentAs(at), isTrue);
        expect(r.drop.title, contains('Forum'));
        expect((await b.api.ride(r.id)).status, RideStatus.needsDriver);
        expect((await b.api.nextRides()).map((x) => x.id), contains(r.id));

        final c = await b.api.cancelRide(r.id);
        expect(c.status, RideStatus.cancelled);
        expect((await b.api.ride(r.id)).status, RideStatus.cancelled);
        await expectLater(b.api.cancelRide(r.id), code('wrong_status'));
        await expectLater(b.api.retryOneTime(r.id), code('not_failed'));
      });

      test('book later out of the window: 422 bad_time', () async {
        await expectLater(
            b.api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: await later(days: 9)), code('bad_time'));
      });

      test('book now: searching (then one at a time, then cancelled free) or 409 none_nearby', () async {
        Ride? r;
        try {
          r = await b.api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto);
        } on ApiException catch (e) {
          expect(e.code, 'none_nearby');
        }
        if (r == null) return;
        expect(r.status, RideStatus.needsDriver);
        expect(r.seriesId, isNull);
        await expectLater(b.api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto), code('active_one_time_exists'));
        final c = await b.api.cancelRide(r.id);
        expect(c.status, RideStatus.cancelled);
      });
    });
  }
}

abstract class _Backend {
  RiderApi get api;
  Future<DateTime> now();
}

class _DemoBackend implements _Backend {
  _DemoBackend() {
    fake = FakeRiderApi(now: () => _now);
  }

  final DateTime _now = DateTime.now();
  late final FakeRiderApi fake;

  @override
  RiderApi get api => fake;

  @override
  Future<DateTime> now() async => _now;
}

class _RealBackend implements _Backend {
  _RealBackend(this.url) : api = HttpRiderApi(baseUrl: url, store: MemorySessionStore());

  final String url;

  @override
  final RiderApi api;

  /// The server clock (dev route; a hundredth of a minute is next to nothing).
  @override
  Future<DateTime> now() async {
    final res = await http.post(Uri.parse('$url/dev/clock/advance'),
        headers: {'content-type': 'application/json'}, body: jsonEncode({'minutes': 0.01}));
    expect(res.statusCode, 200, reason: res.body);
    return DateTime.parse((jsonDecode(res.body) as Map<String, dynamic>)['now'] as String);
  }
}
