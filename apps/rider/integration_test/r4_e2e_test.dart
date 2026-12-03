import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:rider/app.dart';
import 'package:rider/core/clock.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

import '../test/helpers/r1_robot.dart';
import '../test/helpers/r2_robot.dart' show NextRideCard;
import '../test/helpers/series_fixtures.dart';

/// R4 in real mode (spec "App-level integration tests": "the rider app shows
/// 'Finding another driver' and then the 'Suresh will drive you' screen; with
/// nobody interested, the rider app shows 'No driver found'"). The rider app
/// on an emulator against the Go backend; the test plays the drivers over the
/// driver API and moves the server clock with /dev/clock/advance.
/// Skipped unless built with API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true, spec seed
///   flutter test integration_test/r4_e2e_test.dart \
///     --dart-define=API_BASE_URL=http://10.0.2.2:8080 [--dart-define=SWEEP_TOKEN=…]
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const sweepToken = String.fromEnvironment('SWEEP_TOKEN');
const driverPhones = ['9000000201', '9000000202', '9000000203', '9000000204'];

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

  Future<void> sweep() async {
    final res = await http.post(Uri.parse('$apiBaseUrl/internal/sweep'),
        headers: {if (sweepToken.isNotEmpty) 'authorization': 'Bearer $sweepToken'});
    expect(res.statusCode, 200, reason: res.body);
  }

  Future<DateTime> advance(double minutes) async =>
      DateTime.parse((await call('POST', '/dev/clock/advance', body: {'minutes': max(minutes, 0.01)}))!['now'] as String);

  /// A fresh rider's one-ride-a-week auto commute for tomorrow (IST) with a
  /// picked driver; then that driver gives the ride up. Returns the rider API,
  /// the ride and the previous driver's phone.
  Future<(HttpRiderApi, Ride, String)> givenUp() async {
    final api = HttpRiderApi(baseUrl: apiBaseUrl, store: MemorySessionStore());
    final now = await advance(0.01);
    final tomorrow = now.toUtc().add(const Duration(hours: 5, minutes: 30)).add(const Duration(days: 1));
    final phone = '9${rnd.nextInt(900000000) + 100000000}';
    await api.sendOtp(phone);
    await api.verifyOtp(phone, '123456');
    Future<Place> place(String q, String id) async => (await api.searchPlaces(q)).firstWhere((p) => p.id == id);
    final series = await api.createSeries(commuteRequest(
      pickup: await place('HSR', 'home'),
      drop: await place('Embassy', 'etv'),
      weekdays: {tomorrow.weekday},
      time: 600 + 5 * rnd.nextInt(48), // 10:00–13:55
      returnTrip: false,
      rideType: RideType.auto,
    ));
    for (final p in driverPhones) {
      final t = await driverToken(p);
      final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
      for (final o in offers.where((o) => o['series_id'] == series.id)) {
        await call('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
      }
    }
    await advance(15);
    await sweep();
    final ride = (await api.nextRides()).firstWhere((r) => r.seriesId == series.id);
    final previous = ride.driver!.phone!;
    await call('POST', '/v1/driver/rides/${ride.id}/cant-make-it', token: await driverToken(previous), body: {'reason': 'personal'});
    return (api, ride, previous);
  }

  Future<void> runPick({required String rideId, required List<String> interested}) async {
    for (final p in interested) {
      final t = await driverToken(p);
      final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
      for (final o in offers.where((o) => o['ride_id'] == rideId)) {
        await send('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
      }
    }
    await advance(5.2);
    await sweep();
  }

  Future<R1Robot> launch(WidgetTester tester, HttpRiderApi api, ServerClock clock) async {
    final now = (await tester.runAsync(() => advance(0.01)))!;
    clock.offset = now.difference(DateTime.now());
    await tester.pumpWidget(RiderApp(api: api, clock: clock, demoMode: false));
    return R1Robot(tester);
  }

  Future<void> waitFor(WidgetTester tester, Finder f, {int seconds = 30}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsWidgets, reason: 'waited $seconds s');
  }

  Future<void> reopenHome(WidgetTester tester, R1Robot robot) async {
    await robot.tap('tab.schedule');
    await robot.tap('tab.home');
    await waitFor(tester, find.byType(NextRideCard));
  }

  testWidgets('R4 e2e: the driver gives up → "Finding another driver" → a cover is picked → "… will drive you"', (tester) async {
    final clock = ServerClock();
    final (api, ride, previous) = (await tester.runAsync(givenUp))!;
    final robot = await launch(tester, api, clock);
    await waitFor(tester, find.text('Finding another driver'));
    await waitFor(tester, find.textContaining("can't make this ride"));

    late Ride covered;
    await tester.runAsync(() async {
      await runPick(rideId: ride.id, interested: [for (final p in driverPhones) if (p != previous) p]);
      covered = await api.ride(ride.id);
    });
    expect(covered.status, RideStatus.assigned, reason: 'one of the other seeded drivers fits');
    expect(covered.isCover, isTrue);
    final cover = covered.driver!.firstName;

    await reopenHome(tester, robot);
    await waitFor(tester, find.textContaining(cover));
    expect(find.text('Finding another driver'), findsNothing);
    if (find.byKey(const Key('details')).evaluate().isNotEmpty) {
      await robot.tap('details');
    } else {
      await robot.tapFinder(find.textContaining(cover).first);
    }
    await waitFor(tester, find.textContaining('$cover will drive you'));
    await waitFor(tester, find.textContaining('Same fare, paid to $cover'));
  }, skip: apiBaseUrl.isEmpty);

  testWidgets('R4 e2e: nobody interested for three rounds → "No driver found", make your own way', (tester) async {
    final clock = ServerClock();
    final (api, ride, _) = (await tester.runAsync(givenUp))!;
    final robot = await launch(tester, api, clock);
    await waitFor(tester, find.text('Finding another driver'));

    late Ride failed;
    await tester.runAsync(() async {
      for (var round = 0; round < 3; round++) {
        await runPick(rideId: ride.id, interested: const []);
      }
      failed = await api.ride(ride.id);
    });
    expect(failed.status, RideStatus.failed);
    expect(failed.failReason, 'no_driver');

    final now = (await tester.runAsync(() => advance(0.01)))!;
    clock.offset = now.difference(DateTime.now());
    await reopenHome(tester, robot);
    await waitFor(tester, find.text('No driver found'));
    await waitFor(tester, find.textContaining('Please make your own way.'));
  }, skip: apiBaseUrl.isEmpty);
}
