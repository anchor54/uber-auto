import 'dart:convert';
import 'dart:math';

import 'package:driver/app.dart';
import 'package:driver/core/clock.dart';
import 'package:driver/core/http_api.dart';
import 'package:driver/core/session_store.dart';
import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';

import '../test/helpers/d3_robot.dart' show TodayScreen;

/// D4 in real mode (spec "App-level integration tests": "the driver app
/// takes a day off and watches the cover status change from 'Finding cover'
/// to 'Suresh M.'"). A fresh rider gets a regular auto ride for tomorrow; the
/// seeded auto drivers are interested and the pick gives it to one of them,
/// whose phone the app signs in with. In the app that driver takes tomorrow
/// off; the other drivers say they're interested in the one-ride offer; the
/// server clock moves 5 minutes and the sweep picks a cover, whose name shows
/// on Time off. Skipped unless built with API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true, spec seed
///   flutter test integration_test/d4_e2e_test.dart \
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

  Future<String> token(String path, String phone) async {
    await call('POST', '$path/otp', body: {'phone': phone});
    return (await call('POST', '$path/verify', body: {'phone': phone, 'code': '123456'}))!['token'] as String;
  }

  Future<DateTime> advance(double minutes) async =>
      DateTime.parse((await call('POST', '/dev/clock/advance', body: {'minutes': max(minutes, 0.01)}))!['now'] as String);

  Future<void> sweep() async {
    final res = await http.post(Uri.parse('$apiBaseUrl/internal/sweep'),
        headers: {if (sweepToken.isNotEmpty) 'authorization': 'Bearer $sweepToken'});
    expect(res.statusCode, 200, reason: res.body);
  }

  String ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  testWidgets('D4 e2e: take tomorrow off → "Finding cover" → a cover is picked → their name on Time off', (tester) async {
    final clock = ServerClock();
    late Map<String, dynamic> ride;
    late String phone;
    late DateTime tomorrow;
    await tester.runAsync(() async {
      final now = await advance(0.01);
      final ist = now.toUtc().add(const Duration(hours: 5, minutes: 30));
      tomorrow = DateTime(ist.year, ist.month, ist.day + 1);
      final rider = await token('/v1/auth', '9${rnd.nextInt(900000000) + 100000000}');
      final minute = 600 + 5 * rnd.nextInt(48);
      final series = (await call('POST', '/v1/series', token: rider, body: {
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'slots': [
          {
            'weekday': tomorrow.weekday, 'direction': 'outbound', 'timing': 'pickup_at',
            'time': '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}',
          },
        ],
        'ride_type': 'auto', 'preferences': <String>[], 'usual_payment': 'upi',
      }))!;
      for (final p in driverPhones) {
        final t = await token('/v1/driver/auth', p);
        final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
        for (final o in offers.where((o) => o['series_id'] == series['id'])) {
          await call('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
        }
      }
      final at = await advance(15);
      await sweep();
      clock.offset = at.difference(DateTime.now());
      final rides = ((await call('GET', '/v1/rides/next', token: rider))!['rides'] as List).cast<Map<String, dynamic>>();
      ride = rides.firstWhere((r) => r['series_id'] == series['id']);
      phone = (ride['driver'] as Map<String, dynamic>)['phone'] as String;
      // Leave from an earlier run would overlap: cancel it.
      final t = await token('/v1/driver/auth', phone);
      for (final l in ((await call('GET', '/v1/driver/leave', token: t))!['leaves'] as List).cast<Map<String, dynamic>>()) {
        await send('DELETE', '/v1/driver/leave/${l['id']}', token: t);
      }
    });

    final api = HttpDriverApi(baseUrl: apiBaseUrl, store: MemorySessionStore());
    await tester.pumpWidget(DriverApp(api: api, clock: clock, demoMode: false));
    final r = _Robot(tester);
    await r.settle(20);
    await r.signIn(phone);
    await r.openToday();
    await r.tap('today.week');
    await r.tap('take_time_off');
    await r.waitFor(find.byKey(const Key('from')));
    await r.pickDate('from', ymd(tomorrow));
    await r.pickDate('to', ymd(tomorrow));
    final take = find.byWidgetPredicate((w) => w is PrimaryButton && w.label.startsWith('Take ') && w.onPressed != null);
    await r.waitFor(take);
    await r.tapFinder(take.first);
    await r.waitFor(find.text('Enjoy your days off'));
    await r.waitFor(find.textContaining('Finding cover'));

    late String coverName;
    await tester.runAsync(() async {
      for (final p in driverPhones.where((p) => p != phone)) {
        final t = await token('/v1/driver/auth', p);
        final offers = ((await call('GET', '/v1/offers', token: t))!['offers'] as List).cast<Map<String, dynamic>>();
        for (final o in offers.where((o) => o['ride_id'] == ride['id'])) {
          await send('POST', '/v1/offers/${o['id']}/mark-interested', token: t);
        }
      }
      final at = await advance(5.2);
      await sweep();
      clock.offset = at.difference(DateTime.now());
      final t = await token('/v1/driver/auth', phone);
      final leave = ((await call('GET', '/v1/driver/leave', token: t))!['leaves'] as List).cast<Map<String, dynamic>>().first;
      final row = (leave['rides'] as List).cast<Map<String, dynamic>>().firstWhere((x) => x['ride_id'] == ride['id']);
      expect(row['cover_status'], 'covered', reason: 'one of the other seeded drivers fits');
      coverName = (row['cover'] as Map<String, dynamic>)['name'] as String;
    });
    // Time off reads leave.list again every 10 seconds.
    await r.waitFor(find.textContaining(coverName), seconds: 30);
    expect(find.textContaining(coverName), findsWidgets);
  }, skip: apiBaseUrl.isEmpty);
}

class _Robot {
  _Robot(this.tester);
  final WidgetTester tester;

  Finder key(String k) => find.byKey(Key(k));

  Future<void> settle([int frames = 10]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> waitFor(Finder f, {int seconds = 20}) async {
    for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(f, findsWidgets, reason: 'waited $seconds s');
  }

  Future<void> tap(String k) => tapFinder(key(k));

  Future<void> tapFinder(Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (f.evaluate().isEmpty) {
      await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).last);
    }
    await tester.ensureVisible(f.first);
    await settle(3);
    await tester.tap(f.first);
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

  /// The app's date picker (date.YYYY-MM-DD), or a Material one (tomorrow is
  /// in this or next month's grid).
  Future<void> pickDate(String field, String ymd) async {
    await tap(field);
    await settle(5);
    final custom = key('date.$ymd');
    if (custom.evaluate().isNotEmpty || find.byType(DatePickerDialog).evaluate().isEmpty) {
      await tapFinder(custom);
      return;
    }
    final day = int.parse(ymd.substring(8));
    final dialog = find.byType(DatePickerDialog);
    var cell = find.descendant(of: dialog, matching: find.text('$day'));
    if (day == 1) {
      await tester.tap(find.byTooltip('Next month'));
      await settle(5);
      cell = find.descendant(of: dialog, matching: find.text('$day'));
    }
    await tester.tap(cell.last);
    await settle(3);
    final ok = find.descendant(of: dialog, matching: find.text('OK'));
    if (ok.evaluate().isNotEmpty) await tester.tap(ok);
    await settle(10);
  }
}
