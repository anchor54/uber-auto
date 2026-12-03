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

/// One script of R4 RiderApi reads (the ride fields is_cover, finding,
/// reason_line, regular_driver) against the demo backend and, when
/// RIDER_API_URL is set, the real backend (same setup as
/// r3_contract_test.dart). The driver's side ("Can't do this ride") is
/// played over the driver endpoints on the real backend and by the demo
/// backend's hook.
///
///   RIDER_API_URL=http://localhost:8080 flutter test --tags contract
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['RIDER_API_URL'] ?? '';
  final sweepToken = Platform.environment['SWEEP_TOKEN'] ?? '';
  final driverPhones = (Platform.environment['DRIVER_PHONES'] ?? '9000000201,9000000202,9000000203,9000000204').split(',');

  final backends = <String, _Backend Function()>{
    'demo backend': _DemoBackend.new,
    if (url.isNotEmpty) 'real backend ($url)': () => _RealBackend(url, sweepToken, driverPhones),
  };

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('R4 $name', () {
      late _Backend b;
      late Series series;
      final rnd = Random();
      final phone = '9${rnd.nextInt(900000000) + 100000000}';
      final morning = 360 + 5 * rnd.nextInt(24); // 6:00–7:55
      final day = 1 + rnd.nextInt(5);

      Future<List<Ride>> mine() async => [for (final r in await b.api.rides(days: 14)) if (r.seriesId == series.id) r];

      setUpAll(() async {
        b = make();
        await b.api.sendOtp(phone);
        await b.api.verifyOtp(phone, FakeRiderApi.demoOtp);
        Future<Place> place(String q, String id) async => (await b.api.searchPlaces(q)).firstWhere((p) => p.id == id);
        series = await b.api.createSeries(commuteRequest(
          pickup: await place('HSR', 'home'),
          drop: await place('Embassy', 'etv'),
          weekdays: {day},
          time: morning,
          returnTrip: false,
          rideType: RideType.auto,
        ));
        await b.driversInterested(series.id);
        await b.closeRound();
        series = await b.api.getSeries(series.id);
        expect(series.status, SeriesStatus.active, reason: 'a driver must be picked for the R4 script');
      });

      test('a regular ride: not a cover, not finding, no reason line', () async {
        final r = (await mine()).firstWhere((x) => x.status == RideStatus.assigned);
        expect(r.isCover, isFalse);
        expect(r.finding, isFalse);
        expect(r.reasonLine, isNull);
        expect(r.driver, isNotNull);
      });

      test('the driver can\'t make it: needs_driver, finding, the reason, the regular driver kept; a skip stops it', () async {
        final rides = (await mine()).where((x) => x.status == RideStatus.assigned).toList()
          ..sort((a, c) => c.pickupAt.compareTo(a.pickupAt));
        final r = rides.first; // the latest, well before any cutoff
        final driverId = r.driver!.id;
        await b.driverCantMakeIt(r);

        final now = await b.api.ride(r.id);
        expect(now.status, anyOf(RideStatus.needsDriver, RideStatus.assigned, RideStatus.failed),
            reason: 'needs_driver while the offer runs (a real backend with nobody else eligible fails it at once)');
        if (now.status == RideStatus.needsDriver) {
          expect(now.finding, isTrue);
          expect(now.driver, isNull);
          expect(now.reasonLine, contains("can't make this ride"));
        }
        if (now.status == RideStatus.failed) expect(now.failReason, 'no_driver');
        expect(now.regularDriver?.id, driverId);
        final next = (await b.api.nextRides()).where((x) => x.id == r.id);
        if (next.isNotEmpty) expect(next.single.finding, now.finding);

        if (now.status == RideStatus.needsDriver) {
          final skipped = (await b.api.skipRides([r.id])).single;
          expect(skipped.status, RideStatus.skipped);
          expect(skipped.finding, isFalse);
        }
      });
    });
  }
}

abstract class _Backend {
  RiderApi get api;
  Future<void> driversInterested(String seriesId);
  Future<void> closeRound();
  Future<void> driverCantMakeIt(Ride ride);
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
  Future<void> driverCantMakeIt(Ride ride) async => fake.driverCantMakeIt(ride.id);
}

class _RealBackend implements _Backend {
  _RealBackend(this.url, this.sweepToken, this.driverPhones) : api = HttpRiderApi(baseUrl: url, store: MemorySessionStore());

  final String url;
  final String sweepToken;
  final List<String> driverPhones;

  @override
  final RiderApi api;

  Future<http.Response> _raw(String path, {Object? body, String? token}) => http.post(
        Uri.parse('$url$path'),
        headers: {'content-type': 'application/json', if (token != null) 'authorization': 'Bearer $token'},
        body: jsonEncode(body ?? {}),
      );

  Future<Map<String, dynamic>?> _post(String path, {Object? body, String? token}) async {
    final res = await _raw(path, body: body, token: token);
    expect(res.statusCode, inInclusiveRange(200, 299), reason: '$path: ${res.body}');
    return res.body.isEmpty ? null : jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<String> _driverToken(String phone) async {
    await _post('/v1/driver/auth/otp', body: {'phone': phone});
    return (await _post('/v1/driver/auth/verify', body: {'phone': phone, 'code': FakeRiderApi.demoOtp}))!['token'] as String;
  }

  @override
  Future<void> driversInterested(String seriesId) async {
    for (final phone in driverPhones) {
      final token = await _driverToken(phone);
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

  /// The ride's driver gives it up ("Can't do this ride"); the other
  /// drivers get 403 and are skipped.
  @override
  Future<void> driverCantMakeIt(Ride ride) async {
    for (final phone in driverPhones) {
      final res = await _raw('/v1/driver/rides/${ride.id}/cant-make-it', body: {'reason': 'personal'}, token: await _driverToken(phone));
      if (res.statusCode == 200) return;
    }
    fail('no seeded driver could give up ${ride.id}');
  }
}
