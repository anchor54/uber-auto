@Tags(['contract'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/api.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

import '../helpers/series_fixtures.dart';

/// One script of R3 RiderApi calls (skip, undo, change one date, schedule,
/// pause, cancel pause) against the demo backend and, when RIDER_API_URL is
/// set, the real backend (same setup as rider_api_contract_test.dart). Both
/// must answer with the same shapes and the same error codes.
///
///   RIDER_API_URL=http://localhost:8080 flutter test --tags contract
///
/// The fit check depends on each backend's drivers, so a change that
/// doesn't fit is accepted either way: then the unconfirmed call must be
/// 409 needs_confirmation.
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
    group('R3 $name', () {
      late _Backend b;
      late Series series;
      final rnd = Random();
      final phone = '9${rnd.nextInt(900000000) + 100000000}';
      // An early-morning auto ride on one random weekday, so repeated runs
      // against one database don't clash with the drivers' earlier wins.
      final morning = 360 + 5 * rnd.nextInt(24); // 6:00–7:55
      final day = 1 + rnd.nextInt(5);

      Future<Ride> nextRide() async {
        final rides = await b.api.rides(days: 14);
        return rides.firstWhere((r) => r.seriesId == series.id && r.status == RideStatus.assigned);
      }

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
        expect(series.status, SeriesStatus.active, reason: 'a driver must be picked for the R3 script');
      });

      test('a new ride has no skip reason and is not rider_changed', () async {
        final r = await nextRide();
        expect(r.skipReason, isNull);
        expect(r.riderChanged, isFalse);
        expect(r.driver, isNotNull);
      });

      test('skip → skipped (rider, rider_changed, no driver); skipping again is wrong_status; undo', () async {
        final r = await nextRide();
        final skipped = (await b.api.skipRides([r.id])).single;
        expect(skipped.id, r.id);
        expect(skipped.status, RideStatus.skipped);
        expect(skipped.skipReason, SkipReason.rider);
        expect(skipped.riderChanged, isTrue);
        expect(skipped.driver, isNull);
        await expectLater(b.api.skipRides([r.id]), throwsA(_code('wrong_status')));

        final p = await b.api.unskipPreview(r.id);
        expect(p.rideId, r.id);
        expect(p.pickupAt, r.pickupAt);
        final back = await b.api.unskip(r.id, confirmDriverChange: true);
        expect(back.status, p.fits ? RideStatus.assigned : RideStatus.needsDriver);
        await expectLater(b.api.unskip(r.id), throwsA(_code('not_rider_skipped')));
      });

      test('schedule.month lists the ride on its date with its driver and can_change', () async {
        final r = await nextRide();
        final m = await b.api.schedule(series.id, DateTime(r.date.year, r.date.month));
        final d = m.day(r.date);
        expect(d, isNotNull, reason: 'the ride\'s date is in the month');
        final row = d!.rides.firstWhere((x) => x.id == r.id);
        expect(row.direction, RideDirection.outbound);
        expect(row.pickupAt, r.pickupAt);
        expect(row.status, r.status);
        expect(row.canChange, isTrue);
        expect(row.driver?.id, r.driver?.id);
      });

      test('change one date by 5 minutes: preview, then the change (confirming only if it must)', () async {
        final r = await nextRide();
        final to = morning + 5;
        final p = await b.api.changeTimePreview(r.id, time: to);
        expect(p.pickupTime, to);
        expect(p.pickupAt, r.pickupAt.add(const Duration(minutes: 5)));
        if (!p.fits) {
          expect(p.needsConfirmation, isTrue);
          await expectLater(b.api.changeTime(r.id, time: to), throwsA(_code('needs_confirmation')));
        }
        final moved = await b.api.changeTime(r.id, time: to, confirmDriverChange: !p.fits);
        expect(moved.pickupAt, r.pickupAt.add(const Duration(minutes: 5)));
        expect(moved.riderChanged, isTrue);
        expect(moved.status, p.fits ? RideStatus.assigned : RideStatus.needsDriver);
      });

      test('weekday preview: one result per weekday, nothing saved', () async {
        final list = await b.api.changeSlotsPreview(series.id, weekdays: {day}, time: morning + 10);
        expect(list.single.weekday, day);
        expect(list.single.pickupTime, morning + 10);
        expect(list.single.oldPickupTime, morning);
        expect((await b.api.getSeries(series.id)).slotFor(day, RideDirection.outbound)!.pickupTime, morning);
      });

      test('pause: bad_range over 90 days; a week paused; pause_exists; cancel restores', () async {
        final r = await nextRide();
        final from = r.date;
        await expectLater(
          b.api.pause(series.id, from: from, backOn: from.add(const Duration(days: 91))),
          throwsA(_code('bad_range')),
        );
        await expectLater(b.api.pause(series.id, from: from, backOn: from), throwsA(_code('bad_range')));

        final backOn = DateTime(from.year, from.month, from.day + 7);
        final res = await b.api.pause(series.id, from: from, backOn: backOn);
        expect(res.pause.from, from);
        expect(res.pause.backOn, backOn);
        expect(res.pause.status, PauseStatus.scheduled);
        expect(res.ridesSkipped, contains(r.id));
        final paused = await b.api.ride(r.id);
        expect(paused.status, RideStatus.skipped);
        expect(paused.skipReason, SkipReason.pause);
        expect((await b.api.getSeries(series.id)).pause?.backOn, backOn);
        await expectLater(b.api.unskip(r.id), throwsA(_code('not_rider_skipped')));
        await expectLater(
          b.api.pause(series.id, from: backOn, backOn: backOn.add(const Duration(days: 2))),
          throwsA(_code('pause_exists')),
        );

        await b.api.cancelPause(series.id);
        final back = await b.api.ride(r.id);
        expect(back.status, anyOf(RideStatus.assigned, RideStatus.needsDriver));
        expect((await b.api.getSeries(series.id)).pause, isNull);
        await expectLater(b.api.cancelPause(series.id), throwsA(_code('no_pause')));
        await expectLater(b.api.endPause(series.id), throwsA(_code('no_pause')));
      });

      test('an unknown ride is not_found (or forbidden)', () async {
        await expectLater(
          b.api.skipRides([b.unknownId]),
          throwsA(isA<ApiException>().having((e) => e.code, 'code', anyOf('not_found', 'forbidden'))),
        );
      });
    });
  }
}

Matcher _code(String c) => isA<ApiException>().having((e) => e.code, 'code', c);

abstract class _Backend {
  RiderApi get api;
  Future<void> driversInterested(String seriesId);
  Future<void> closeRound();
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
}
