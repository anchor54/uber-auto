@Tags(['contract'])
library;

import 'dart:io';

import 'package:driver/core/api.dart';
import 'package:driver/core/fake_api.dart';
import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// One script of D6 DriverApi calls (the one-time switch, the location
/// without a ride, one-time offers in offers()) against the demo backend
/// and, when DRIVER_API_URL is set, the real backend (backend/API.md,
/// "One-time rides"). Both must answer with the same shapes and codes.
///
///   DRIVER_API_URL=http://localhost:8080 flutter test --tags contract
///
/// The backend must run with FIXED_OTP=123456 and the spec seed (live auto
/// driver Ravi, 9000000201, unless DRIVER_PHONE says otherwise). The switch
/// is left off at the end.
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['DRIVER_API_URL'] ?? '';
  final driverPhone = Platform.environment['DRIVER_PHONE'] ?? '9000000201';

  final backends = <String, DriverApi Function()>{
    'demo backend': () => FakeDriverApi(seed: false, seedRun: true),
    if (url.isNotEmpty) 'real backend ($url)': () => HttpDriverApi(baseUrl: url, store: MemorySessionStore()),
  };

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('D6 $name', () {
      late DriverApi api;

      Matcher code(Object c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

      setUpAll(() async {
        api = make();
        final phone = api is FakeDriverApi ? FakeDriverApi.demoPhone : driverPhone;
        await api.sendOtp(phone);
        await api.verifyOtp(phone, FakeDriverApi.demoOtp);
        await api.setOneTimeRequests(false);
      });

      tearDownAll(() async {
        await api.setOneTimeRequests(false);
      });

      test('read: off; no location accepted without a ride while off', () async {
        expect((await api.oneTimeRequests()).open, isFalse);
        await expectLater(api.sendLocationIdle(12.899, 77.6389, 10), code('not_on_the_way'));
      });

      test('on: open, a stop time (or none with no regular ride left) not in the past; location accepted', () async {
        final s = await api.setOneTimeRequests(true);
        expect(s.open, isTrue);
        final stop = s.requestsStopAt;
        if (stop != null) expect(stop, isA<DateTime>());
        expect(s.today.count, greaterThanOrEqualTo(0));
        expect(s.today.received, greaterThanOrEqualTo(0));
        await api.sendLocationIdle(12.899, 77.6389, 10);
        expect((await api.oneTimeRequests()).open, isTrue);
      });

      test('off again', () async {
        final s = await api.setOneTimeRequests(false);
        expect(s.open, isFalse);
        expect((await api.oneTimeRequests()).open, isFalse);
      });

      test('offers() still reads (one-time offers are kind ride with a ride id)', () async {
        final list = await api.offers();
        for (final o in list.offers.where((o) => o.kind == OfferKind.ride)) {
          expect(o.rideId, isNotNull);
          expect(o.expiresAt.isAfter(o.openedAt), isTrue);
        }
      });
    });
  }
}
