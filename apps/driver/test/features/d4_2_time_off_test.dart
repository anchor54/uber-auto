import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart';
import '../helpers/driver_harness.dart';

/// D4.2 Time off confirmed (spec "D4.2 Time off confirmed"; design change:
/// "Who's covering" shows live status per ride). Ravi takes Wed 18 Nov off
/// (Priya 8:30 AM, Ankit 9:50 AM) on Mon 16 Nov 21:00.
void main() {
  Future<D4Robot> onLeave(WidgetTester tester, {DateTime? to}) async {
    final r = await d4App(tester);
    await r.signIn();
    await r.takeLeave(wed18Nov, to ?? wed18Nov);
    return r;
  }

  testWidgets('title, when the riders come back, Who\'s covering with "Finding cover", the note, both buttons', (tester) async {
    final r = await onLeave(tester);
    expect(find.text('Enjoy your days off'), findsOneWidget);
    expect(await r.shows('Your riders have been told and come back to you on'), isTrue);
    expect(await r.shows("Who's covering"), isTrue);
    expect(await r.shows('Finding cover'), isTrue);
    expect(await r.shows('Priya'), isTrue);
    expect(await r.shows('Ankit'), isTrue);
    expect(await r.shows("Covers collect the fare for covered rides; you don't earn for them."), isTrue);
    await r.see(r.key('back_to_your_week'));
    expect(r.tappable('back_to_your_week'), isTrue);
    await r.see(r.key('change_or_cancel_time_off'));
    expect(r.tappable('change_or_cancel_time_off'), isTrue);
    await leave(tester);
  });

  testWidgets('leave.list: both rides finding cover, no cover yet', (tester) async {
    final r = await onLeave(tester);
    final l = (await r.leaves()).single;
    expect(l.from, wed18Nov);
    expect(l.to, wed18Nov);
    expect(l.rideCount, 2);
    for (final x in l.rides) {
      expect(isNamed(x.coverStatus, 'finding'), isTrue, reason: '${x.riderName}: ${x.coverStatus}');
      expect(x.cover, isNull);
    }
    await leave(tester);
  });

  testWidgets('a cover is picked: the row turns to "{cover} · {vehicle}" while the screen is open', (tester) async {
    final r = await onLeave(tester);
    final priya = D4Robot.leaveRide((await r.leaves()).single, 'Priya', wed18Nov);
    r.api.coverTaken(priya.rideId, 'Suresh M.');
    await r.refreshTimeOff();
    expect(await r.shows('Suresh M.'), isTrue);
    expect(find.textContaining('Finding cover'), findsWidgets, reason: "Ankit's ride is still open");
    final now = D4Robot.leaveRide((await r.leaves()).single, 'Priya', wed18Nov);
    expect(isNamed(now.coverStatus, 'covered'), isTrue);
    expect(now.cover?.name, 'Suresh M.');
    await leave(tester);
  });

  testWidgets('no cover found: the row says "No cover found"', (tester) async {
    final r = await onLeave(tester);
    final ankit = D4Robot.leaveRide((await r.leaves()).single, 'Ankit', wed18Nov);
    r.api.noCoverFound(ankit.rideId);
    await r.refreshTimeOff();
    expect(await r.shows('No cover found'), isTrue);
    expect(isNamed(D4Robot.leaveRide((await r.leaves()).single, 'Ankit', wed18Nov).coverStatus, 'no_cover'), isTrue);
    await leave(tester);
  });

  testWidgets('Back to your week goes to Your week', (tester) async {
    final r = await onLeave(tester);
    await r.tap('back_to_your_week');
    expect(D4Robot.screen('TimeOffScreen'), findsNothing);
    expect(find.text('Your week'), findsWidgets);
    await leave(tester);
  });

  testWidgets('the change sheet: a new To date, Cancel time off and "Rides already covered stay with their cover"', (tester) async {
    final r = await onLeave(tester);
    await r.tap('change_or_cancel_time_off');
    expect(await r.shows('Rides already covered stay with their cover'), isTrue);
    expect(r.key('cancel_time_off'), findsWidgets);
    expect(r.key('to'), findsWidgets);
    await leave(tester);
  });

  testWidgets('Cancel time off before any cover: both rides come back to Ravi; the leave is gone', (tester) async {
    final r = await onLeave(tester);
    await r.cancelLeaveInApp();
    expect(await r.leaves(), isEmpty);
    expect((await r.heldOn('Priya', wed18Nov))?.status, RideStatus.assigned);
    expect((await r.heldOn('Ankit', wed18Nov))?.status, RideStatus.assigned);
    await leave(tester);
  });

  testWidgets('Cancel time off after Priya\'s cover: Priya stays with Suresh, Ankit comes back', (tester) async {
    final r = await onLeave(tester);
    final priya = D4Robot.leaveRide((await r.leaves()).single, 'Priya', wed18Nov);
    r.api.coverTaken(priya.rideId, 'Suresh M.');
    await r.refreshTimeOff();
    await r.cancelLeaveInApp();
    expect(await r.heldOn('Priya', wed18Nov), isNull);
    expect((await r.heldOn('Ankit', wed18Nov))?.status, RideStatus.assigned);
    await leave(tester);
  });

  testWidgets('shorten Wed–Fri to Wed only: Thursday and Friday come back, Wednesday stays off', (tester) async {
    final r = await onLeave(tester, to: fri20Nov);
    expect((await r.leaves()).single.rideCount, 5);
    await r.shortenLeaveInApp(wed18Nov);
    final l = (await r.leaves()).single;
    expect(l.to, wed18Nov);
    expect(await r.heldOn('Ankit', thu19Nov), isNotNull);
    expect(await r.heldOn('Priya', fri20Nov), isNotNull);
    expect(await r.heldOn('Ankit', fri20Nov), isNotNull);
    expect(await r.heldOn('Priya', wed18Nov), isNull);
    await leave(tester);
  });

  testWidgets('Your week\'s Time off opens this screen again with the leave', (tester) async {
    final r = await onLeave(tester);
    await r.tap('back_to_your_week');
    await r.openTimeOff();
    expect(await r.shows('Finding cover'), isTrue);
    expect(await r.shows('Priya'), isTrue);
    await leave(tester);
  });
}
