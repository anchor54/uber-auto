import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r3_robot.dart';

/// R3.3 Change a time: one date (ChangeTimeScreen, from the day sheet) and
/// every chosen weekday (ChangeWeekdayScreen, from Schedule's "Change
/// times"). The server's preview decides: each result card ("Other tests":
/// R3.3 each result card), then "Change to {time}" or "Change anyway" /
/// "Keep {old time}". In the demo backend 08:45 and 08:15 fit Ravi's day;
/// 09:30 doesn't (he drives someone else at 09:50).
void main() {
  final oneDate = R3Robot.screen('ChangeTimeScreen');
  final weekdays = R3Robot.screen('ChangeWeekdayScreen');

  Future<R3Robot> openForDate(WidgetTester tester, DateTime day, {int index = 0}) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.openDay(day);
    await r.tapFinder(r.sheetButton('change_time', index: index));
    await r.waitFor(oneDate);
    return r;
  }

  Future<R3Robot> openForWeekdays(WidgetTester tester) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.see(r.key('change_times'));
    await r.tap('change_times');
    await r.waitFor(weekdays);
    return r;
  }

  /// Taps the weekday chip [label] ("Wed") on the weekday screen.
  Future<void> chooseDay(R3Robot r, String label) => r.tapFinder(find.descendant(of: weekdays, matching: find.text(label)).first);

  group('R3.3 one date', () {
    testWidgets('"Change a time", "Just Wed 28 Oct", "Pick me up at"; no result before a time is chosen', (tester) async {
      final r = await openForDate(tester, wed28Oct);
      expect(find.text('Change a time'), findsOneWidget);
      expect(find.textContaining('Just Wed 28 Oct'), findsOneWidget);
      expect(find.text('Pick me up at'), findsOneWidget);
      expect(find.textContaining('can still drive you'), findsNothing);
      expect(find.textContaining("can't make"), findsNothing);
      expect(R3Robot.buttonStarting('Change to'), findsNothing);
      await leave(tester);
    });

    testWidgets('a time that fits: green card, the cutoff note, "Change to 8:45 AM" moves only that date', (tester) async {
      final r = await openForDate(tester, wed28Oct);
      await r.pickTime('08:45');
      await r.see(find.textContaining('can still drive you'));
      expect(find.text("$driverName can still drive you. We'll let him know."), findsOneWidget);
      await r.see(find.textContaining('Changes are allowed until 1 hour before pickup.'));
      expect(find.textContaining('Changes are allowed until 1 hour before pickup.'), findsOneWidget);
      final button = R3Robot.buttonStarting('Change to 8:45 AM');
      await r.see(button);
      expect(r.tappable(button), isTrue);
      expect(r.key('change_anyway'), findsNothing);
      await r.tapFinder(button);
      await r.settle();
      expect(oneDate, findsNothing);

      final moved = await r.rideOn(wed28Oct);
      expect(moved.pickupAt, atTime(wed28Oct, fitsTime));
      expect(moved.driver!.firstName, driverName);
      expect(moved.riderChanged, isTrue);
      expect((await r.rideOn(wed4Nov)).pickupAt, atTime(wed4Nov, morningTime), reason: 'next week is untouched');
      await leave(tester);
    });

    testWidgets("a time that doesn't fit: the orange card for one date, Change anyway and Keep 8:40 AM", (tester) async {
      final r = await openForDate(tester, wed28Oct);
      await r.pickTime('09:30');
      final warning = find.textContaining("$driverName can't make 9:30 AM on");
      await r.see(warning);
      expect(warning, findsOneWidget);
      expect(find.textContaining('28 Oct'), findsWidgets);
      expect(find.textContaining("We'll find another driver for that ride. $driverName stays your driver on other days."), findsOneWidget);
      await r.see(r.key('change_anyway'));
      expect(r.key('change_anyway'), findsOneWidget);
      expect(find.text('Keep 8:40 AM'), findsOneWidget);
      expect(R3Robot.buttonStarting('Change to'), findsNothing);
      await leave(tester);
    });

    testWidgets('"Keep 8:40 AM" changes nothing', (tester) async {
      final r = await openForDate(tester, wed28Oct);
      await r.pickTime('09:30');
      await r.see(find.text('Keep 8:40 AM'));
      await r.tapText('Keep 8:40 AM');
      await r.settle();
      final same = await r.rideOn(wed28Oct);
      expect(same.pickupAt, atTime(wed28Oct, morningTime));
      expect(same.status, RideStatus.assigned);
      expect(same.driver!.firstName, driverName);
      await leave(tester);
    });

    testWidgets('"Change anyway": the date moves and needs a driver; Ravi keeps next week', (tester) async {
      final r = await openForDate(tester, wed28Oct);
      await r.pickTime('09:30');
      await r.see(r.key('change_anyway'));
      await r.tap('change_anyway');
      await r.settle();
      final moved = await r.rideOn(wed28Oct);
      expect(moved.pickupAt, atTime(wed28Oct, notFitTime));
      expect(moved.status, RideStatus.needsDriver);
      expect(moved.driver, isNull);
      final next = await r.rideOn(wed4Nov);
      expect(next.pickupAt, atTime(wed4Nov, morningTime));
      expect(next.driver!.firstName, driverName);
      await leave(tester);
    });

    testWidgets('the return ride of a date changes on its own', (tester) async {
      final r = await openForDate(tester, wed28Oct, index: -1);
      await r.pickTime('18:45');
      final button = R3Robot.buttonStarting('Change to 6:45 PM');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      expect((await r.rideOn(wed28Oct, RideDirection.returnLeg)).pickupAt, DateTime(2026, 10, 28, 18, 45));
      expect((await r.rideOn(wed28Oct)).pickupAt, atTime(wed28Oct, morningTime));
      await leave(tester);
    });
  });

  group('R3.3 every weekday', () {
    testWidgets('"Every" with the series\' weekday chips and Morning / Return', (tester) async {
      await openForWeekdays(tester);
      expect(find.text('Change a time'), findsOneWidget);
      for (final d in ['Mon', 'Tue', 'Wed', 'Thu', 'Fri']) {
        expect(find.descendant(of: weekdays, matching: find.text(d)), findsWidgets, reason: d);
      }
      expect(find.descendant(of: weekdays, matching: find.text('Sat')), findsNothing, reason: 'only the series\' weekdays');
      expect(find.descendant(of: weekdays, matching: find.text('Morning')), findsWidgets);
      expect(find.descendant(of: weekdays, matching: find.text('Return')), findsWidgets);
      await leave(tester);
    });

    testWidgets('every Wednesday at 8:15 fits: the green card, from Wed 28 Oct; "Change to 8:15 AM" moves them all', (tester) async {
      final r = await openForWeekdays(tester);
      await chooseDay(r, 'Wed');
      await r.pickTime('08:15');
      await r.see(find.textContaining('can still drive you'));
      expect(find.textContaining("$driverName can still drive you. We'll let him know."), findsWidgets);
      await r.see(find.textContaining('From'));
      expect(find.textContaining('28 Oct'), findsWidgets, reason: '"From {first affected date}"');
      final button = R3Robot.buttonStarting('Change to 8:15 AM');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();

      final s = await r.read(() => r.api.getSeries(r.seriesId));
      final wed = s.slotFor(3, RideDirection.outbound)!;
      expect(wed.pickupTime, earlierFits);
      expect(wed.driver!.firstName, driverName);
      expect((await r.rideOn(wed28Oct)).pickupAt, atTime(wed28Oct, earlierFits));
      expect((await r.rideOn(wed4Nov)).pickupAt, atTime(wed4Nov, earlierFits));
      expect((await r.rideOn(thu29Oct)).pickupAt, atTime(thu29Oct, morningTime));
      await leave(tester);
    });

    testWidgets("every Wednesday at 9:30 doesn't fit: the weekday card names the other days that stay", (tester) async {
      final r = await openForWeekdays(tester);
      await chooseDay(r, 'Wed');
      await r.pickTime('09:30');
      final warning = find.textContaining("$driverName can't make 9:30 AM on Wednesdays");
      await r.see(warning);
      expect(warning, findsOneWidget);
      expect(find.textContaining("We'll find a new regular driver for Wednesdays."), findsOneWidget);
      expect(find.textContaining('stay with $driverName'), findsOneWidget);
      expect(r.key('change_anyway'), findsOneWidget);
      expect(find.text('Keep 8:40 AM'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('"Change anyway" for Wednesdays: the slot looks for a new driver; other days keep Ravi', (tester) async {
      final r = await openForWeekdays(tester);
      await chooseDay(r, 'Wed');
      await r.pickTime('09:30');
      await r.see(r.key('change_anyway'));
      await r.tap('change_anyway');
      await r.settle();
      final s = await r.read(() => r.api.getSeries(r.seriesId));
      final wed = s.slotFor(3, RideDirection.outbound)!;
      expect(wed.pickupTime, notFitTime);
      expect(wed.driver, isNull);
      expect(wed.findingDriver, isTrue);
      expect(s.slotFor(1, RideDirection.outbound)!.driver!.firstName, driverName);
      expect(s.slotFor(3, RideDirection.returnLeg)!.driver!.firstName, driverName);
      final ride = await r.rideOn(wed28Oct);
      expect(ride.status, RideStatus.needsDriver);
      expect(ride.pickupAt, atTime(wed28Oct, notFitTime));
      await leave(tester);
    });

    testWidgets('several weekdays: one result line per weekday; both change', (tester) async {
      final r = await openForWeekdays(tester);
      await chooseDay(r, 'Mon');
      await chooseDay(r, 'Fri');
      await r.pickTime('08:15');
      await r.see(find.textContaining('can still drive you'));
      final button = R3Robot.buttonStarting('Change to 8:15 AM');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      final s = await r.read(() => r.api.getSeries(r.seriesId));
      expect(s.slotFor(1, RideDirection.outbound)!.pickupTime, earlierFits);
      expect(s.slotFor(5, RideDirection.outbound)!.pickupTime, earlierFits);
      expect(s.slotFor(3, RideDirection.outbound)!.pickupTime, morningTime);
      await leave(tester);
    });

    testWidgets('the return leg: Return chosen, every Friday at 7:00 PM', (tester) async {
      final r = await openForWeekdays(tester);
      await chooseDay(r, 'Fri');
      await r.tapFinder(find.descendant(of: weekdays, matching: find.text('Return')).first);
      await r.pickTime('19:00');
      final button = R3Robot.buttonStarting('Change to 7:00 PM');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      final s = await r.read(() => r.api.getSeries(r.seriesId));
      expect(s.slotFor(5, RideDirection.returnLeg)!.pickupTime, 1140);
      expect(s.slotFor(5, RideDirection.outbound)!.pickupTime, morningTime);
      await leave(tester);
    });
  });
}
