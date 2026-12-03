import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart';
import '../helpers/driver_harness.dart';

/// D4.3 Your regular days (spec "D4.3 Your regular days (new)"): riders and
/// slots, the weekly day off (SUN), "Stop driving {rider} on {weekday}s"
/// with its confirm, and the day-off change with its preview. Both apply at
/// once. Mon 16 Nov 21:00.
void main() {
  testWidgets('title, weekly day off with Change, a card per rider with route and weekday rows', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    expect(find.text('Your regular days'), findsWidgets);
    expect(await r.shows('Weekly day off: '), isTrue);
    expect(r.key('change'), findsOneWidget);
    expect(await r.shows('Priya'), isTrue);
    expect(await r.shows('Koramangala → Whitefield'), isTrue);
    expect(await r.shows(minutes12(8 * 60 + 30)), isTrue);
    expect(await r.shows('Ankit'), isTrue);
    final wed = await r.slot('Priya', 3);
    await r.see(r.key('more.${wed.slotId}'));
    expect(r.key('more.${wed.slotId}'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('regular_days: Priya Mon/Wed/Fri 8:30, Ankit Mon–Fri 9:50, day off Sunday', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    final d = await r.regularDays();
    expect(d.dayOff, 7);
    final priya = d.riders.firstWhere((x) => x.firstName == 'Priya');
    expect({for (final s in priya.slots) if (s.direction == RideDirection.outbound) s.weekday}, {1, 3, 5});
    expect(priya.slots.every((s) => s.pickupTime == 8 * 60 + 30), isTrue);
    final ankit = d.riders.firstWhere((x) => x.firstName == 'Ankit');
    expect({for (final s in ankit.slots) s.weekday}, {1, 2, 3, 4, 5});
    await leave(tester);
  });

  testWidgets('⋯ → Stop driving Priya on Wednesdays: the confirm with Stop Wednesdays and Keep', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    final wed = await r.slot('Priya', 3);
    await r.openRelease(wed.slotId, 'Priya', 'Wednesday');
    expect(await r.shows("From now on Priya's Wednesday rides go to another driver. Your other days with Priya stay."), isTrue);
    await r.see(r.key('stop_wednesdays'));
    expect(r.tappable('stop_wednesdays'), isTrue);
    expect(r.key('keep'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Keep changes nothing', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    final wed = await r.slot('Priya', 3);
    await r.openRelease(wed.slotId, 'Priya', 'Wednesday');
    await r.tap('keep');
    expect(D4Robot.screen('ReleaseSlotScreen'), findsNothing);
    expect((await r.slot('Priya', 3)).slotId, wed.slotId);
    expect(await r.heldOn('Priya', wed18Nov), isNotNull);
    await leave(tester);
  });

  testWidgets('Stop Wednesdays: the slot goes, Wednesday rides leave the run, Mon and Fri stay', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    final wed = await r.slot('Priya', 3);
    await r.openRelease(wed.slotId, 'Priya', 'Wednesday');
    await r.tap('stop_wednesdays');
    await r.settle();
    final d = await r.regularDays();
    final priya = d.riders.firstWhere((x) => x.firstName == 'Priya');
    expect(priya.slots.any((s) => s.weekday == 3), isFalse);
    expect(await r.heldOn('Priya', wed18Nov), isNull);
    expect(await r.heldOn('Priya', wed25Nov), isNull);
    expect(await r.heldOn('Priya', fri20Nov), isNotNull);
    expect(await r.heldOn('Priya', mon23Nov), isNotNull);
    expect(await r.heldOn('Ankit', wed18Nov), isNotNull, reason: 'only Priya\'s Wednesday');
    await leave(tester);
  });

  testWidgets('Change → Fri: the preview names Priya and Ankit; Change day off and Cancel', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    await r.chooseDayOff('Fri');
    expect(await r.shows("You'll stop driving:"), isTrue);
    expect(find.textContaining('Priya'), findsWidgets);
    expect(find.textContaining('Ankit'), findsWidgets);
    expect(await r.shows("We'll find them new drivers."), isTrue);
    expect(r.key('change_day_off'), findsOneWidget);
    expect(r.key('cancel'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Cancel keeps Sunday and every Friday', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    await r.chooseDayOff('Fri');
    await r.tap('cancel');
    expect((await r.regularDays()).dayOff, 7);
    expect(await r.heldOn('Priya', fri20Nov), isNotNull);
    await leave(tester);
  });

  testWidgets('Change day off to Friday: day off FRI, Friday slots and rides go, other days stay', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openRegularDays();
    await r.chooseDayOff('Fri');
    await r.tap('change_day_off');
    await r.settle();
    final d = await r.regularDays();
    expect(d.dayOff, 5);
    for (final rider in d.riders) {
      expect(rider.slots.any((s) => s.weekday == 5), isFalse, reason: rider.name);
    }
    expect(await r.heldOn('Priya', fri20Nov), isNull);
    expect(await r.heldOn('Ankit', fri20Nov), isNull);
    expect(await r.heldOn('Priya', wed18Nov), isNotNull);
    expect(await r.heldOn('Ankit', thu19Nov), isNotNull);
    await leave(tester);
  });

  testWidgets('a day off with no rides (Sat): nothing to stop', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    final p = await r.read(() => r.api.dayOffPreview(6));
    expect(p.slots, isEmpty);
    await r.openRegularDays();
    await r.chooseDayOff('Sat');
    expect(find.textContaining("You'll stop driving:"), findsNothing);
    await leave(tester);
  });
}
