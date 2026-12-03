import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r3_robot.dart';

/// R3.5 Home: the paused card ("Other tests": R3.5 paused card). While a
/// pause runs, the series card shows a grey "Paused" chip, "Back on {weekday}
/// {date} with {driver}", "End pause early" (a date picker for the new
/// back-on date) and "View schedule". Before it starts, the normal next-ride
/// card says "Pause starts {date}". Today is Wed 21 Oct.
void main() {
  group('R3.5 paused card', () {
    testWidgets('a pause from today: Paused chip, "Back on Mon 26 Oct with Ravi", its two buttons', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: wed21Oct, backOn: mon26Oct));
      await r.reopenHome();
      expect(find.text('Paused'), findsWidgets);
      expect(find.textContaining('Back on Mon 26 Oct with $driverName'), findsOneWidget);
      await r.see(r.key('end_pause_early'));
      expect(r.key('end_pause_early'), findsOneWidget);
      expect(r.key('view_schedule'), findsOneWidget);
      expect(r.tappable(r.key('home.skip')), isFalse, reason: 'nothing to skip while paused');
      await leave(tester);
    });

    testWidgets('"End pause early" picks a new back-on date; rides from then are Ravi\'s again', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: wed21Oct, backOn: mon26Oct));
      await r.reopenHome();
      await r.see(r.key('end_pause_early'));
      await r.pickDate('end_pause_early', fri23Oct);
      // If the app asks to confirm the new date, confirm it.
      final confirm = R3Robot.buttonStarting('End pause');
      if (confirm.evaluate().isNotEmpty) await r.tapFinder(confirm.last);
      await r.settle();

      final s = await r.read(() => r.api.getSeries(r.seriesId));
      expect(s.pause?.backOn, fri23Oct);
      final fri = await r.rideOn(fri23Oct);
      expect(fri.status, RideStatus.assigned);
      expect(fri.driver!.firstName, driverName);
      expect(isNamed((await r.rideOn(thu22Oct)).skipReason, 'pause'), isTrue, reason: 'before the new date stays paused');
      await r.reopenHome();
      expect(find.textContaining('Back on Fri 23 Oct with $driverName'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('"View schedule" opens Schedule with the pause banner', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: wed21Oct, backOn: mon26Oct));
      await r.reopenHome();
      await r.see(r.key('view_schedule'));
      await r.tap('view_schedule');
      await r.waitFor(R3Robot.screen('ScheduleScreen'));
      await r.see(r.key('end_early'));
      expect(r.key('end_early'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('before the pause starts: the normal next-ride card with "Pause starts Mon 26 Oct"', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: mon26Oct, backOn: mon2Nov));
      await r.reopenHome();
      expect(find.byType(NextRideCard), findsOneWidget);
      expect(find.text('Driver confirmed'), findsWidgets);
      expect(find.textContaining('Pause starts Mon 26 Oct'), findsOneWidget);
      expect(r.key('end_pause_early'), findsNothing);
      await leave(tester);
    });

    testWidgets('after the back-on date the card is back to normal', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: wed21Oct, backOn: fri23Oct));
      await r.at(DateTime(2026, 10, 23, 6));
      expect(find.textContaining('Back on'), findsNothing);
      expect(find.byType(NextRideCard), findsOneWidget);
      expect(find.text('Driver confirmed'), findsWidgets);
      await leave(tester);
    });
  });
}
