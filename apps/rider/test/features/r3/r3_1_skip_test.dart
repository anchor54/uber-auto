import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r3_robot.dart';

/// R3.1 Skip a ride (spec "R3.1 Skip a ride", the design change "You can
/// skip until 1 hour before pickup", and "Other tests": R3.1 with past-cutoff
/// rides). Opened from Home's Skip on the next ride (Thu 22 Oct, 8:40 AM).
void main() {
  final skipScreen = R3Robot.screen('SkipScreen');

  Future<R3Robot> openSkip(WidgetTester tester, {DateTime? at}) async {
    final r = await R3Robot.start(tester);
    if (at != null) await r.at(at);
    await r.tap('home.skip');
    await r.waitFor(skipScreen);
    return r;
  }

  group('R3.1 Skip a ride', () {
    testWidgets('title, the line about the driver, Day chips, Which rides, the info box and the Pause link', (tester) async {
      final r = await openSkip(tester);
      expect(find.text('Skip a ride'), findsOneWidget);
      expect(find.textContaining('$driverName will be told straight away so he can plan his day.'), findsOneWidget);
      expect(find.text('Day'), findsOneWidget);
      expect(find.textContaining('Today'), findsWidgets);
      expect(find.textContaining('Tomorrow'), findsWidgets);
      expect(find.text('Pick date'), findsOneWidget);
      expect(find.text('Which rides'), findsOneWidget);
      await r.see(find.textContaining('You can skip until 1 hour before pickup.'));
      expect(find.text('You can skip until 1 hour before pickup. Skipped rides cost nothing.'), findsOneWidget);
      expect(find.textContaining('9 PM'), findsNothing, reason: 'the old "Skipping in good time" box is gone');
      await r.see(r.key('away_for_longer_pause_instead'));
      expect(r.key('away_for_longer_pause_instead'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the next ride\'s day is chosen: a row per ride with its time and route; nothing ticked yet', (tester) async {
      final r = await openSkip(tester);
      expect(find.textContaining('Morning · 8:40 AM'), findsOneWidget);
      expect(find.textContaining('Return · 6:30 PM'), findsOneWidget);
      expect(find.textContaining('→'), findsWidgets);
      final button = R3Robot.buttonStarting('Skip');
      await r.see(button);
      expect(r.tappable(button), isFalse, reason: 'disabled until a ride is ticked');
      await leave(tester);
    });

    testWidgets('tick the morning ride: "Skip 1 ride on Thu 22 Oct"; the toast; only that ride is skipped', (tester) async {
      final r = await openSkip(tester);
      await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
      final button = R3Robot.buttonStarting('Skip 1 ride');
      await r.see(button);
      expect(button, findsOneWidget);
      expect(tester.widget<PrimaryButton>(button).label, contains('22 Oct'));
      expect(r.tappable(button), isTrue);
      await r.tapFinder(button);
      await r.settle();
      expect(find.text('Skipped. $driverName has been told.'), findsOneWidget);
      expect(skipScreen, findsNothing, reason: 'back to the previous screen');

      final morning = await r.rideOn(thu22Oct);
      expect(morning.status, RideStatus.skipped);
      expect(isNamed(morning.skipReason, 'rider'), isTrue);
      expect((await r.rideOn(thu22Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
      await leave(tester);
    });

    testWidgets('both rides: "Skip 2 rides …" skips the morning and the return', (tester) async {
      final r = await openSkip(tester);
      await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
      await r.tapFinder(find.textContaining('Return · 6:30 PM'));
      final button = R3Robot.buttonStarting('Skip 2 rides');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      expect((await r.rideOn(thu22Oct)).status, RideStatus.skipped);
      expect((await r.rideOn(thu22Oct, RideDirection.returnLeg)).status, RideStatus.skipped);
      await leave(tester);
    });

    testWidgets('unticking again disables the button', (tester) async {
      final r = await openSkip(tester);
      final row = find.textContaining('Morning · 8:40 AM');
      await r.tapFinder(row);
      await r.tapFinder(row);
      final button = R3Robot.buttonStarting('Skip');
      await r.see(button);
      expect(r.tappable(button), isFalse);
      await leave(tester);
    });

    testWidgets('another day: the Tomorrow chip shows that day\'s rides', (tester) async {
      // Thu 22 Oct 7:30 AM: today's 8:40 is still skippable (cutoff 7:40).
      final r = await openSkip(tester, at: DateTime(2026, 10, 22, 7, 30));
      await r.tapFinder(find.textContaining('Tomorrow').first);
      await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
      final button = R3Robot.buttonStarting('Skip 1 ride');
      await r.see(button);
      expect(tester.widget<PrimaryButton>(button).label, contains('23 Oct'));
      await r.tapFinder(button);
      await r.settle();
      expect((await r.rideOn(fri23Oct)).status, RideStatus.skipped);
      expect((await r.rideOn(thu22Oct)).status, RideStatus.assigned);
      await leave(tester);
    });

    testWidgets('past the cutoff a ride is greyed with "Too close to pickup" and can\'t be ticked', (tester) async {
      final r = await openSkip(tester, at: DateTime(2026, 10, 22, 7, 30));
      expect(find.text('Too close to pickup'), findsNothing, reason: '70 minutes before: still open');
      // 7:45: the 8:40 has passed its cutoff; the screen shows it as soon as it redraws the day.
      r.clock.value = DateTime(2026, 10, 22, 7, 45);
      await r.tapFinder(find.textContaining('Tomorrow').first);
      await r.tapFinder(find.textContaining('Today').first);
      expect(find.text('Too close to pickup'), findsWidgets);
      await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
      expect(R3Robot.buttonStarting('Skip 1 ride'), findsNothing, reason: 'a greyed ride can\'t be ticked');
      // The return (6:30 PM) is still open.
      await r.tapFinder(find.textContaining('Return · 6:30 PM'));
      expect(R3Robot.buttonStarting('Skip 1 ride'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the server clock decides: ticked at 7:39, sent at 7:41 → "Too close to pickup", nothing skipped', (tester) async {
      final r = await openSkip(tester, at: DateTime(2026, 10, 22, 7, 39));
      await r.tapFinder(find.textContaining('Morning · 8:40 AM'));
      r.clock.value = DateTime(2026, 10, 22, 7, 41);
      final button = R3Robot.buttonStarting('Skip 1 ride');
      await r.see(button);
      await r.tapFinder(button);
      await r.settle();
      expect(find.textContaining('Too close to pickup'), findsWidgets);
      expect(skipScreen, findsOneWidget, reason: 'stays to show the refreshed day');
      expect((await r.rideOn(thu22Oct)).status, RideStatus.assigned);
      await leave(tester);
    });

    testWidgets('"Away for longer? Pause instead" opens Pause your commute', (tester) async {
      final r = await openSkip(tester);
      await r.tap('away_for_longer_pause_instead');
      await r.waitFor(R3Robot.screen('PauseScreen'));
      expect(find.text('Pause your commute'), findsOneWidget);
      await leave(tester);
    });
  });
}
