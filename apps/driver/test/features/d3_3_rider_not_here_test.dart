import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// D3.3 Rider no-show (spec "Screen designs" D3.3; "Other tests": D3.3
/// timer; R2-I7 and I8 timings).
void main() {
  /// Arrived at [arrivedAt], then the clock at [openAt]; taps "Rider not here?".
  Future<D3Robot> openNoShow(WidgetTester tester, {required DateTime arrivedAt, required DateTime openAt}) async {
    final r = await d3App(tester);
    await r.toArrived(arrivedAt: arrivedAt);
    await r.at(openAt);
    await r.tap('rider_not_here');
    expect(find.byType(RiderNotHereScreen), findsOneWidget);
    return r;
  }

  testWidgets('"Priya hasn\'t come out", "You arrived at {time} · {pickup}", contact attempts, the note, both buttons', (tester) async {
    await openNoShow(tester, arrivedAt: DateTime(2026, 11, 18, 8, 33), openAt: DateTime(2026, 11, 18, 8, 43));
    expect(find.text("Priya hasn't come out"), findsOneWidget);
    expect(find.text('You arrived at 8:33 AM · Koramangala'), findsOneWidget);
    expect(find.text('Arrival alert sent to Priya'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Called \d+ times?$')), findsOneWidget);
    expect(find.text('Nothing to collect for a no-show. Their next ride stays booked.'), findsOneWidget);
    expect(find.text('Mark no-show and leave'), findsOneWidget);
    expect(find.text('Keep waiting'), findsOneWidget);
    expect(find.textContaining('Wait 3 more minutes'), findsNothing, reason: 'spec change: "Keep waiting"');
    await leave(tester);
  });

  testWidgets('the ring timer shows minutes waited and stops at 10:00', (tester) async {
    final r = await openNoShow(tester, arrivedAt: DateTime(2026, 11, 18, 8, 33), openAt: DateTime(2026, 11, 18, 8, 43));
    expect(find.text('10:00'), findsOneWidget, reason: '8:33 → 8:43');
    await r.advance(const Duration(minutes: 4));
    expect(find.text('10:00'), findsOneWidget, reason: 'counts up to 10:00 and no further');
    expect(find.text('14:00'), findsNothing);
    await leave(tester);
  });

  testWidgets('Call again dials Priya and counts the call', (tester) async {
    final r = await openNoShow(tester, arrivedAt: DateTime(2026, 11, 18, 8, 33), openAt: DateTime(2026, 11, 18, 8, 43));
    final before = find.textContaining(RegExp(r'^Called \d+ times?$'));
    final n0 = int.parse(RegExp(r'\d+').firstMatch(tester.widget<Text>(before).data!)!.group(0)!);
    expect(r.tappable('call_again'), isTrue);
    final calls = r.recordCalls();
    await r.tap('call_again');
    expect(calls.single.toString(), 'tel:${FakeDriverApi.riderPhone}');
    final n1 = int.parse(RegExp(r'\d+').firstMatch(tester.widget<Text>(find.textContaining(RegExp(r'^Called \d+ times?$'))).data!)!.group(0)!);
    expect(n1, n0 + 1);
    await leave(tester);
  });

  testWidgets('Keep waiting goes back to the pickup; the ride stays on the way', (tester) async {
    final r = await openNoShow(tester, arrivedAt: DateTime(2026, 11, 18, 8, 33), openAt: DateTime(2026, 11, 18, 8, 43));
    await r.tap('keep_waiting');
    expect(find.byType(RiderNotHereScreen), findsNothing);
    expect(find.byType(NavigateScreen), findsOneWidget);
    expect((await r.priyaRide()).status, RideStatus.onTheWay);
    await leave(tester);
  });

  testWidgets('Mark no-show and leave: rider_no_show, Today moves on to Ankit; Priya\'s Friday ride stays', (tester) async {
    final r = await openNoShow(tester, arrivedAt: DateTime(2026, 11, 18, 8, 33), openAt: DateTime(2026, 11, 18, 8, 43));
    final priya = await r.priyaRide();
    await r.tap('mark_no_show_and_leave');
    expect(find.byType(RiderNotHereScreen), findsNothing);
    expect((await r.rideNow(priya.id))!.status, RideStatus.riderNoShow);

    await r.openToday();
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(r.key('on_my_way'), findsOneWidget, reason: 'the next ride is Ankit\'s');

    final fri = (await r.run(days: 14)).rides.where((x) => x.riderFirstName == 'Priya' && x.pickupAt.weekday == DateTime.friday);
    expect(fri.first.status, RideStatus.assigned);
    await leave(tester);
  });

  group('API timing (R2-I7, R2-I8)', () {
    Future<(D3Robot, String)> onTheWay(WidgetTester tester) async {
      final r = await d3App(tester, now: DateTime(2026, 11, 18, 8, 9));
      await r.read(() => r.api.sendOtp(FakeDriverApi.demoPhone));
      await r.read(() => r.api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp));
      final id = (await r.priyaRide()).id;
      await r.read(() => r.api.onMyWay(id));
      return (r, id);
    }

    testWidgets('arrived 8:33: no-show at 8:42 is too_soon, at 8:43 it works', (tester) async {
      final (r, id) = await onTheWay(tester);
      r.h.clock.value = DateTime(2026, 11, 18, 8, 33);
      await r.read(() => r.api.arrived(id));
      expect((await r.priyaRide()).noShowOpensAt, DateTime(2026, 11, 18, 8, 43));
      r.h.clock.value = DateTime(2026, 11, 18, 8, 42);
      expect(await r.errorCode(() => r.api.noShow(id)), 'too_soon');
      r.h.clock.value = DateTime(2026, 11, 18, 8, 43);
      expect(await r.errorCode(() => r.api.noShow(id)), isNull);
      expect((await r.rideNow(id))!.status, RideStatus.riderNoShow);
      await leave(tester);
    });

    testWidgets('arrived 8:20 (early): counted from pickup, 8:35 → too_soon, 8:40 → works', (tester) async {
      final (r, id) = await onTheWay(tester);
      r.h.clock.value = DateTime(2026, 11, 18, 8, 20);
      await r.read(() => r.api.arrived(id));
      r.h.clock.value = DateTime(2026, 11, 18, 8, 35);
      expect(await r.errorCode(() => r.api.noShow(id)), 'too_soon');
      r.h.clock.value = DateTime(2026, 11, 18, 8, 40);
      expect(await r.errorCode(() => r.api.noShow(id)), isNull);
      await leave(tester);
    });
  });
}
