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
import '../test/helpers/r2_robot.dart' show NextRideCard, TrackRideScreen, ArrivedScreen, isTappable;
import '../test/helpers/series_fixtures.dart';

/// R2 in real mode (spec "App-level integration tests" 2, HLD: no PIN): the
/// rider app on an emulator against the Go backend. The test plays the
/// driver over the driver API and moves the server's clock with
/// /dev/clock/advance; the app's clock follows the server's.
/// Home's card moves Driver confirmed → on the way → arrived; Track ride
/// shows no PIN; pay and rate appear after completion.
/// Skipped unless built with API_BASE_URL.
///
///   # backend: FIXED_OTP=123456 ENABLE_DEV_ROUTES=true RUN_JOBS_IN_API=true, spec seed
///   flutter test integration_test/r2_e2e_test.dart \
///     --dart-define=API_BASE_URL=http://10.0.2.2:8080 [--dart-define=SWEEP_TOKEN=…]
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const sweepToken = String.fromEnvironment('SWEEP_TOKEN');

/// The spec seed's live auto drivers.
const driverPhones = ['9000000201', '9000000202', '9000000203', '9000000204'];

/// The device clock moved by however far the server's dev clock is ahead.
class ServerClock extends Clock {
  Duration offset = Duration.zero;
  @override
  DateTime now() => DateTime.now().add(offset);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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

  /// Moves the server clock by [minutes] (in steps of at most a day) and
  /// returns its new time.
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

  testWidgets('R2: Driver confirmed → on the way → arrived → You\'re there, paid and rated', (tester) async {
    final rnd = Random();
    final store = MemorySessionStore();
    final api = HttpRiderApi(baseUrl: apiBaseUrl, store: store);
    final clock = ServerClock();
    Future<void> syncClock() async {
      final serverNow = await tester.runAsync(() => advance(0.01));
      clock.offset = serverNow!.difference(DateTime.now());
    }

    // A rider with a one-day-a-week auto commute whose first ride is tomorrow
    // (server time, IST), at a random morning time so runs don't clash.
    final serverNow = (await tester.runAsync(() => advance(0.01)))!;
    final tomorrowIst = serverNow.toUtc().add(const Duration(hours: 5, minutes: 30)).add(const Duration(days: 1));
    final phone = '9${rnd.nextInt(900000000) + 100000000}';
    late Ride ride;
    late String driver;
    await tester.runAsync(() async {
      await api.sendOtp(phone);
      await api.verifyOtp(phone, '123456');
      Future<Place> place(String q, String id) async => (await api.searchPlaces(q)).firstWhere((p) => p.id == id);
      final series = await api.createSeries(commuteRequest(
        pickup: await place('HSR', 'home'),
        drop: await place('Embassy', 'etv'),
        weekdays: {tomorrowIst.weekday},
        time: 360 + 5 * rnd.nextInt(60),
        returnTrip: false,
        rideType: RideType.auto,
      ));
      // Every seeded auto driver is interested; the pick takes one that fits.
      for (final p in driverPhones) {
        final token = await driverToken(p);
        final offers = ((await call('GET', '/v1/offers', token: token))!['offers'] as List).cast<Map<String, dynamic>>();
        for (final o in offers.where((o) => o['series_id'] == series.id)) {
          await call('POST', '/v1/offers/${o['id']}/mark-interested', token: token);
        }
      }
      await advance(15);
      await sweep();
      ride = (await api.nextRides()).firstWhere((r) => r.seriesId == series.id);
      driver = await driverToken('${ride.driver!.phone}');
    });
    expect(ride.status, RideStatus.assigned);

    await syncClock();
    await tester.pumpWidget(RiderApp(api: api, clock: clock, demoMode: false));
    final robot = R1Robot(tester);
    Future<void> waitFor(Finder f, {int seconds = 30}) async {
      for (var i = 0; i < seconds * 4 && f.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(f, findsWidgets, reason: 'waited $seconds s');
    }

    Future<void> reopenHome() async {
      await robot.tap('tab.schedule');
      await robot.tap('tab.home');
      await waitFor(find.byType(NextRideCard));
    }

    await waitFor(find.byType(NextRideCard));
    await waitFor(find.text('Driver confirmed'));
    expect(isTappable(tester, find.byKey(const Key('track_ride'))), isFalse);

    // The server to 60 minutes before pickup (07:30 in the spec): Track ride opens.
    await tester.runAsync(() async {
      final now = await advance(0.01);
      final mins = ride.pickupAt.difference(now).inSeconds / 60 - 60 + 0.1;
      if (mins > 0) await advance(mins);
    });
    await syncClock();
    await reopenHome();
    expect(isTappable(tester, find.byKey(const Key('track_ride'))), isTrue);

    // On my way (with a position), then Home shows it.
    await tester.runAsync(() async {
      await call('POST', '/v1/driver/rides/${ride.id}/on-my-way', token: driver);
      await call('POST', '/v1/driver/rides/${ride.id}/location',
          token: driver, body: {'lat': ride.pickup.lat + 0.01, 'lng': ride.pickup.lng, 'accuracy': 10});
    });
    await reopenHome();
    await waitFor(find.textContaining('is on the way'));

    // I've arrived, then Home again.
    await tester.runAsync(() => call('POST', '/v1/driver/rides/${ride.id}/arrived', token: driver));
    await reopenHome();
    await waitFor(find.textContaining('has arrived'));

    // Track ride: arrived, no PIN.
    await robot.tap('track_ride');
    await waitFor(find.byType(TrackRideScreen));
    await waitFor(find.textContaining('has arrived'));
    expect(find.textContaining('PIN'), findsNothing);

    // Start ride (no PIN) and End ride; the next poll (10 s) shows You're there.
    await tester.runAsync(() async {
      await call('POST', '/v1/driver/rides/${ride.id}/start', token: driver, body: {});
      await call('POST', '/v1/driver/rides/${ride.id}/end', token: driver);
    });
    await waitFor(find.byType(ArrivedScreen), seconds: 25);
    expect(find.text("You're there"), findsOneWidget);
    await robot.tap('paid_in_cash');
    await robot.tap('star_5');
    await robot.tap('done');
    await waitFor(find.byType(NextRideCard));

    final done = (await tester.runAsync(() => api.ride(ride.id)))!;
    expect(done.status, RideStatus.completed);
    expect(done.riderPaidMark, PaymentMethod.cash);
    expect(done.riderStars, 5);

    // The driver marks it received.
    await tester.runAsync(() => call('POST', '/v1/driver/rides/${ride.id}/payment', token: driver, body: {'mark': 'cash'}));
  }, skip: apiBaseUrl.isEmpty);
}
