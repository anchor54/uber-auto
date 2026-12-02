import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// D3.2 Pickup and D3.4 Drop-off (spec "Screen designs"; "Other tests":
/// D3.2 before and after I've arrived). HLD: no PIN step.
void main() {
  group('D3.2 Pickup, before I\'ve arrived', () {
    testWidgets('"Picking up · {n} min", rider, pickup point, Call, I\'ve arrived; no Start ride, no PIN', (tester) async {
      final r = await d3App(tester);
      await r.toPickup();
      expect(find.textContaining(RegExp(r'^Picking up · \d+ min$')), findsOneWidget);
      expect(find.text('Priya'), findsWidgets);
      expect(find.textContaining('Koramangala'), findsWidgets);
      expect(r.tappable('call'), isTrue);
      expect(r.tappable('ive_arrived'), isTrue);
      expect(r.key('start_ride'), findsNothing, reason: 'Start ride comes after I\'ve arrived');
      expect(find.textContaining('PIN'), findsNothing);
      await leave(tester);
    });

    testWidgets('Call dials the rider', (tester) async {
      final r = await d3App(tester);
      await r.toPickup();
      final calls = r.recordCalls();
      await r.tap('call');
      expect(calls.single.toString(), 'tel:${FakeDriverApi.riderPhone}');
      await leave(tester);
    });

    testWidgets('the wait note: 10 minutes, then the next pickup', (tester) async {
      final r = await d3App(tester);
      await r.toPickup();
      expect(
        find.text('Wait up to 10 minutes. After that you can mark a no-show and head to your 9:50 AM pickup.'),
        findsOneWidget,
      );
      await leave(tester);
    });

    testWidgets('"Rider not here?" can\'t be used before arriving', (tester) async {
      final r = await d3App(tester);
      await r.toPickup();
      expect(r.tappable('rider_not_here'), isFalse);
      await leave(tester);
    });

    testWidgets('a "running late" push from the rider shows on the pickup screen', (tester) async {
      final r = await d3App(tester);
      await r.toPickup();
      r.api.riderRunningLate((await r.priyaRide()).id);
      await r.settle();
      expect(find.text('Priya is running about 5 minutes late.'), findsOneWidget);
      await leave(tester);
    });
  });

  group('D3.2 Pickup, after I\'ve arrived', () {
    testWidgets('I\'ve arrived gives way to Start ride, with no PIN boxes', (tester) async {
      final r = await d3App(tester);
      await r.toArrived();
      expect(r.key('ive_arrived'), findsNothing);
      expect(r.tappable('start_ride'), isTrue);
      expect(find.textContaining('PIN'), findsNothing);
      expect(find.byType(TextField), findsNothing, reason: 'no PIN boxes');
      final ride = await r.priyaRide();
      expect(ride.arrivedAt, DateTime(2026, 11, 18, 8, 29));
      await leave(tester);
    });

    testWidgets('arrived before pickup: "Rider not here?" opens 10 minutes after pickup time (8:40)', (tester) async {
      final r = await d3App(tester);
      await r.toArrived(arrivedAt: DateTime(2026, 11, 18, 8, 20));
      expect(find.textContaining('Available at 8:40 AM'), findsOneWidget);
      await r.at(DateTime(2026, 11, 18, 8, 39));
      expect(r.tappable('rider_not_here'), isFalse);
      await r.at(DateTime(2026, 11, 18, 8, 40));
      expect(r.tappable('rider_not_here'), isTrue, reason: 'enabled on the clock');
      await leave(tester);
    });

    testWidgets('arrived after pickup: it opens 10 minutes after arrival (8:33 → 8:43)', (tester) async {
      final r = await d3App(tester);
      await r.toArrived(arrivedAt: DateTime(2026, 11, 18, 8, 33));
      expect(find.textContaining('Available at 8:43 AM'), findsOneWidget);
      await r.at(DateTime(2026, 11, 18, 8, 42));
      expect(r.tappable('rider_not_here'), isFalse);
      await r.at(DateTime(2026, 11, 18, 8, 43));
      expect(r.tappable('rider_not_here'), isTrue);
      await leave(tester);
    });

    testWidgets('Start ride sets picked_up_at and shows the drop-off', (tester) async {
      final r = await d3App(tester);
      await r.toDropOff();
      final ride = await r.priyaRide();
      expect(ride.pickedUpAt, DateTime(2026, 11, 18, 8, 31));
      expect(ride.status, RideStatus.onTheWay);
      await leave(tester);
    });
  });

  group('D3.4 Drop-off', () {
    testWidgets('"Dropping Priya · arrive {time}", the drop-off, End ride and SOS', (tester) async {
      final r = await d3App(tester);
      await r.toDropOff();
      // 8:31 + 51 minutes.
      expect(find.text('Dropping Priya · arrive 9:22 AM'), findsOneWidget);
      expect(find.textContaining('Whitefield'), findsWidgets);
      expect(r.tappable('end_ride'), isTrue);
      expect(r.tappable('sos'), isTrue);
      final calls = r.recordCalls();
      await r.tap('sos');
      expect(calls, isEmpty, reason: 'SOS asks first');
      await leave(tester);
    });

    testWidgets('End ride completes the ride and opens Ride complete', (tester) async {
      final r = await d3App(tester);
      await r.toRideComplete();
      final ride = await r.priyaRide();
      expect(ride.status, RideStatus.completed);
      expect(ride.completedAt, DateTime(2026, 11, 18, 9, 22));
      await leave(tester);
    });
  });

  group('the API rules the pickup screens rely on', () {
    testWidgets('On my way more than 60 minutes before pickup is too_early', (tester) async {
      final r = await d3App(tester, now: DateTime(2026, 11, 18, 7, 20));
      final id = (await r.priyaRideFromApi()).id;
      expect(await r.errorCode(() => r.api.onMyWay(id)), 'too_early');
      r.h.clock.value = DateTime(2026, 11, 18, 7, 30);
      expect(await r.errorCode(() => r.api.onMyWay(id)), isNull);
      expect(await r.errorCode(() => r.api.onMyWay(id)), 'wrong_status');
      await leave(tester);
    });

    testWidgets('End ride before Start ride is not_started; Start ride needs no PIN', (tester) async {
      final r = await d3App(tester, now: DateTime(2026, 11, 18, 8, 9));
      final id = (await r.priyaRideFromApi()).id;
      await r.read(() => r.api.onMyWay(id));
      await r.read(() => r.api.arrived(id));
      expect(await r.errorCode(() => r.api.arrived(id)), 'wrong_status');
      expect(await r.errorCode(() => r.api.end(id)), 'not_started');
      expect(await r.errorCode(() => r.api.start(id)), isNull);
      expect(await r.errorCode(() => r.api.start(id)), 'wrong_status');
      expect(await r.errorCode(() => r.api.end(id)), isNull);
      await leave(tester);
    });

    testWidgets('a location for a ride that isn\'t on the way is not_on_the_way', (tester) async {
      final r = await d3App(tester, now: DateTime(2026, 11, 18, 8, 9));
      final id = (await r.priyaRideFromApi()).id;
      expect(await r.errorCode(() => r.api.sendLocation(id, 12.95, 77.62, 10)), 'not_on_the_way');
      await r.read(() => r.api.onMyWay(id));
      expect(await r.errorCode(() => r.api.sendLocation(id, 12.95, 77.62, 10)), isNull);
      await leave(tester);
    });
  });
}

extension on D3Robot {
  /// Priya's ride straight from the demo backend, without the app.
  Future<DriverRide> priyaRideFromApi() async {
    await read(() => api.sendOtp(FakeDriverApi.demoPhone));
    await read(() => api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp));
    return priyaRide();
  }
}
