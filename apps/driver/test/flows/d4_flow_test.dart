import 'package:driver/core/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart';
import '../helpers/driver_harness.dart';

/// Flow D4 on the demo backend (spec "How it works end to end" and the
/// app-level test "the driver app takes a day off and watches the cover
/// status change from 'Finding cover' to 'Suresh M.'"). Mon 16 Nov 21:00;
/// Ravi drives Priya Mon/Wed/Fri 8:30 AM and Ankit every weekday 9:50 AM.
void main() {
  const sizes = {
    'small phone 360x640': Size(360, 640),
    'iPhone 14 390x844': Size(390, 844),
  };

  for (final entry in sizes.entries) {
    testWidgets('3 days off → rides offered → covers show → cancel: uncovered rides come back, on ${entry.key}', (tester) async {
      final r = await d4App(tester, size: entry.value);
      await r.signIn();

      // D4.1: Wed 18 – Fri 20, five rides.
      await r.openAddLeave();
      await r.chooseDates(wed18Nov, fri20Nov);
      expect(await r.shows('5 rides need a cover'), isTrue);
      await r.tapFinder(r.takeButton.first);
      await r.waitFor(D4Robot.screen('TimeOffScreen'));
      expect(find.text('Enjoy your days off'), findsOneWidget);

      // Every ride is offered to other drivers: Ravi no longer holds them.
      final l = (await r.leaves()).single;
      expect(l.rideCount, 5);
      expect(l.rides.every((x) => isNamed(x.coverStatus, 'finding')), isTrue);
      for (final day in [wed18Nov, thu19Nov, fri20Nov]) {
        expect(await r.heldOn('Ankit', day), isNull, reason: 'Ankit $day');
      }
      expect(await r.heldOn('Priya', mon23Nov), isNotNull, reason: 'leave touches only its dates');
      expect(await r.shows('Finding cover'), isTrue);

      // Covers are picked for Priya's Wednesday and Ankit's Thursday; nobody
      // fits Ankit's Wednesday.
      final priyaWed = D4Robot.leaveRide(l, 'Priya', wed18Nov);
      final ankitThu = D4Robot.leaveRide(l, 'Ankit', thu19Nov);
      final ankitWed = D4Robot.leaveRide(l, 'Ankit', wed18Nov);
      r.api.coverTaken(priyaWed.rideId, 'Suresh M.');
      r.api.coverTaken(ankitThu.rideId, 'Meena R.');
      r.api.noCoverFound(ankitWed.rideId);
      await r.refreshTimeOff();
      expect(await r.shows('Suresh M.'), isTrue);
      expect(await r.shows('No cover found'), isTrue);
      final now = (await r.leaves()).single;
      expect(isNamed(D4Robot.leaveRide(now, 'Priya', wed18Nov).coverStatus, 'covered'), isTrue);
      expect(D4Robot.leaveRide(now, 'Ankit', thu19Nov).cover?.name, 'Meena R.');
      expect(isNamed(D4Robot.leaveRide(now, 'Ankit', wed18Nov).coverStatus, 'no_cover'), isTrue);

      // Cancel: the two still finding cover (Priya Fri, Ankit Fri) come back;
      // the covered ones stay with their covers; the failed one stays failed.
      await r.cancelLeaveInApp();
      expect(await r.leaves(), isEmpty);
      expect((await r.heldOn('Priya', fri20Nov))?.status, RideStatus.assigned);
      expect((await r.heldOn('Ankit', fri20Nov))?.status, RideStatus.assigned);
      expect(await r.heldOn('Priya', wed18Nov), isNull);
      expect(await r.heldOn('Ankit', thu19Nov), isNull);
      expect(await r.heldOn('Ankit', wed18Nov), isNull);
      await leave(tester);
    });
  }

  testWidgets('cancel leave before any cover: every ride comes back; the leave can be taken again', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.takeLeave(wed18Nov, thu19Nov);
    expect(await r.heldOn('Priya', wed18Nov), isNull);
    await r.cancelLeaveInApp();
    for (final (rider, day) in [('Priya', wed18Nov), ('Ankit', wed18Nov), ('Ankit', thu19Nov)]) {
      expect((await r.heldOn(rider, day))?.status, RideStatus.assigned, reason: '$rider $day');
    }
    final again = await r.read(() => r.api.addLeave(from: wed18Nov, to: wed18Nov));
    expect(again.rideCount, 2);
    await leave(tester);
  });

  testWidgets('release Wednesdays: Your regular days → ⋯ → Stop driving Priya on Wednesdays → Stop Wednesdays', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    final wed = await r.slot('Priya', 3);
    final preview = await r.read(() => r.api.releaseSlotPreview(wed.slotId));
    expect(preview.rides.map((x) => x.date), containsAll([wed18Nov, wed25Nov]));
    expect(preview.rides.every((x) => x.riderFirstName == 'Priya'), isTrue);

    await r.openRelease(wed.slotId, 'Priya', 'Wednesday');
    await r.tap('stop_wednesdays');
    await r.settle();
    expect(D4Robot.screen('ReleaseSlotScreen'), findsNothing);

    final held = await r.held();
    expect(held.where((x) => x.riderFirstName == 'Priya' && x.date.weekday == 3), isEmpty);
    expect(held.where((x) => x.riderFirstName == 'Priya' && x.date.weekday == 1), isNotEmpty);
    expect(held.where((x) => x.riderFirstName == 'Priya' && x.date.weekday == 5), isNotEmpty);
    expect(held.where((x) => x.riderFirstName == 'Ankit' && x.date.weekday == 3), isNotEmpty);
    expect(await r.errorCode(() => r.api.releaseSlot(wed.slotId)), anyOf('not_your_slot', 'not_found'),
        reason: 'not his slot any more');
    await leave(tester);
  });

  testWidgets('change day off SUN → FRI: preview, Change day off; Fridays go, the rest stay', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    final preview = await r.read(() => r.api.dayOffPreview(5));
    expect(preview.slots.map((s) => s.weekday).toSet(), {5});
    expect(preview.slots, hasLength(2), reason: "Priya's and Ankit's Friday");

    await r.chooseDayOff('Fri');
    expect(await r.shows("You'll stop driving:"), isTrue);
    await r.tap('change_day_off');
    await r.settle();
    expect((await r.regularDays()).dayOff, 5);
    final held = await r.held();
    expect(held.where((x) => x.date.weekday == 5), isEmpty);
    expect(held.where((x) => x.date.weekday == 3 && x.riderFirstName == 'Priya'), isNotEmpty);
    expect(await r.shows('Weekly day off: '), isTrue);
    await leave(tester);
  });
}
