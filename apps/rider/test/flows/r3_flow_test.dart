import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r3_robot.dart';

/// Flow R3 end to end on the demo backend, the way a rider does it (spec
/// "Rider flow (R3)" and the app-level tests): skip a ride and undo it;
/// move one date to a time Ravi can't make, confirm the other driver, see it
/// on the Schedule while next week stays; move every Wednesday for good;
/// pause two weeks and end the pause early from Home.
void main() {
  final sheet = R3Robot.screen('RideActionsSheet');

  testWidgets('skip tomorrow\'s morning ride from Home, see it in Schedule, then undo it', (tester) async {
    final r = await R3Robot.start(tester);
    await r.tap('home.skip');
    await r.waitFor(R3Robot.screen('SkipScreen'));
    await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
    final button = R3Robot.buttonStarting('Skip 1 ride');
    await r.see(button);
    await r.tapFinder(button);
    await r.settle();
    expect(find.text('Skipped. $driverName has been told.'), findsOneWidget);
    expect((await r.rideOn(thu22Oct)).status, RideStatus.skipped);

    await r.openSchedule();
    await r.openDay(thu22Oct);
    expect(find.descendant(of: sheet, matching: find.textContaining('Skipped')), findsWidgets);
    expect(find.descendant(of: sheet, matching: r.key('undo_skip')), findsOneWidget, reason: 'only the skipped morning ride');
    await r.tapFinder(r.sheetButton('undo_skip'));
    await r.settle();
    final back = await r.rideOn(thu22Oct);
    expect(back.status, RideStatus.assigned);
    expect(back.driver!.firstName, driverName);
    expect(tester.takeException(), isNull);
    await leave(tester);
  });

  testWidgets('one date to 9:30, which Ravi can\'t make: Keep, then Change anyway; next week reverts', (tester) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.openDay(wed28Oct);
    await r.tapFinder(r.sheetButton('change_time'));
    await r.waitFor(R3Robot.screen('ChangeTimeScreen'));
    await r.pickTime('09:30');
    await r.see(find.textContaining("$driverName can't make 9:30 AM on"));

    // "Keep 8:40 AM": nothing changes.
    await r.tapText('Keep 8:40 AM');
    await r.settle();
    var ride = await r.rideOn(wed28Oct);
    expect(ride.pickupAt, atTime(wed28Oct, morningTime));
    expect(ride.driver!.firstName, driverName);

    // Again, and this time "Change anyway".
    if (R3Robot.screen('ChangeTimeScreen').evaluate().isEmpty) {
      if (sheet.evaluate().isEmpty) await r.openDay(wed28Oct);
      await r.tapFinder(r.sheetButton('change_time'));
      await r.waitFor(R3Robot.screen('ChangeTimeScreen'));
    }
    await r.pickTime('09:30');
    await r.see(r.key('change_anyway'));
    await r.tap('change_anyway');
    await r.settle();
    ride = await r.rideOn(wed28Oct);
    expect(ride.pickupAt, atTime(wed28Oct, notFitTime));
    expect(ride.status, RideStatus.needsDriver);

    // Schedule shows the change: "Needs driver", 9:30 AM, "Finding another driver".
    await r.tap('tab.home');
    await r.openSchedule();
    expect(r.dayLabel(wed28Oct), contains('Needs driver'));
    await r.openDay(wed28Oct);
    expect(find.descendant(of: sheet, matching: find.textContaining('9:30 AM')), findsWidgets);
    expect(find.descendant(of: sheet, matching: find.textContaining('Finding another driver')), findsWidgets);
    await r.closeSheet();

    // Next Wednesday is still 8:40 with Ravi.
    await r.openDay(wed4Nov);
    expect(find.descendant(of: sheet, matching: find.textContaining('8:40 AM')), findsWidgets);
    expect(find.descendant(of: sheet, matching: find.textContaining(driverName)), findsWidgets);
    final next = await r.rideOn(wed4Nov);
    expect(next.pickupAt, atTime(wed4Nov, morningTime));
    expect(next.driver!.firstName, driverName);
    await leave(tester);
  });

  testWidgets('every Wednesday to 8:15 for good: all Wednesdays move, other days stay', (tester) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.see(r.key('change_times'));
    await r.tap('change_times');
    final screen = R3Robot.screen('ChangeWeekdayScreen');
    await r.waitFor(screen);
    await r.tapFinder(find.descendant(of: screen, matching: find.text('Wed')).first);
    await r.pickTime('08:15');
    await r.see(find.textContaining('can still drive you'));
    final button = R3Robot.buttonStarting('Change to 8:15 AM');
    await r.see(button);
    await r.tapFinder(button);
    await r.settle();

    for (final d in [wed28Oct, wed4Nov]) {
      final ride = await r.rideOn(d);
      expect(ride.pickupAt, atTime(d, earlierFits), reason: '$d');
      expect(ride.driver!.firstName, driverName);
    }
    expect((await r.rideOn(thu29Oct)).pickupAt, atTime(thu29Oct, morningTime));
    if (R3Robot.screen('ScheduleScreen').evaluate().isEmpty) await r.openSchedule();
    await r.openDay(wed4Nov);
    expect(find.descendant(of: sheet, matching: find.textContaining('8:15 AM')), findsWidgets);
    await leave(tester);
  });

  testWidgets('pause two weeks from Schedule, see the Paused card, end it early', (tester) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.see(r.key('pause_commute'));
    await r.tap('pause_commute');
    await r.waitFor(R3Robot.screen('PauseScreen'));
    await r.pickDate('pause_from', mon26Oct);
    await r.pickDate('back_on', mon9Nov);
    final button = R3Robot.buttonStarting('Pause ');
    await r.see(button);
    await r.tapFinder(button);
    await r.settle();
    expect((await r.rideOn(wed28Oct)).status, RideStatus.skipped);

    // Tue 27 Oct: the pause is running; Home shows the paused card.
    await r.at(DateTime(2026, 10, 27, 9));
    expect(find.text('Paused'), findsWidgets);
    expect(find.textContaining('Back on Mon 9 Nov with $driverName'), findsOneWidget);
    expect((await r.read(() => r.api.getSeries(r.seriesId))).status, SeriesStatus.paused);

    // End it early: back on Mon 2 Nov.
    await r.see(r.key('end_pause_early'));
    await r.pickDate('end_pause_early', mon2Nov);
    final confirm = R3Robot.buttonStarting('End pause');
    if (confirm.evaluate().isNotEmpty) await r.tapFinder(confirm.last);
    await r.settle();
    final back = await r.rideOn(mon2Nov);
    expect(back.status, RideStatus.assigned);
    expect(back.driver!.firstName, driverName);
    expect(isNamed((await r.rideOn(fri30Oct)).skipReason, 'pause'), isTrue, reason: 'still paused until then');
    await r.reopenHome();
    expect(find.textContaining('Back on Mon 2 Nov with $driverName'), findsOneWidget);

    // Mon 2 Nov: active again, the normal card.
    await r.at(DateTime(2026, 11, 2, 6));
    expect((await r.read(() => r.api.getSeries(r.seriesId))).status, SeriesStatus.active);
    expect(find.byType(NextRideCard), findsOneWidget);
    expect(find.textContaining('Back on'), findsNothing);
    await leave(tester);
  });

  testWidgets('the flows fit a small phone (360 x 640)', (tester) async {
    final r = await R3Robot.start(tester, size: const Size(360, 640));
    await r.openSchedule();
    await r.openDay(wed28Oct);
    await r.tapFinder(r.sheetButton('skip'));
    await r.settle();
    expect((await r.rideOn(wed28Oct)).status, RideStatus.skipped);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    await leave(tester);
  });
}
