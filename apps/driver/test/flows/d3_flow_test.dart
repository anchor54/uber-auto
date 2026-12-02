import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d3_robot.dart';
import '../helpers/driver_harness.dart';

/// Flow D3 on the demo backend (spec "How it works end to end", driver
/// side, and app-level tests 1 and 3; HLD: no PIN): Today's run → On my way
/// (disabled until 7:30) → I've arrived → Start ride → End ride → Received by
/// UPI → back to Today; the next ride ends in a no-show; and a give-up.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
    'Pixel 7 412x915': Size(412, 915),
  };

  for (final entry in sizes.entries) {
    testWidgets('D3 Wednesday: Priya picked up and dropped, paid by UPI; Ankit a no-show, on ${entry.key}', (tester) async {
      final r = await d3App(tester, size: entry.value);
      await r.signInToToday();
      final priya = await r.priyaRide();
      final ankit = await r.ankitRide();

      // 7:00: On my way is shut until 7:30.
      expect(r.tappable('on_my_way'), isFalse);
      await r.at(DateTime(2026, 11, 18, 7, 30));
      expect(r.tappable('on_my_way'), isTrue);

      // 8:09 On my way → pickup.
      await r.at(DateTime(2026, 11, 18, 8, 9));
      await r.onMyWay();
      expect((await r.rideNow(priya.id))!.status, RideStatus.onTheWay);

      // 8:29 I've arrived → 8:31 Start ride (no PIN) → 9:22 End ride.
      await r.at(DateTime(2026, 11, 18, 8, 29));
      await r.tap('ive_arrived');
      await r.at(DateTime(2026, 11, 18, 8, 31));
      await r.tap('start_ride');
      await r.at(DateTime(2026, 11, 18, 9, 22));
      await r.tap('end_ride');
      expect(find.byType(RideCompleteScreen), findsOneWidget);
      await r.tap('received_by_upi');
      await r.tapText('All good');
      await r.tap('back_to_todays_run');

      final done = (await r.rideNow(priya.id))!;
      expect(done.status, RideStatus.completed);
      expect(done.driverPaidMark, PaymentMark.upi);
      expect(done.driverFlags, ['all_good']);
      expect(find.text('Dropped 9:22 AM'), findsOneWidget);

      // Ankit: On my way at 9:30, arrived 9:48, nobody by 10:00.
      await r.at(DateTime(2026, 11, 18, 9, 30));
      await r.onMyWay();
      await r.at(DateTime(2026, 11, 18, 9, 48));
      await r.tap('ive_arrived');
      await r.at(DateTime(2026, 11, 18, 10));
      await r.tap('rider_not_here');
      expect(find.text("Ankit hasn't come out"), findsOneWidget);
      await r.tap('mark_no_show_and_leave');
      expect((await r.rideNow(ankit.id))!.status, RideStatus.riderNoShow);

      expect(tester.takeException(), isNull);
      await leave(tester);
    });
  }

  testWidgets('D3 give-up: ⋯ → Can\'t do this ride → Give up this ride; Today keeps the rest', (tester) async {
    final r = await d3App(tester);
    await r.signInToToday();
    final ankit = await r.ankitRide();
    await r.openCantDo(ankit.id);
    await r.tapText('Something else');
    await r.tap('give_up_this_ride');
    await r.openToday();
    expect(find.textContaining('Ankit · '), findsNothing);
    expect(find.text('Priya · Koramangala → Whitefield'), findsOneWidget);
    expect(r.api.gaveUp[ankit.id], 'other');
    await leave(tester);
  });

  testWidgets('D3 relaunch on the way: Today reopens the ride where it was', (tester) async {
    final r = await d3App(tester);
    await r.toArrived();
    await r.tap('back');
    await r.openToday();
    // The highlighted card now leads back to the pickup, not On my way again.
    expect(r.tappable('on_my_way'), isFalse);
    await r.tap('start_navigation');
    expect(find.byType(NavigateScreen), findsOneWidget);
    expect(r.tappable('start_ride'), isTrue, reason: 'already arrived: Start ride');
    await leave(tester);
  });
}
