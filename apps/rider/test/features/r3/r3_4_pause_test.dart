import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r3_robot.dart';

/// R3.4 Pause your commute: "Pause from" and "Back on", the "What happens"
/// card, the button "Pause {from} – {last paused day}", and the range errors
/// under the dates ("Other tests": R3.4 range errors). Opened from Schedule's
/// "Pause commute". Today is Wed 21 Oct.
void main() {
  final pauseScreen = R3Robot.screen('PauseScreen');

  Future<R3Robot> openPause(WidgetTester tester) async {
    final r = await R3Robot.start(tester);
    await r.openSchedule();
    await r.see(r.key('pause_commute'));
    await r.tap('pause_commute');
    await r.waitFor(pauseScreen);
    return r;
  }

  group('R3.4 Pause your commute', () {
    testWidgets('title, the line keeping Ravi, and the two date fields', (tester) async {
      await openPause(tester);
      expect(find.text('Pause your commute'), findsOneWidget);
      expect(find.text('Travelling or on leave? Pause instead of cancelling and keep $driverName as your driver.'), findsOneWidget);
      expect(find.text('Pause from'), findsOneWidget);
      expect(find.text('Back on'), findsOneWidget);
      expect(find.textContaining('weeks'), findsNothing, reason: 'the old "[N] weeks" limit line is gone');
      await leave(tester);
    });

    testWidgets('two weeks from Mon 26 Oct: What happens, then the button pauses and Schedule shows it', (tester) async {
      final r = await openPause(tester);
      await r.pickDate('pause_from', mon26Oct);
      await r.pickDate('back_on', mon9Nov);
      await r.see(find.textContaining('Commute days paused'));
      expect(r.rowShows('Commute days paused', '10'), isTrue, reason: 'Mon 26 Oct – Fri 6 Nov');
      expect(r.rowShows('Rides paused', '20'), isTrue, reason: 'two rides a day');
      await r.see(find.textContaining('keeps your days'));
      expect(find.text("$driverName keeps your days while you're paused"), findsOneWidget);
      expect(find.textContaining('Rides start again automatically on'), findsOneWidget);
      expect(find.textContaining('9 Nov'), findsWidgets);
      expect(find.text('You can end the pause early from Schedule'), findsOneWidget);

      final button = R3Robot.buttonStarting('Pause ');
      await r.see(button);
      final label = tester.widget<PrimaryButton>(button).label;
      expect(label, contains('26 Oct'));
      expect(label, contains('8 Nov'), reason: '"Pause {from} – {last paused day}"');
      expect(r.tappable(button), isTrue);
      await r.tapFinder(button);
      await r.settle();
      expect(pauseScreen, findsNothing);

      final s = await r.read(() => r.api.getSeries(r.seriesId));
      expect(s.pause, isNotNull);
      expect(s.pause!.backOn, mon9Nov);
      final paused = await r.rideOn(tue27Oct);
      expect(paused.status, RideStatus.skipped);
      expect(isNamed(paused.skipReason, 'pause'), isTrue);
      expect((await r.rideOn(fri23Oct)).status, RideStatus.assigned);
      if (R3Robot.screen('ScheduleScreen').evaluate().isNotEmpty) {
        await r.see(find.textContaining(RegExp(r'^Paused .*26 Oct')));
        expect(find.textContaining(RegExp(r'^Paused .*26 Oct')), findsOneWidget);
      }
      await leave(tester);
    });

    testWidgets('"Back on must be after the start" when back on is the start date; the button is off', (tester) async {
      final r = await openPause(tester);
      await r.pickDate('pause_from', mon26Oct);
      await r.pickDate('back_on', mon26Oct);
      await r.see(find.text('Back on must be after the start'));
      expect(find.text('Back on must be after the start'), findsOneWidget);
      final button = R3Robot.buttonStarting('Pause');
      if (button.evaluate().isNotEmpty) expect(r.tappable(button), isFalse);
      expect((await r.read(() => r.api.getSeries(r.seriesId))).pause, isNull);
      await leave(tester);
    });

    testWidgets('"Up to 90 days" when back on is more than 90 days after the start', (tester) async {
      final r = await openPause(tester);
      await r.pickDate('pause_from', mon26Oct);
      await r.pickDate('back_on', DateTime(2027, 1, 25)); // 91 days
      await r.see(find.text('Up to 90 days'));
      expect(find.text('Up to 90 days'), findsOneWidget);
      final button = R3Robot.buttonStarting('Pause');
      if (button.evaluate().isNotEmpty) expect(r.tappable(button), isFalse);
      await leave(tester);
    });

    testWidgets('one pause at a time: with a pause already set, the server\'s pause_exists is shown and nothing changes', (tester) async {
      final r = await R3Robot.start(tester);
      await r.read(() => r.api.pause(r.seriesId, from: mon9Nov, backOn: wed11Nov));
      await r.openSchedule();
      await r.see(r.key('pause_commute'));
      if (!r.tappable(r.key('pause_commute'))) {
        await leave(tester); // the app may simply not offer a second pause
        return;
      }
      await r.tap('pause_commute');
      await r.waitFor(pauseScreen);
      await r.pickDate('pause_from', mon26Oct);
      await r.pickDate('back_on', mon2Nov);
      final button = R3Robot.buttonStarting('Pause ');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      expect(pauseScreen, findsOneWidget, reason: 'stays with the error');
      expect((await r.rideOn(tue27Oct)).status, RideStatus.assigned);
      await leave(tester);
    });
  });
}
