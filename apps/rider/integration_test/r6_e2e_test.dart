import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:rider/app.dart';
import 'package:rider/core/clock.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/session_store.dart';
import 'package:rider/ui/widgets.dart' show PrimaryButton;

/// R6 in real mode (spec "App-level integration tests": "the rider app books
/// an auto now, sees 'Finding your auto', then 'Imran is 6 min away' …; the
/// driver app goes through Pickup, End ride and Received by UPI; the rider
/// app shows the pay-and-rate screen and the 'make it weekly' card. A second
/// run with no driver interested shows 'No auto available right now' and Try
/// again."). HLD: no PIN. The rider app on an emulator against the Go
/// backend; the test plays the drivers over the driver API (switch on with a
/// location near 14th Main, HSR Layout; interest; the ride actions) and moves
/// the server clock with /dev/clock/advance. Skipped unless built with
/// API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true, spec seed
///   flutter test integration_test/r6_e2e_test.dart \
///     --dart-define=API_BASE_URL=http://10.0.2.2:8080 [--dart-define=SWEEP_TOKEN=…]
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const sweepToken = String.fromEnvironment('SWEEP_TOKEN');
const driverPhones = ['9000000201', '9000000202', '9000000203', '9000000204'];

/// Near 14th Main, HSR Layout (the seed's Imran: 1.4 km south).
const nearLat = 12.8990;
const nearLng = 77.6389;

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

  Future<String> driverToken(String phone) async {
    await call('POST', '/v1/driver/auth/otp', body: {'phone': phone});
    return (await call('POST', '/v1/driver/auth/verify', body: {'phone': phone, 'code': '123456'}))!['token'] as String;
  }

  Future<DateTime> advance(double minutes) async =>
      DateTime.parse((await call('POST', '/dev/clock/advance', body: {'minutes': max(minutes, 0.01)}))!['now'] as String);

  /// Every seeded driver who can: one-time rides on, a fresh location near
  /// the pickup. Returns their tokens by phone.
  Future<Map<String, String>> driversOn() async {
    final tokens = <String, String>{};
    for (final p in driverPhones) {
      final t = await driverToken(p);
      final res = await send('PUT', '/v1/driver/one-time-requests', token: t, body: {'open': true, 'lat': nearLat, 'lng': nearLng});
      if (res.statusCode != 200) continue; // not eligible (not live / other type)
      await send('POST', '/v1/driver/location', token: t, body: {'lat': nearLat, 'lng': nearLng, 'accuracy': 10});
      tokens[p] = t;
    }
    expect(tokens, isNotEmpty, reason: 'at least one seeded auto driver can take one-time rides');
    return tokens;
  }

  /// Interested in the open offer for [rideId], for each of [tokens].
  Future<void> interested(Iterable<String> tokens, String rideId) async {
    for (final t in tokens) {
      final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
      for (final o in offers.where((o) => o['ride_id'] == rideId)) {
        await send('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
      }
    }
  }

  Future<(HttpRiderApi, ServerClock)> rider() async {
    final api = HttpRiderApi(baseUrl: apiBaseUrl, store: MemorySessionStore());
    final phone = '9${rnd.nextInt(900000000) + 100000000}';
    await api.sendOtp(phone);
    await api.verifyOtp(phone, '123456');
    final clock = ServerClock();
    final now = await advance(0.01);
    clock.offset = now.difference(DateTime.now());
    return (api, clock);
  }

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

  /// Home → R6.1 → Forum Mall → R6.2 → Auto → Book: "Finding your auto".
  Future<String> bookAutoNow(WidgetTester tester, HttpRiderApi api) async {
    await tap(tester, key('home.whereTo'));
    await tap(tester, find.text('Drop-off'));
    await waitFor(tester, key('place.query'));
    await tester.enterText(key('place.query'), 'Forum');
    await tap(tester, key('place.forum'));
    await tap(tester, key('see_ride_options'));
    await waitFor(tester, find.text('Choose a ride'));
    final autoRow = key('rideType.auto').evaluate().isNotEmpty ? key('rideType.auto') : find.text('Auto');
    await tap(tester, autoRow);
    await tap(tester, find.byWidgetPredicate((w) => w is PrimaryButton && w.label.startsWith('Book Auto')));
    await waitFor(tester, find.textContaining('Finding your auto'));
    final rides = (await tester.runAsync(api.nextRides))!;
    return rides.lastWhere((r) => r.seriesId == null).id;
  }

  testWidgets('R6 e2e: book an auto now → "Finding your auto" → "{driver} is {n} min away" → ride → pay and rate, make it weekly',
      (tester) async {
    final (api, clock) = (await tester.runAsync(rider))!;
    final tokens = (await tester.runAsync(driversOn))!;
    await tester.pumpWidget(RiderApp(api: api, clock: clock, demoMode: false));
    final rideId = await bookAutoNow(tester, api);

    await tester.runAsync(() async {
      await interested(tokens.values, rideId);
      await advance(0.6); // past the 30-second window: the app's next ride.get runs the pick
    });
    await waitFor(tester, find.textContaining(RegExp(r' is \d+ min away')), seconds: 20);
    expect(find.textContaining('One-time ride · driver found'), findsWidgets);
    expect(find.textContaining('PIN'), findsNothing);

    // The picked driver: I've arrived, Start ride (no PIN), End ride, Received by UPI.
    await tester.runAsync(() async {
      final ride = await api.ride(rideId);
      final t = tokens[ride.driver!.phone!] ?? tokens.values.first;
      await call('POST', '/v1/driver/rides/$rideId/arrived', token: t);
      await call('POST', '/v1/driver/rides/$rideId/start', token: t, body: {});
      await advance(20);
      await call('POST', '/v1/driver/rides/$rideId/end', token: t);
      await call('POST', '/v1/driver/rides/$rideId/payment', token: t, body: {'mark': 'upi'});
    });
    await waitFor(tester, find.textContaining("You've arrived"), seconds: 40);
    await waitFor(tester, find.textContaining('Take this ride often?'));
    await tap(tester, key('paid_by_upi'));
    await tap(tester, key('star_5'));
    await tap(tester, key('done'));
    await waitFor(tester, key('home.whereTo'));
  }, skip: apiBaseUrl.isEmpty);

  testWidgets('R6 e2e: nobody interested → "No auto available right now" → Try again searches again', (tester) async {
    final (api, clock) = (await tester.runAsync(rider))!;
    await tester.runAsync(driversOn);
    await tester.pumpWidget(RiderApp(api: api, clock: clock, demoMode: false));
    final rideId = await bookAutoNow(tester, api);

    for (var round = 0; round < 3; round++) {
      await tester.runAsync(() async {
        await advance(0.6);
        await api.ride(rideId); // runs the close on read
      });
      await tester.pump(const Duration(seconds: 4));
    }
    await waitFor(tester, find.textContaining('No auto available right now'), seconds: 20);
    await tap(tester, key('try_again'));
    await waitFor(tester, find.textContaining('Finding your auto'));
    await tester.runAsync(() async {
      final rides = await api.nextRides();
      final again = rides.lastWhere((r) => r.seriesId == null);
      expect(again.id, isNot(rideId));
      await api.cancelRide(again.id);
    });
  }, skip: apiBaseUrl.isEmpty);
}
