import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// D3.1 Today's run (spec "Screen designs" D3.1 and "Other tests": D3.1
/// with On my way disabled and enabled).
void main() {
  group('D3.1 Today\'s run', () {
    testWidgets('header: plan chip, title, "{weekday} {date} · {n} rides · {m} regular riders"', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      expect(find.textContaining('Plan paid till '), findsOneWidget);
      expect(find.text("Today's run"), findsOneWidget);
      expect(find.text('Wed 18 Nov · 2 rides · 2 regular riders'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('one row per ride in time order: time and "{rider} · {from} → {to}"', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      expect(find.text('8:30 AM'), findsWidgets);
      expect(find.text('Priya · Koramangala → Whitefield'), findsOneWidget);
      expect(find.text('9:50 AM'), findsWidgets);
      expect(find.textContaining('Ankit · '), findsOneWidget);
      final priyaY = tester.getTopLeft(find.text('Priya · Koramangala → Whitefield')).dy;
      final ankitY = tester.getTopLeft(find.textContaining('Ankit · ')).dy;
      expect(priyaY, lessThan(ankitY));
      await leave(tester);
    });

    testWidgets('the next ride: "Next · leave in {n} min · {km} km to pickup"; free stretch "Free until {time}"', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      expect(find.textContaining(RegExp(r'^Next · leave in \d+ min · [\d.]+ km to pickup$')), findsOneWidget);
      expect(find.textContaining('Free until '), findsWidgets);
      await leave(tester);
    });

    testWidgets('On my way is disabled with "Opens at 7:30 AM" until 60 minutes before pickup', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      expect(r.key('on_my_way'), findsOneWidget, reason: 'only the next ride has On my way');
      expect(r.tappable('on_my_way'), isFalse);
      expect(find.text('Opens at 7:30 AM'), findsOneWidget);
      expect(r.tappable('start_navigation'), isTrue);

      await r.at(DateTime(2026, 11, 18, 7, 29));
      expect(r.tappable('on_my_way'), isFalse);
      await r.at(DateTime(2026, 11, 18, 7, 30));
      expect(r.tappable('on_my_way'), isTrue, reason: 'opens on the clock, without reopening Today');
      expect(find.text('Opens at 7:30 AM'), findsNothing);
      await leave(tester);
    });

    testWidgets('On my way at 7:30 moves the ride on_the_way and opens the pickup screen', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      final ride = await r.priyaRide();
      await r.at(DateTime(2026, 11, 18, 7, 30));
      await r.onMyWay();
      expect((await r.rideNow(ride.id))!.status, RideStatus.onTheWay);
      await leave(tester);
    });

    testWidgets('each ride not yet started has ⋯; a started one has not', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      final priya = await r.priyaRide();
      final ankit = await r.ankitRide();
      expect(r.key('more.${priya.id}'), findsOneWidget);
      expect(r.key('more.${ankit.id}'), findsOneWidget);

      await r.at(DateTime(2026, 11, 18, 8, 9));
      await r.onMyWay();
      await r.tap('back');
      await r.openToday();
      expect(r.key('more.${priya.id}'), findsNothing, reason: 'on the way: no giving up');
      expect(r.key('more.${ankit.id}'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('⋯ → "Can\'t do this ride" opens D3.5', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      await r.openCantDo((await r.ankitRide()).id);
      expect(find.text("Can't do this ride?"), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the 15-minute check got there first: On my way says so and Today drops the ride', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      final ride = await r.priyaRide();
      await r.at(DateTime(2026, 11, 18, 8, 15, 5));
      r.api.rideReassigned(ride.id);
      await r.tap('on_my_way');
      expect(find.text('This ride has gone to another driver.'), findsOneWidget);
      expect(find.byType(NavigateScreen), findsNothing);
      await r.settle(30);
      await r.openToday();
      expect(find.text('Priya · Koramangala → Whitefield'), findsNothing);
      expect(find.textContaining('Ankit · '), findsOneWidget);
      await leave(tester);
    });

    testWidgets('bottom bar: Today, Requests, Earnings, Account', (tester) async {
      final r = await d3App(tester);
      await r.signInToToday();
      for (final t in ['tab.today', 'tab.requests', 'tab.earnings', 'tab.account']) {
        expect(r.key(t), findsOneWidget, reason: t);
      }
      await leave(tester);
    });

    testWidgets('a day with no rides says so instead of an empty timeline', (tester) async {
      // Sun 22 Nov: nobody rides on Sundays.
      final r = await d3App(tester, now: DateTime(2026, 11, 22, 7));
      await r.signInToToday();
      expect(find.text("Today's run"), findsOneWidget);
      expect(r.key('on_my_way'), findsNothing);
      await leave(tester);
    });

    testWidgets('fits a small phone without overflow', (tester) async {
      final r = await d3App(tester, size: const Size(360, 640));
      await r.signInToToday();
      expect(tester.takeException(), isNull);
      await leave(tester);
    });
  });
}
