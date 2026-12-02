import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r2_robot.dart';

/// R2.2 Track ride: before and after On my way, after I've arrived, with a
/// stale position, Call and "I'm running late" (spec R2.2 and "Other tests").
void main() {
  group('R2.2 before On my way', () {
    testWidgets('"Morning ride · {time}" and when Ravi usually sets off; no driver on the map yet', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(45);
      await r.openTrack();
      expect(find.text('Morning ride · ${time12(firstPickup)}'), findsOneWidget);
      final setsOff = firstPickup.subtract(const Duration(minutes: 15));
      expect(
        find.text("$driverName usually sets off by ${time12(setsOff)}. We'll tell you when he's on the way."),
        findsOneWidget,
      );
      expect(find.textContaining('min away'), findsNothing);
      expect(find.textContaining('PIN'), findsNothing);
      expect(find.text("I'm running late"), findsNothing, reason: 'only once the driver is on the way');
      await leave(tester);
    });

    testWidgets('turns into the on-the-way sheet at the next poll after On my way', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(30);
      await r.openTrack();
      expect(find.textContaining('usually sets off by'), findsOneWidget);
      await r.driver(r.api.driverOnMyWay);
      expect(find.textContaining(RegExp('^$driverName is \\d+ min away\$')), findsOneWidget);
      expect(find.textContaining('usually sets off by'), findsNothing);
      await leave(tester);
    });
  });

  group('R2.2 after On my way', () {
    testWidgets('"{n} min away", "Arriving {time} · {vehicle} · {plate}", Call, I\'m running late; no PIN, no Message', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      expect(find.textContaining(RegExp('^$driverName is \\d+ min away\$')), findsOneWidget);
      expect(find.textContaining(RegExp('^Arriving \\d{1,2}:\\d{2} [AP]M · .+ · $demoPlate\$')), findsOneWidget);
      expect(r.tappable('call'), isTrue);
      expect(r.tappable('im_running_late'), isTrue);
      // HLD: no PIN step; spec change: no in-app chat.
      expect(find.textContaining('PIN'), findsNothing);
      expect(find.text('Message'), findsNothing);
      expect(find.text("I'm 5 min late"), findsNothing);

      final id = (await r.nextRide()).id;
      final live = await r.read(() => r.api.live(id));
      expect(live.pin, isNull);
      expect(live.etaMinutes, greaterThanOrEqualTo(1));
      await leave(tester);
    });

    testWidgets('Call dials Ravi', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      final calls = r.recordCalls();
      await r.tap('call');
      expect(calls, hasLength(1));
      expect(calls.single.scheme, 'tel');
      expect(calls.single.path, (await r.nextRide()).driver!.phone);
      await leave(tester);
    });

    testWidgets('"I\'m running late" once: it reads "Sent" and is disabled; the API marks it', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      await r.tap('im_running_late');
      expect(find.text('Sent'), findsOneWidget);
      expect(r.tappable('sent'), isFalse);
      expect(find.text("I'm running late"), findsNothing);
      expect((await r.nextRide()).runningLate, isTrue);

      // Still "Sent" after the next poll and after reopening.
      await r.poll();
      expect(find.text('Sent'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the API refuses a second running-late with already_sent', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(20);
      r.api.driverOnMyWay();
      final id = (await r.nextRide()).id;
      await r.read(() => r.api.runningLate(id));
      final e = await r.read(() async {
        try {
          await r.api.runningLate(id);
          return null;
        } on ApiException catch (e) {
          return e;
        }
      });
      expect(e?.code, 'already_sent');
      await leave(tester);
    });

    testWidgets('running late before On my way is wrong_status', (tester) async {
      final r = await R2Robot.start(tester);
      final id = (await r.nextRide()).id;
      final e = await r.read(() async {
        try {
          await r.api.runningLate(id);
          return null;
        } on ApiException catch (e) {
          return e;
        }
      });
      expect(e?.code, 'wrong_status');
      await leave(tester);
    });

    testWidgets('a position over a minute old shows "Last seen {n} min ago"', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      expect(find.textContaining('Last seen'), findsNothing);
      // Nothing new from the driver's phone for 3 minutes.
      await r.advanceMinutes(3);
      expect(find.text('Last seen 3 min ago'), findsOneWidget);
      // A fresh position (I've arrived sends one) clears it.
      await r.driver(r.api.arrive);
      expect(find.textContaining('Last seen'), findsNothing);
      await leave(tester);
    });
  });

  group('R2.2 after I\'ve arrived', () {
    testWidgets('title "Ravi has arrived" and "Waiting at {pickup}"', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      r.clock.advance(const Duration(minutes: 18));
      await r.driver(r.api.arrive);
      expect(find.text('$driverName has arrived'), findsOneWidget);
      expect(find.textContaining('Waiting at '), findsOneWidget);
      expect(find.textContaining('min away'), findsNothing);
      expect(find.textContaining('PIN'), findsNothing, reason: 'Start ride needs no PIN');
      await leave(tester);
    });

    testWidgets('becomes In the ride once Ravi taps Start ride', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      await r.driver(r.api.arrive);
      expect(find.byType(InRideScreen), findsNothing);
      await r.driver(r.api.start);
      expect(find.byType(InRideScreen), findsOneWidget);
      expect(find.byType(TrackRideScreen), findsNothing);
      await leave(tester);
    });
  });

  testWidgets('footer: the next ride, "{day} · {time} with Ravi"', (tester) async {
    final r = await R2Robot.start(tester);
    await r.trackWithDriverOnTheWay();
    expect(find.textContaining(RegExp('· ${time12(firstReturn)} with $driverName\$')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Back returns to Home', (tester) async {
    final r = await R2Robot.start(tester);
    await r.trackWithDriverOnTheWay();
    await r.tap('back');
    expect(find.byType(TrackRideScreen), findsNothing);
    expect(find.byType(NextRideCard), findsOneWidget);
    await leave(tester);
  });

  testWidgets('polls ride.live every 10 seconds while open, and stops when closed', (tester) async {
    late _CountingApi api;
    final r = await R2Robot.start(tester, backend: (now) => api = _CountingApi(now: now));
    await r.trackWithDriverOnTheWay();
    final before = api.liveCalls;
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(api.liveCalls, before + 1);
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(api.liveCalls, before + 2);
    await r.tap('back');
    final closed = api.liveCalls;
    await tester.pump(const Duration(seconds: 30));
    expect(api.liveCalls, closed, reason: 'no polling once Track ride is closed');
    await leave(tester);
  });
}

/// The demo backend, counting ride.live calls.
class _CountingApi extends FakeRiderApi {
  _CountingApi({required super.now});
  int liveCalls = 0;

  @override
  Future<LiveRide> live(String id) {
    liveCalls++;
    return super.live(id);
  }
}
