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
import '../test/helpers/r5_robot.dart' show R5Robot, R3Robot;
import '../test/helpers/series_fixtures.dart';

/// R5 in real mode (spec "App-level integration test"): open Account, open
/// the series sheet, End commute, pick a later ride as the last ride, end;
/// Home shows "Ends {date}"; tap Keep my commute; the chip goes away. Then a
/// ride is completed by the driver over the driver API, and the rider marks
/// it paid in Ride history. Skipped unless built with API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true
///   flutter test integration_test/r5_e2e_test.dart \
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

  Future<Map<String, dynamic>?> call(String method, String path, {Object? body, String? token}) async {
    final req = http.Request(method, Uri.parse('$apiBaseUrl$path'))
      ..headers.addAll({'content-type': 'application/json', if (token != null) 'authorization': 'Bearer $token'});
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await req.send());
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

  /// A fresh rider with an active auto commute on two weekdays from tomorrow
  /// (IST), out and back.
  Future<(HttpRiderApi, Series)> activeSeries() async {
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
      weekdays: {tomorrow.weekday, tomorrow.add(const Duration(days: 2)).weekday},
      time: 600 + 5 * rnd.nextInt(24), // 10:00–11:55
      returnTime: 1200 + 5 * rnd.nextInt(24), // 20:00–21:55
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
    final s = await api.getSeries(series.id);
    expect(s.status, SeriesStatus.active);
    return (api, s);
  }

  Future<void> waitFor(WidgetTester tester, Finder f, {int seconds = 30}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsWidgets, reason: 'waited $seconds s for $f');
  }

  Future<void> waitGone(WidgetTester tester, Finder f, {int seconds = 30}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsNothing);
  }

  Future<void> tapIn(WidgetTester tester, Finder f) async {
    await waitFor(tester, f);
    await tester.ensureVisible(f.first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(f.first);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  testWidgets('R5 e2e: end after a later ride → "Ends …" on Home → Keep my commute; mark a ride paid in history', (tester) async {
    final clock = ServerClock();
    final (api, series) = (await tester.runAsync(activeSeries))!;
    final preview = (await tester.runAsync(() => api.endPreview(series.id)))!;
    expect(preview.lastRideChoices.length, greaterThanOrEqualTo(2));
    final last = preview.lastRideChoices[1];
    final ist = last.pickupAt.toUtc().add(const Duration(hours: 5, minutes: 30));
    final lastDay = DateTime(ist.year, ist.month, ist.day);
    final lastMinutes = ist.hour * 60 + ist.minute;

    final now = (await tester.runAsync(() => advance(0.01)))!;
    clock.offset = now.difference(DateTime.now());
    await tester.pumpWidget(RiderApp(api: api, clock: clock, demoMode: false));
    final robot = R1Robot(tester);
    await waitFor(tester, robot.key('tab.account'));

    // Account → the series sheet → End commute → the second choice → End after …
    await robot.tap('tab.account');
    await waitFor(tester, R5Robot.account);
    await tapIn(tester, find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Active')));
    await tapIn(tester, robot.key('end_commute'));
    await waitFor(tester, R5Robot.endScreen);
    await tapIn(tester, R5Robot.choice(lastDay, lastMinutes));
    await tapIn(tester, R3Robot.buttonStarting('End after'));
    final dialog = find.byWidgetPredicate((w) => w is AlertDialog || w is Dialog);
    if (dialog.evaluate().isNotEmpty) {
      await tapIn(tester, find.descendant(of: dialog.first, matching: find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith('End'))).last);
    }
    await waitGone(tester, R5Robot.endScreen);
    final ended = (await tester.runAsync(() => api.getSeries(series.id)))!;
    expect(ended.endsOn, lastDay);

    // Home shows "Ends {date}"; Keep my commute; the chip goes away.
    final chip = R5Robot.text('Ends ${dayLabel(lastDay)}');
    if (robot.key('back').evaluate().isNotEmpty && R5Robot.account.evaluate().isEmpty) await robot.tap('back');
    await robot.tap('tab.home');
    await waitFor(tester, chip);
    await tapIn(tester, robot.key('keep_my_commute'));
    await waitGone(tester, chip);
    expect((await tester.runAsync(() => api.getSeries(series.id)))!.endsOn, isNull);

    // The driver plays the first ride; the rider marks it paid in Ride history.
    final ride = (await tester.runAsync(() async => (await api.rides(days: 14)).firstWhere((r) => r.seriesId == series.id)))!;
    await tester.runAsync(() async {
      final at = await advance(0.01);
      await advance(ride.pickupAt.difference(at).inSeconds / 60 - 20);
      final t = await driverToken(ride.driver!.phone!);
      for (final step in const ['on-my-way', 'arrived', 'start', 'end']) {
        await call('POST', '/v1/driver/rides/${ride.id}/$step', token: t, body: {});
      }
    });
    final later = (await tester.runAsync(() => advance(30)))!;
    clock.offset = later.difference(DateTime.now());

    await robot.tap('tab.account');
    await waitFor(tester, R5Robot.account);
    await tapIn(tester, robot.key('view'));
    await waitFor(tester, R5Robot.history);
    await waitFor(tester, R5Robot.text('Not marked'));
    await tapIn(tester, robot.key('mark_paid'));
    await tapIn(tester, robot.key('paid_by_upi'));
    await waitFor(tester, find.descendant(of: R5Robot.history.first, matching: R5Robot.text('UPI')));
    expect((await tester.runAsync(() => api.ride(ride.id)))!.riderPaidMark, PaymentMethod.upi);
    await tester.pumpWidget(const SizedBox());
  }, skip: apiBaseUrl.isEmpty);
}

String dayLabel(DateTime d) =>
    '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1]} ${d.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]}';
