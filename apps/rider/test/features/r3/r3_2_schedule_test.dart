import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r3_robot.dart';

/// R3.2 Schedule and its day sheet (RideActionsSheet): the month with
/// arrows (this month and the next two), each day style, the legend, "This
/// month", Pause commute / Change times, the pause banner, and the per-ride
/// Skip / Undo skip / Change time with the 1-hour cutoff ("Other tests":
/// R3.2 each day style and the day sheet).
void main() {
  final sheet = R3Robot.screen('RideActionsSheet');

  group('R3.2 Schedule', () {
    testWidgets('title, month, legend without Holiday, This month card and the two buttons', (tester) async {
      final r = await R3Robot.start(tester);
      await r.openSchedule();
      expect(find.text('Schedule'), findsWidgets);
      expect(find.text('October 2026'), findsOneWidget);
      for (final word in ['Ridden', 'Booked', 'Skipped', 'Paused', 'Needs driver', 'Missed']) {
        await r.see(find.text(word));
        expect(find.text(word), findsWidgets, reason: 'legend: $word');
      }
      expect(find.text('Holiday'), findsNothing);
      await r.see(find.text('This month'));
      expect(find.textContaining('Rides taken'), findsOneWidget);
      expect(find.textContaining('Rides skipped'), findsOneWidget);
      expect(find.textContaining('Days skipped'), findsNothing);
      expect(find.textContaining('Paid to your driver'), findsOneWidget);
      await r.see(r.key('pause_commute'));
      expect(r.key('pause_commute'), findsOneWidget);
      expect(r.key('change_times'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('Home\'s "Full schedule" opens it too', (tester) async {
      final r = await R3Robot.start(tester);
      await r.tap('home.fullSchedule');
      await r.waitFor(R3Robot.screen('ScheduleScreen'));
      await leave(tester);
    });

    testWidgets('month arrows: this month and the next two only', (tester) async {
      final r = await R3Robot.start(tester);
      await r.openSchedule();
      expect(r.tappable(r.key('previous_month')), isFalse, reason: 'no months before this one');
      await r.tap('next_month');
      expect(find.text('November 2026'), findsOneWidget);
      await r.tap('next_month');
      expect(find.text('December 2026'), findsOneWidget);
      expect(r.tappable(r.key('next_month')), isFalse, reason: 'two months ahead at most');
      await r.tap('previous_month');
      expect(find.text('November 2026'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('"Rides skipped" counts the skipped rides of the month', (tester) async {
      final r = await R3Robot.start(tester);
      final a = await r.rideOn(wed28Oct);
      final b = await r.rideOn(wed28Oct, RideDirection.returnLeg);
      await r.read(() => r.api.skipRides([a.id, b.id]));
      await r.openSchedule();
      await r.see(find.textContaining('Rides skipped'));
      expect(r.rowShows('Rides skipped', '2'), isTrue);
      await leave(tester);
    });

    testWidgets('each day style: Ridden, Missed, Needs driver, Skipped, Booked, Paused, today', (tester) async {
      final r = await R3Robot.start(tester);
      final api = r.api;
      // Mon 26 Oct: Ravi gives both rides up. Tue 27 Oct: both skipped.
      // Thu 29 Oct: paused (back on Fri 30 Oct). Wed 28 Oct: booked.
      for (final d in [RideDirection.outbound, RideDirection.returnLeg]) {
        api.driverGivesUp(rideId: (await r.rideOn(mon26Oct, d)).id);
      }
      final tue = [for (final d in [RideDirection.outbound, RideDirection.returnLeg]) (await r.rideOn(tue27Oct, d)).id];
      await r.read(() => api.skipRides(tue));
      await r.read(() => api.pause(r.seriesId, from: thu29Oct, backOn: fri30Oct));
      // Thu 22 Oct: both rides ridden.
      final morning = (await r.rideOn(thu22Oct)).id;
      final evening = (await r.rideOn(thu22Oct, RideDirection.returnLeg)).id;
      r.clock.value = DateTime(2026, 10, 22, 8, 20);
      api
        ..driverOnMyWay(rideId: morning)
        ..arrive(rideId: morning)
        ..start(rideId: morning);
      r.clock.value = DateTime(2026, 10, 22, 9, 10);
      api.end(rideId: morning);
      r.clock.value = DateTime(2026, 10, 22, 18, 10);
      api
        ..driverOnMyWay(rideId: evening)
        ..arrive(rideId: evening)
        ..start(rideId: evening);
      r.clock.value = DateTime(2026, 10, 22, 19, 0);
      api.end(rideId: evening);
      // Sat 24 Oct: Fri 23 Oct's rides went by with nobody on the way: missed.
      await r.at(DateTime(2026, 10, 24, 12));
      await r.openSchedule();

      expect(r.dayLabel(thu22Oct), contains('Ridden'));
      expect(r.dayLabel(fri23Oct), contains('Missed'));
      expect(r.dayLabel(mon26Oct), contains('Needs driver'));
      expect(r.dayLabel(tue27Oct), contains('Skipped'));
      expect(r.dayLabel(wed28Oct), contains('Booked'));
      expect(r.dayLabel(thu29Oct), contains('Paused'));
      expect(r.dayLabel(DateTime(2026, 10, 24)), contains('Today'));
      await leave(tester);
    });

    testWidgets('the day sheet: the date, each ride with time, driver and state, and its buttons', (tester) async {
      final r = await R3Robot.start(tester);
      await r.openSchedule();
      await r.openDay(wed28Oct);
      Finder inSheet(Finder f) => find.descendant(of: sheet, matching: f);
      expect(inSheet(find.textContaining('28 Oct')), findsWidgets);
      expect(inSheet(find.textContaining('8:40 AM')), findsWidgets);
      expect(inSheet(find.textContaining('6:30 PM')), findsWidgets);
      expect(inSheet(find.textContaining(driverName)), findsWidgets);
      expect(inSheet(find.textContaining('Driver confirmed')), findsWidgets);
      expect(inSheet(r.key('skip')), findsNWidgets(2));
      expect(inSheet(r.key('change_time')), findsNWidgets(2));
      expect(inSheet(r.key('undo_skip')), findsNothing);
      await leave(tester);
    });

    testWidgets('Skip in the sheet skips that ride; Undo skip brings it back with Ravi', (tester) async {
      final r = await R3Robot.start(tester);
      await r.openSchedule();
      await r.openDay(wed28Oct);
      await r.tapFinder(r.sheetButton('skip'));
      await r.settle();
      expect((await r.rideOn(wed28Oct)).status, RideStatus.skipped);
      expect((await r.rideOn(wed28Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
      if (sheet.evaluate().isEmpty) await r.openDay(wed28Oct);
      expect(find.descendant(of: sheet, matching: find.textContaining('Skipped')), findsWidgets);
      await r.tapFinder(r.sheetButton('undo_skip'));
      await r.settle();
      final back = await r.rideOn(wed28Oct);
      expect(back.status, RideStatus.assigned);
      expect(back.driver!.firstName, driverName);
      await leave(tester);
    });

    testWidgets('a day with both rides skipped turns Skipped in the grid', (tester) async {
      final r = await R3Robot.start(tester);
      final ids = [for (final d in [RideDirection.outbound, RideDirection.returnLeg]) (await r.rideOn(wed28Oct, d)).id];
      await r.openSchedule();
      expect(r.dayLabel(wed28Oct), contains('Booked'));
      await r.read(() => r.api.skipRides(ids));
      await r.tap('tab.home');
      await r.openSchedule();
      expect(r.dayLabel(wed28Oct), contains('Skipped'));
      await leave(tester);
    });

    testWidgets('past the cutoff the sheet greys Skip and Change time with "Too close to pickup"', (tester) async {
      final r = await R3Robot.start(tester);
      await r.at(DateTime(2026, 10, 22, 7, 45)); // 8:40's cutoff was 7:40
      await r.openSchedule();
      await r.openDay(thu22Oct);
      expect(find.descendant(of: sheet, matching: find.text('Too close to pickup')), findsWidgets);
      expect(r.tappable(r.sheetButton('skip')), isFalse);
      expect(r.tappable(r.sheetButton('change_time')), isFalse);
      expect(r.tappable(r.sheetButton('skip', index: -1)), isTrue, reason: 'the 6:30 PM return is still open');
      expect(r.tappable(r.sheetButton('change_time', index: -1)), isTrue);
      await leave(tester);
    });

    testWidgets('a past date shows the outcome only, no buttons', (tester) async {
      final r = await R3Robot.start(tester);
      final id = (await r.rideOn(thu22Oct)).id;
      r.clock.value = DateTime(2026, 10, 22, 8, 20);
      r.api
        ..driverOnMyWay(rideId: id)
        ..arrive(rideId: id)
        ..start(rideId: id);
      r.clock.value = DateTime(2026, 10, 22, 9, 10);
      r.api.end(rideId: id);
      await r.at(DateTime(2026, 10, 23, 12));
      await r.openSchedule();
      await r.openDay(thu22Oct);
      expect(find.descendant(of: sheet, matching: find.textContaining('Completed')), findsWidgets);
      expect(find.descendant(of: sheet, matching: r.key('skip')), findsNothing);
      expect(find.descendant(of: sheet, matching: r.key('change_time')), findsNothing);
      await leave(tester);
    });

    testWidgets('a scheduled pause: banner "Paused {from} – {back on − 1}" with Change and Cancel pause', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: mon26Oct, backOn: mon2Nov));
      await r.openSchedule();
      final banner = find.textContaining(RegExp(r'^Paused .*26 Oct.*1 Nov'));
      await r.see(banner);
      expect(banner, findsOneWidget);
      expect(r.key('change'), findsOneWidget);
      expect(r.key('cancel_pause'), findsOneWidget);
      expect(r.key('end_early'), findsNothing, reason: 'not started yet');
      expect(r.dayLabel(tue27Oct), contains('Paused'));
      await leave(tester);
    });

    testWidgets('a running pause: the banner offers End early instead of Cancel pause', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: mon26Oct, backOn: mon2Nov));
      await r.at(DateTime(2026, 10, 27, 9));
      await r.openSchedule();
      await r.see(r.key('end_early'));
      expect(r.key('end_early'), findsOneWidget);
      expect(r.key('cancel_pause'), findsNothing);
      await leave(tester);
    });

    testWidgets('Cancel pause on the banner cancels it; the rides are booked again', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: mon26Oct, backOn: mon2Nov));
      await r.openSchedule();
      await r.tap('cancel_pause');
      // A confirmation, if the app asks one, is confirmed with its own "Cancel pause".
      final confirm = r.key('cancel_pause');
      if (confirm.evaluate().length > 1) await r.tapFinder(confirm.last);
      await r.settle();
      expect((await r.read(() => r.api.getSeries(r.seriesId))).pause, isNull);
      expect((await r.rideOn(tue27Oct)).status, RideStatus.assigned);
      await leave(tester);
    });
  });
}
