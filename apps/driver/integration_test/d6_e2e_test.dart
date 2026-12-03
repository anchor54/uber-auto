import 'dart:convert';
import 'dart:math';

import 'package:driver/app.dart';
import 'package:driver/core/clock.dart';
import 'package:driver/core/http_api.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';

import '../test/helpers/d3_robot.dart' show TodayScreen, NavigateScreen;

/// D6 in real mode (spec "App-level integration tests": "the driver app
/// turns one-time rides on and receives the full-screen request; … the
/// driver app goes through Pickup, End ride and Received by UPI"). HLD: no
/// PIN. The driver app (Ravi, a live auto driver of the spec seed) on a
/// device or emulator against the Go backend; a fresh rider books an auto
/// now over the rider API from 14th Main, HSR Layout to Forum Mall; the
/// server clock moves with /dev/clock/advance. Skipped unless built with
/// API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true, spec seed
///   flutter test integration_test/d6_e2e_test.dart \
///     --dart-define=API_BASE_URL=http://10.0.2.2:8080
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const driverPhone = String.fromEnvironment('DRIVER_PHONE', defaultValue: '9000000201');
const otherDrivers = ['9000000202', '9000000203', '9000000204'];

const hsr = {'lat': 12.9121, 'lng': 77.6446, 'label': '14th Main, HSR Layout'};
const forum = {'lat': 12.9346, 'lng': 77.6113, 'label': 'Forum Mall'};

class ServerClock extends Clock {
  Duration offset = Duration.zero;
  @override
  DateTime now() => DateTime.now().add(offset);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final rnd = Random();

  Future<http.Response> send(String method, String path, {Object? body, String? token}) async {
    final req = http.Request(method, Uri.parse('$apiBaseUrl$path'))
      ..headers.addAll({'content-type': 'application/json', if (token != null) 'authorization': 'Bearer $token'});
    if (body != null) req.body = jsonEncode(body);
    return http.Response.fromStream(await req.send());
  }

  Future<Map<String, dynamic>?> call(String method, String path, {Object? body, String? token}) async {
    final res = await send(method, path, body: body, token: token);
    expect(res.statusCode, inInclusiveRange(200, 299), reason: '$method $path: ${res.body}');
    return res.body.isEmpty ? null : jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<String> token(String phone, {bool driver = true}) async {
    final p = driver ? '/v1/driver/auth' : '/v1/auth';
    await call('POST', '$p/otp', body: {'phone': phone});
    return (await call('POST', '$p/verify', body: {'phone': phone, 'code': '123456'}))!['token'] as String;
  }

  Future<DateTime> advance(double minutes) async =>
      DateTime.parse((await call('POST', '/dev/clock/advance', body: {'minutes': max(minutes, 0.01)}))!['now'] as String);

  Future<void> waitFor(WidgetTester tester, Finder f, {int seconds = 30}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsWidgets, reason: 'waited $seconds s for $f');
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await waitFor(tester, f);
    await tester.ensureVisible(f.first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(f.first);
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder key(String k) => find.byKey(Key(k));
  Finder byName(String n) => find.byWidgetPredicate((w) => w.runtimeType.toString() == n);

  testWidgets('D6 e2e: switch on → the full-screen request → I\'m interested → picked → Pickup → End ride → Received by UPI',
      (tester) async {
    final clock = ServerClock();
    // Other drivers off, so the pick is Ravi's.
    final ravi = (await tester.runAsync(() async {
      for (final p in otherDrivers) {
        await send('PUT', '/v1/driver/one-time-requests', token: await token(p), body: {'open': false});
      }
      final now = await advance(0.01);
      clock.offset = now.difference(DateTime.now());
      return token(driverPhone);
    }))!;

    final api = HttpDriverApi(baseUrl: apiBaseUrl, store: MemorySessionStore());
    await tester.pumpWidget(DriverApp(api: api, clock: clock, demoMode: false));
    await tester.enterText(key('welcome.phone'), driverPhone);
    await tap(tester, key('welcome.sendOtp'));
    await waitFor(tester, key('otp.code'));
    await tester.enterText(key('otp.code'), '123456');
    await waitFor(tester, find.byType(TodayScreen));

    // D6.0: the switch on Today; then a location near the pickup (the app's
    // own may be simulated elsewhere).
    final sw = find.descendant(of: byName('OneTimeSwitch'), matching: find.byType(Switch));
    await tap(tester, sw);
    await waitFor(tester, find.textContaining('Requests stop at'));
    await tester.runAsync(() => call('POST', '/v1/driver/location', token: ravi, body: {'lat': 12.8990, 'lng': 77.6389, 'accuracy': 10}));

    // A rider books an auto now.
    final rideId = (await tester.runAsync(() async {
      final rider = await token('9${rnd.nextInt(900000000) + 100000000}', driver: false);
      final booked = await call('POST', '/v1/one-time-rides',
          token: rider, body: {'pickup': hsr, 'drop': forum, 'when': 'now', 'ride_type': 'auto', 'payment_method': 'upi'});
      return ((booked!['ride'] as Map<String, dynamic>)['id'] as String, rider);
    }))!;

    await waitFor(tester, byName('OneTimeRequestCard'), seconds: 30);
    expect(find.textContaining('One-time ride · now'), findsWidgets);
    expect(find.textContaining('You keep all of it'), findsWidgets);
    await tap(tester, key('im_interested'));
    await waitFor(tester, find.textContaining('Interested · waiting'));

    await tester.runAsync(() async {
      await advance(0.6);
      await call('GET', '/v1/rides/${rideId.$1}', token: rideId.$2); // the pick runs on read
    });
    await waitFor(tester, find.byType(NavigateScreen), seconds: 30);
    expect(find.textContaining('PIN'), findsNothing);

    await tap(tester, key('ive_arrived'));
    await tap(tester, key('start_ride'));
    await tester.runAsync(() => advance(20));
    clock.offset += const Duration(minutes: 20);
    await tap(tester, key('end_ride'));
    await waitFor(tester, byName('OneTimeSummaryScreen'));
    await tap(tester, key('received_by_upi'));
    await waitFor(tester, find.textContaining('One-time rides today'));

    await tester.runAsync(() async {
      final ride = await call('GET', '/v1/rides/${rideId.$1}', token: ravi);
      expect(ride!['status'], 'completed');
      expect(ride['driver_paid_mark'], 'upi');
      await send('PUT', '/v1/driver/one-time-requests', token: ravi, body: {'open': false});
    });
  }, skip: apiBaseUrl.isEmpty);
}
