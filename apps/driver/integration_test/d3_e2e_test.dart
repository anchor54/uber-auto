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

import '../test/helpers/d3_robot.dart' show RideCompleteScreen, CantDoRideScreen, TodayScreen, NavigateScreen, isTappable;

/// D3 in real mode (spec "App-level integration tests" 1 and 3, HLD: no
/// PIN): the driver app on a device or emulator against the Go backend. A
/// fresh rider (over the rider API) gets a regular auto ride for tomorrow;
/// the seeded auto drivers all say they're interested and the pick gives it
/// to one of them, whose phone the app signs in with. The server clock is
/// moved with /dev/clock/advance and the app's clock follows it.
///   1. Today shows the ride; On my way is disabled until 60 minutes before
///      pickup, then works; I've arrived → Start ride → End ride → Received by UPI.
///   3. ⋯ → Can't do this ride → Give up this ride removes the ride from Today.
/// Skipped unless built with API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true, spec seed
///   flutter test integration_test/d3_e2e_test.dart \
///     --dart-define=API_BASE_URL=http://10.0.2.2:8080 [--dart-define=SWEEP_TOKEN=…]
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const sweepToken = String.fromEnvironment('SWEEP_TOKEN');
const driverPhones = ['9000000201', '9000000202', '9000000203', '9000000204'];

/// The device clock moved by however far the server's dev clock is ahead.
class ServerClock extends Clock {
  Duration offset = Duration.zero;
  @override
  DateTime now() => DateTime.now().add(offset);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final rnd = Random();

  Future<Map<String, dynamic>?> call(String method, String path, {Object? body, String? token}) async {
    final req = http.Request(method, Uri.parse('$apiBaseUrl$path'))
      ..headers.addAll({'content-type': 'application/json', if (token != null) 'authorization': 'Bearer $token'});
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await req.send());
    expect(res.statusCode, inInclusiveRange(200, 299), reason: '$method $path: ${res.body}');
    return res.body.isEmpty ? null : jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<String> token(String path, String phone) async {
    await call('POST', '$path/otp', body: {'phone': phone});
    return (await call('POST', '$path/verify', body: {'phone': phone, 'code': '123456'}))!['token'] as String;
  }

  Future<DateTime> advance(double minutes) async {
    var left = minutes;
    late DateTime now;
    do {
      final step = min(left, 1440.0);
      now = DateTime.parse((await call('POST', '/dev/clock/advance', body: {'minutes': max(step, 0.01)}))!['now'] as String);
      left -= step;
    } while (left > 0);
    return now;
  }

  Future<void> sweep() async {
    final res = await http.post(Uri.parse('$apiBaseUrl/internal/sweep'),
        headers: {if (sweepToken.isNotEmpty) 'authorization': 'Bearer $sweepToken'});
    expect(res.statusCode, 200, reason: res.body);
  }

  /// A fresh rider's one-day-a-week auto commute whose first ride is
  /// tomorrow (server time, IST) at [minute] after midnight; returns the
  /// ride as its driver sees it and that driver's phone.
  Future<(Map<String, dynamic>, String)> rideForTomorrow(int minute) async {
    final now = await advance(0.01);
    final tomorrow = now.toUtc().add(const Duration(hours: 5, minutes: 30)).add(const Duration(days: 1));
    final rider = await token('/v1/auth', '9${rnd.nextInt(900000000) + 100000000}');
    final hh = (minute ~/ 60).toString().padLeft(2, '0');
    final mm = (minute % 60).toString().padLeft(2, '0');
    final series = (await call('POST', '/v1/series', token: rider, body: {
      'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
      'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
      'slots': [
        {'weekday': tomorrow.weekday, 'direction': 'outbound', 'timing': 'pickup_at', 'time': '$hh:$mm'},
      ],
      'ride_type': 'auto',
      'preferences': <String>[],
      'usual_payment': 'upi',
    }))!;
    for (final p in driverPhones) {
      final t = await token('/v1/driver/auth', p);
      final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
      for (final o in offers.where((o) => o['series_id'] == series['id'])) {
        await call('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
      }
    }
    await advance(15);
    await sweep();
    final rides = ((await call('GET', '/v1/rides/next', token: rider))!['rides'] as List).cast<Map<String, dynamic>>();
    final ride = rides.firstWhere((r) => r['series_id'] == series['id']);
    expect(ride['status'], 'assigned');
    return (ride, (ride['driver'] as Map<String, dynamic>)['phone'] as String);
  }

  Future<_Robot> launch(WidgetTester tester, ServerClock clock) async {
    final api = HttpDriverApi(baseUrl: apiBaseUrl, store: MemorySessionStore());
    await tester.pumpWidget(DriverApp(api: api, clock: clock, demoMode: false));
    final r = _Robot(tester, api);
    await r.settle(20);
    return r;
  }

  Future<void> waitFor(WidgetTester tester, Finder f, {int seconds = 20}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsWidgets, reason: 'waited $seconds s');
  }

