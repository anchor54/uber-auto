import 'package:driver/core/models.dart';
import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart';
import '../helpers/driver_harness.dart';

/// D4.1 Take time off (spec "D4.1 Take time off"; design change: no leave
/// allowance, "We'll offer each of these rides to other drivers now").
/// Mon 16 Nov 21:00; Ravi drives Priya Mon/Wed/Fri 8:30 AM and Ankit every
/// weekday 9:50 AM.
void main() {
  testWidgets('title, the promise, From and To, the note; Take is disabled until dates are chosen', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openAddLeave();
    expect(find.text('Take time off'), findsWidgets);
    expect(find.text("We'll offer each of these rides to other drivers now, and tell your riders."), findsOneWidget);
    expect(find.text('From'), findsWidgets);
    expect(find.text('To'), findsWidgets);
    expect(r.key('from'), findsOneWidget);
    expect(r.key('to'), findsOneWidget);
    expect(find.textContaining('Days off this month'), findsNothing, reason: 'no leave allowance in the POC');
    expect(find.textContaining('Cover days used'), findsNothing);
    expect(r.takeButton, findsOneWidget);
    expect(r.enabled(r.takeButton), isFalse);
    expect(r.key('back'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Wed 18 Nov: "2 rides need a cover", one row per rider with their times; Take 1 day off', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openAddLeave();
    await r.chooseDates(wed18Nov, wed18Nov);
    expect(await r.shows('Rides affected'), isTrue);
    expect(await r.shows('2 rides need a cover'), isTrue);
    expect(await r.shows('Priya'), isTrue);
    expect(await r.shows(minutes12(8 * 60 + 30)), isTrue);
    expect(await r.shows('Ankit'), isTrue);
    expect(await r.shows(minutes12(9 * 60 + 50)), isTrue);
    expect(await r.shows('Covers drive your riders on these days and collect the fare directly. Your riders come back to you after.'), isTrue);
    expect(r.enabled(r.takeButton), isTrue);
    expect(tester.widget<PrimaryButton>(r.takeButton.first).label, startsWith('Take 1 day'));
    await leave(tester);
  });

  testWidgets('Wed 18 – Fri 20: 5 rides, Priya 2 and Ankit 3; "Take 3 days off"', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openAddLeave();
    await r.chooseDates(wed18Nov, fri20Nov);
    expect(await r.shows('5 rides need a cover'), isTrue);
    expect(await r.shows('2 rides'), isTrue, reason: 'Priya: "2 rides · 8:30 AM"');
    expect(await r.shows('3 rides'), isTrue, reason: 'Ankit: "3 rides · 9:50 AM"');
    expect(tester.widget<PrimaryButton>(r.takeButton.first).label, 'Take 3 days off');
    expect(r.key('take_3_days_off'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a weekend with no rides: no rider rows, and Take 2 days off still works', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.openAddLeave();
    await r.chooseDates(sat21Nov, sun22Nov);
    await r.settle();
    expect(find.textContaining('Priya'), findsNothing);
    expect(find.textContaining('Ankit'), findsNothing);
    expect(r.enabled(r.takeButton), isTrue);
    await r.tapFinder(r.takeButton.first);
    await r.waitFor(D4Robot.screen('TimeOffScreen'));
    final leaves = await r.leaves();
    expect(leaves, hasLength(1));
    expect(leaves.single.rideCount, 0);
    await leave(tester);
  });

  testWidgets('confirming hands the rides over: they leave Ravi\'s run, Friday stays', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.takeLeave(wed18Nov, wed18Nov);
    expect(await r.heldOn('Priya', wed18Nov), isNull);
    expect(await r.heldOn('Ankit', wed18Nov), isNull);
    expect(await r.heldOn('Priya', fri20Nov), isNotNull);
    expect(await r.heldOn('Ankit', thu19Nov), isNotNull);
    await leave(tester);
  });

  testWidgets('an overlap shows "You already have time off on …" and adds nothing', (tester) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.read(() => r.api.addLeave(from: wed18Nov, to: thu19Nov));
    await r.openAddLeave();
    await r.chooseDates(thu19Nov, fri20Nov);
    if (r.enabled(r.takeButton)) await r.tapFinder(r.takeButton.first);
    expect(await r.shows('You already have time off on'), isTrue);
    expect(await r.leaves(), hasLength(1));
    expect(await r.heldOn('Priya', fri20Nov), isNotNull);
    await leave(tester);
  });

  testWidgets('a ride already on the way is left out of the preview', (tester) async {
    final r = await d4App(tester, now: DateTime(2026, 11, 18, 8, 0));
    await r.signIn();
    final priya = (await r.heldOn('Priya', wed18Nov))!;
    await r.read(() => r.api.onMyWay(priya.id));
    final p = await r.read(() => r.api.leavePreview(from: wed18Nov, to: wed18Nov));
    expect(p.rideCount, 1);
    expect(p.rides.single.riderName, startsWith('Ankit'));
    expect((await r.rideNow(priya.id))!.status, RideStatus.onTheWay);
    await leave(tester);
  });
}
