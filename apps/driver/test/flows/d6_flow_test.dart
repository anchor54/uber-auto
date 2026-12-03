import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/driver_harness.dart';
import '../helpers/d6_robot.dart';

/// Flow D6 on the demo backend (spec "Driver flow (D6)" and the app-level
/// tests: "the driver app turns one-time rides on and receives the
/// full-screen request; … goes through Pickup, End ride and Received by
/// UPI"). HLD: no PIN. The switch turns itself off on On my way for a
/// regular ride.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
  };

  for (final entry in sizes.entries) {
    testWidgets('switch on → 30-s request → I\'m interested → picked → Pickup → ride → summary → Received by UPI, on ${entry.key}',
        (tester) async {
      final r = await d6App(tester, size: entry.value);
      await r.switchOnToday();
      expect(await r.shows('Requests stop at'), isTrue);

      final o = await r.ring();
      expect(await r.shows('One-time ride · now'), isTrue);
      await r.tap('im_interested');
      expect(await r.shows('Interested · waiting'), isTrue);

      await r.tick(30);
      final ride = await r.picked(o);
      expect(ride.status, RideStatus.onTheWay);
      expect(find.textContaining('PIN'), findsNothing);

      await r.driveIt();
      expect(find.text('Ride complete'), findsWidgets);
      await r.tap('received_by_upi');
      expect(await r.shows('One-time rides today 1 · ₹${ride.fare} received'), isTrue);

      final done = (await r.run()).rides.firstWhere((x) => x.id == ride.id);
      expect(done.status, RideStatus.completed);
      expect(done.driverPaidMark, PaymentMark.upi);

      await r.tap('back_to_todays_run');
      expect(find.byType(TodayScreen), findsOneWidget);
      await leave(tester);
    });
  }

  testWidgets('the switch turns itself off on On my way for a regular ride', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    expect((await r.switchState()).open, isTrue);

    await r.at(DateTime(2026, 11, 18, 8, 9));
    await r.openToday();
    await r.onMyWay();
    expect((await r.switchState()).open, isFalse, reason: 'On my way for a regular ride turns it off');

    // Back on Today the switch (where shown) reads off. On my way opened
    // Pickup (NavigateScreen) over the tabs: its Back returns to the shell.
    expect(find.byType(NavigateScreen), findsOneWidget);
    await r.tap('back');
    for (var i = 0; i < 20 && find.byType(NavigateScreen).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(NavigateScreen), findsNothing);
    await r.openToday();
    if (D6Robot.oneTimeSwitch.evaluate().isNotEmpty) expect(r.switchOn, isFalse);
    await leave(tester);
  });
}
