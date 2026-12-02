@Tags(['screenshots'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r1_robot.dart';
import '../helpers/r2_robot.dart';

/// Renders the D2 and R2 screens and states at phone size into
/// test/screenshots/goldens/, next to R1's, for review against the canvas.
void main() {
  Future<void> shot(WidgetTester tester, String name, {bool settle = true}) async {
    // Ride screens poll and tick, so they get a bounded settle.
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
  }

  testWidgets('R1.5 finding, R1.6 confirmed and R1.7 no driver yet', (tester) async {
    await pumpRiderApp(tester);
    final robot = R1Robot(tester);
    await robot.requestR1();
    tester.binding.scheduleFrame();
    await tester.pump(const Duration(seconds: 5)); // let the toast go
    await shot(tester, 'R1_5_home_finding_driver');
    await robot.advance();
    await shot(tester, 'R1_6_home_driver_confirmed');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R1.7 no driver yet', (tester) async {
    await pumpRiderApp(tester);
    final robot = R1Robot(tester);
    await robot.requestR1(toggle: {RidePreference.womanDriver});
    for (var round = 1; round <= FakeRiderApi.maxRounds; round++) {
      await robot.advance();
    }
    await shot(tester, 'R1_7_home_no_driver_yet');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R2.1 card states, R2.2 before and after On my way, R2.3, R2.4', (tester) async {
    final r = await R2Robot.start(tester);
    await shot(tester, 'R2.1_home_driver_confirmed', settle: false);
    await r.minutesBeforePickup(30);
    await r.openTrack();
    await shot(tester, 'R2.2_track_before_on_my_way', settle: false);
    await r.driver(r.api.driverOnMyWay);
    await shot(tester, 'R2.2_track_on_the_way', settle: false);
    await r.driver(r.api.arrive);
    await shot(tester, 'R2.2_track_arrived', settle: false);
    await r.driver(r.api.start);
    await shot(tester, 'R2.3_in_the_ride', settle: false);
    r.clock.advance(const Duration(minutes: 45));
    await r.driver(r.api.end);
    await shot(tester, 'R2.4_youre_there', settle: false);
    await r.tap('paid_by_upi');
    await r.tap('star_4');
    await r.tapText('Clean vehicle');
    await shot(tester, 'R2.4_marked_and_rated', settle: false);
    await r.tap('done');
    await shot(tester, 'R2.1_home_after_ride', settle: false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R2.1 on the way; R2.5 no-show notice', (tester) async {
    final r = await R2Robot.start(tester);
    await r.minutesBeforePickup(20);
    r.api.driverOnMyWay();
    await r.reopenHome();
    await shot(tester, 'R2.1_home_on_the_way', settle: false);
    r.api.arrive();
    r.clock.value = firstPickup.add(const Duration(minutes: 11));
    r.api.driverNoShow();
    await r.reopenHome();
    await shot(tester, 'R2.5_home_no_show', settle: false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R2.1 finding another driver', (tester) async {
    final r = await R2Robot.start(tester);
    r.api.driverGivesUp();
    await r.reopenHome();
    await shot(tester, 'R2.1_home_finding_another_driver', settle: false);
    await tester.pumpWidget(const SizedBox());
  });
}