  testWidgets('D3 e2e 1: On my way opens 60 minutes before; arrived → start (no PIN) → end → Received by UPI', (tester) async {
    final clock = ServerClock();
    late Map<String, dynamic> ride;
    late String phone;
    await tester.runAsync(() async {
      (ride, phone) = await rideForTomorrow(360 + 5 * rnd.nextInt(60));
      // To 61 minutes before pickup: the same local day, On my way still shut.
      final now = await advance(0.01);
      final pickupAt = DateTime.parse(ride['pickup_at'] as String);
      final mins = pickupAt.difference(now).inSeconds / 60 - 61;
      final at = mins > 0 ? await advance(mins) : now;
      clock.offset = at.difference(DateTime.now());
    });

    final r = await launch(tester, clock);
    await r.signIn(phone);
    await r.openToday();
    await waitFor(tester, r.key('on_my_way'));
    expect(r.tappable('on_my_way'), isFalse);
    expect(find.textContaining('Opens at '), findsOneWidget);

    await tester.runAsync(() async {
      final at = await advance(1.1);
      clock.offset = at.difference(DateTime.now());
    });
    await r.openToday();
    await waitFor(tester, r.key('on_my_way'));
    expect(r.tappable('on_my_way'), isTrue);
    await r.tap('on_my_way');
    if (find.byType(NavigateScreen).evaluate().isEmpty) await r.tap('start_navigation');
    await waitFor(tester, find.byType(NavigateScreen));

    await r.tap('ive_arrived');
    await waitFor(tester, r.key('start_ride'));
    expect(find.textContaining('PIN'), findsNothing);
    await r.tap('start_ride');
    await waitFor(tester, r.key('end_ride'));
    await r.tap('end_ride');
    await waitFor(tester, find.byType(RideCompleteScreen));
    await r.tap('received_by_upi');

    final run = (await tester.runAsync(() => r.api.run(days: 2)))!;
    final done = run.rides.firstWhere((x) => x.id == ride['id']);
    expect(done.driverPaidMark?.name, 'upi');
    expect(done.completedAt, isNotNull);
    expect(done.pickedUpAt, isNotNull);
  }, skip: apiBaseUrl.isEmpty);

  testWidgets('D3 e2e 3: ⋯ → Can\'t do this ride → Give up this ride removes it from Today', (tester) async {
    final clock = ServerClock();
    late Map<String, dynamic> ride;
    late String phone;
    await tester.runAsync(() async {
      (ride, phone) = await rideForTomorrow(660 + 5 * rnd.nextInt(24)); // 11:00–12:55
      // To 3 hours before pickup, the same local day.
      final now = await advance(0.01);
      final pickupAt = DateTime.parse(ride['pickup_at'] as String);
      final mins = pickupAt.difference(now).inSeconds / 60 - 180;
      final at = mins > 0 ? await advance(mins) : now;
      clock.offset = at.difference(DateTime.now());
    });

    final r = await launch(tester, clock);
    await r.signIn(phone);
    await r.openToday();
    final more = r.key('more.${ride['id']}');
    await waitFor(tester, more);
    await r.tap('more.${ride['id']}');
    await r.tapText("Can't do this ride");
    await waitFor(tester, find.byType(CantDoRideScreen));
    await r.tapText('Vehicle problem');
    await r.tap('give_up_this_ride');
    await r.openToday();
    await r.settle(20);
    expect(more, findsNothing);

    final run = (await tester.runAsync(() => r.api.run(days: 2)))!;
    expect(run.rides.where((x) => x.id == ride['id']), isEmpty);
  }, skip: apiBaseUrl.isEmpty);
}

/// Taps and types with bounded settles, for the app in real mode.
class _Robot {
  _Robot(this.tester, this.api);
  final WidgetTester tester;
  final HttpDriverApi api;

  Finder key(String k) => find.byKey(Key(k));

  Future<void> settle([int frames = 10]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  bool tappable(String k) => isTappable(tester, key(k));

  Future<void> tap(String k) => tapFinder(key(k));

  Future<void> tapText(String text) => tapFinder(find.text(text).last);

  Future<void> tapFinder(Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.ensureVisible(f);
    await settle(3);
    await tester.tap(f);
    await settle(10);
  }

  Future<void> type(String k, String text) async {
    for (var i = 0; i < 100 && key(k).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.enterText(key(k), text);
    await settle(3);
  }

  Future<void> signIn(String phone) async {
    await type('welcome.phone', phone);
    await tap('welcome.sendOtp');
    await type('otp.code', '123456');
    await settle(20);
  }

  Future<void> openToday() async {
    if (find.byType(TodayScreen).evaluate().isNotEmpty) await tap('tab.requests');
    await tap('tab.today');
    await settle(20);
  }
}
