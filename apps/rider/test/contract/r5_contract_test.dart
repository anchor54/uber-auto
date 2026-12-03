@Tags(['contract'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:rider/core/api.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

import '../helpers/series_fixtures.dart';

/// One script of R5 RiderApi calls (account, usual payment, history, end
/// preview, end with a last ride, keep, end now, sign out) against the demo
/// backend and, when RIDER_API_URL is set, the real backend (backend/API.md,
/// "Account and ending a series"). Both must answer with the same shapes and
/// the same error codes. The tests run in order on one series.
///
///   RIDER_API_URL=http://localhost:8080 flutter test --tags contract
///   (backend with FIXED_OTP=123456 ENABLE_DEV_ROUTES=true)
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['RIDER_API_URL'] ?? '';
  final sweepToken = Platform.environment['SWEEP_TOKEN'] ?? '';
  final driverPhones = (Platform.environment['DRIVER_PHONES'] ?? '9000000201,9000000202,9000000203,9000000204').split(',');

  final backends = <String, _Backend Function()>{
    'demo backend': _DemoBackend.new,
    if (url.isNotEmpty) 'real backend ($url)': () => _RealBackend(url, sweepToken, driverPhones),
  };

  Matcher code(Object c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('R5 $name', () {
      late _Backend b;
      late Series series;
      final rnd = Random();
      final phone = '9${rnd.nextInt(900000000) + 100000000}';
      final morning = 360 + 5 * rnd.nextInt(24); // 6:00–7:55
      final days = {1 + rnd.nextInt(5), 6};

      setUpAll(() async {
        b = make();
        await b.api.sendOtp(phone);
        await b.api.verifyOtp(phone, FakeRiderApi.demoOtp);
        Future<Place> place(String q, String id) async => (await b.api.searchPlaces(q)).firstWhere((p) => p.id == id);
        series = await b.api.createSeries(commuteRequest(
          pickup: await place('HSR', 'home'),
          drop: await place('Embassy', 'etv'),
          weekdays: days,
          time: morning,
          returnTrip: false,
          rideType: RideType.auto,
        ));
        await b.driversInterested(series.id);
        await b.closeRound();
        series = await b.api.getSeries(series.id);
        expect(series.status, SeriesStatus.active, reason: 'a driver must be picked for the R5 script');
      });

      test('account: the rider, one Active card, usual payment', () async {
        final a = await b.api.account();
        expect(a.phone, contains(phone));
        final card = a.series.firstWhere((c) => c.id == series.id);
        expect(card.chip, 'Active');
        expect(a.usualPayment, PaymentMethod.upi);
      });

      test('usual payment: cash, then back to UPI; bad month in the future', () async {
        expect((await b.api.setUsualPayment(series.id, PaymentMethod.cash)).usualPayment, PaymentMethod.cash);
        expect((await b.api.getSeries(series.id)).usualPayment, PaymentMethod.cash);
        expect((await b.api.setUsualPayment(series.id, PaymentMethod.upi)).usualPayment, PaymentMethod.upi);
        final now = await b.now();
        expect((await b.api.history(now)).rides, isEmpty, reason: 'a new rider has no past rides');
        await expectLater(b.api.history(DateTime(now.year, now.month + 1)), code('bad_month'));
        await expectLater(b.api.history(DateTime(now.year, now.month - 6)), code('bad_month'));
      });

      test('end preview: choices in pickup order with button labels; changes nothing', () async {
        final p = await b.api.endPreview(series.id);
        expect(p.lastRideChoices.length, greaterThanOrEqualTo(2));
        final times = [for (final c in p.lastRideChoices) c.pickupAt];
        for (var i = 1; i < times.length; i++) {
          expect(times[i].isAfter(times[i - 1]), isTrue);
        }
        for (final c in p.lastRideChoices) {
          expect(c.buttonLabel, startsWith('End after '));
        }
        expect(p.lastRideChoices.last.cancelCount, 0);
        expect(p.lastRideChoices.first.cancelCount, greaterThan(0));
        expect((await b.api.getSeries(series.id)).endsOn, isNull);
      });

      test('end after the first choice → ends_on, later rides cancelled; Ends chip; keep restores', () async {
        final p = await b.api.endPreview(series.id);
        final first = p.lastRideChoices.first;
        final res = await b.api.endSeries(series.id, lastRideId: first.rideId, reason: 'working_from_home');
        expect(res.ended, isFalse);
        expect(res.endsOn, isNotNull);
        expect(res.ridesCancelled, isNotEmpty);
        final cancelled = await b.api.ride(res.ridesCancelled.first);
        expect(cancelled.status, RideStatus.cancelled);
        expect(cancelled.cancelReason, 'series_ended');
        final s = await b.api.getSeries(series.id);
        expect(s.status, SeriesStatus.active);
        expect(s.endReason, 'working_from_home');
        final card = (await b.api.account()).series.firstWhere((c) => c.id == series.id);
        expect(card.chip, startsWith('Ends '));
        expect(card.lastRideLine, startsWith('Your last ride is '));

        final kept = await b.api.keepSeries(series.id);
        expect(kept.series.endsOn, isNull);
        expect([...kept.ridesRestored, ...kept.ridesOffered], containsAll(res.ridesCancelled));
        await expectLater(b.api.keepSeries(series.id), code('no_end_scheduled'));
      });

      test('an unknown ride as last ride: not_a_future_ride', () async {
        await expectLater(b.api.endSeries(series.id, lastRideId: b.unknownId), code(anyOf('not_a_future_ride', 'not_found')));
      });

      test('end now → ended; under Past; preview, end, keep and usual payment refused', () async {
        final res = await b.api.endSeries(series.id, now: true, reason: 'too_expensive');
        expect(res.ended, isTrue);
        expect((await b.api.getSeries(series.id)).status, SeriesStatus.ended);
        final a = await b.api.account();
        expect(a.series.where((c) => c.id == series.id), isEmpty);
        expect(a.past.firstWhere((c) => c.id == series.id).chip, startsWith('Ended '));
        await expectLater(b.api.endPreview(series.id), code('wrong_status'));
        await expectLater(b.api.endSeries(series.id, now: true), code('wrong_status'));
        await expectLater(b.api.keepSeries(series.id), code('already_ended'));
        await expectLater(b.api.setUsualPayment(series.id, PaymentMethod.cash), code('ended'));
      });

      test('sign out: the session is gone', () async {
        await b.api.signOut();
        expect(await b.api.restoreSession(), isNull);
      });
    });
  }
}

abstract class _Backend {
  RiderApi get api;
  Future<void> driversInterested(String seriesId);
  Future<void> closeRound();
  Future<DateTime> now();
  String get unknownId;
}

class _DemoBackend implements _Backend {
  _DemoBackend() {
    fake = FakeRiderApi(now: () => _now);
  }

  DateTime _now = DateTime.now();
  late final FakeRiderApi fake;

  @override
  RiderApi get api => fake;

  @override
  Future<void> driversInterested(String seriesId) async {}

  @override
  Future<void> closeRound() async {
    _now = _now.add(const Duration(minutes: 15));
    await fake.home();
  }

  @override
  Future<DateTime> now() async => _now;

  @override
  String get unknownId => 'ride_nope';
}

class _RealBackend implements _Backend {
  _RealBackend(this.url, this.sweepToken, this.driverPhones) : api = HttpRiderApi(baseUrl: url, store: MemorySessionStore());

  final String url;
  final String sweepToken;
  final List<String> driverPhones;

  @override
  final RiderApi api;

  @override
  String get unknownId => '00000000-0000-4000-8000-000000000000';

  Future<Map<String, dynamic>?> _post(String path, {Object? body, String? token}) async {
    final res = await http.post(
      Uri.parse('$url$path'),
      headers: {'content-type': 'application/json', if (token != null) 'authorization': 'Bearer $token'},
      body: jsonEncode(body ?? {}),
    );
    expect(res.statusCode, inInclusiveRange(200, 299), reason: '$path: ${res.body}');
    return res.body.isEmpty ? null : jsonDecode(res.body) as Map<String, dynamic>;
  }

  @override
  Future<void> driversInterested(String seriesId) async {
    for (final phone in driverPhones) {
      await _post('/v1/driver/auth/otp', body: {'phone': phone});
      final token = (await _post('/v1/driver/auth/verify', body: {'phone': phone, 'code': FakeRiderApi.demoOtp}))!['token'] as String;
      final res = await http.get(Uri.parse('$url/v1/offers'), headers: {'authorization': 'Bearer $token'});
      expect(res.statusCode, 200, reason: res.body);
      final offers = (jsonDecode(res.body) as Map<String, dynamic>)['offers'] as List;
      for (final o in offers.cast<Map<String, dynamic>>()) {
        if (o['series_id'] == seriesId) await _post('/v1/offers/${o['id']}/mark-interested', token: token);
      }
    }
  }

  @override
  Future<void> closeRound() async {
    await _post('/dev/clock/advance', body: {'minutes': 15});
    final res = await http.post(
      Uri.parse('$url/internal/sweep'),
      headers: {if (sweepToken.isNotEmpty) 'authorization': 'Bearer $sweepToken'},
    );
    expect(res.statusCode, 200, reason: 'sweep: ${res.body}');
  }

  @override
  Future<DateTime> now() async {
    final r = await _post('/dev/clock/advance', body: {'minutes': 0.01});
    return DateTime.parse(r!['now'] as String).toLocal();
  }
}
