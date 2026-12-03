import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r5_robot.dart';

/// R5.3 End your commute: the last-ride picker (real future rides more than
/// 1 hour away, and "End now"), the optional reason, Pause instead, the
/// orange end button and Keep my commute.
void main() {
  Finder inEnd(Finder f) => find.descendant(of: R5Robot.endScreen.first, matching: f);

  testWidgets('R5.3 copy: title, driver line, What happens, reasons, Pause instead, buttons', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.openEnd();

    expect(R5Robot.text('End your commute'), findsWidgets);
    expect(R5Robot.textHas('Cancel your commute'), findsNothing);
    expect(inEnd(R5Robot.textHas('Choose your last ride. Ravi is told right away.')), findsOneWidget);
    expect(inEnd(R5Robot.textHas('What happens')), findsOneWidget);
    expect(inEnd(R5Robot.textHas('Last ride')), findsWidgets);
    expect(inEnd(R5Robot.choice(thu22Oct, morningTime)), findsWidgets);
    for (final reason in const ['Changing job or office', 'Working from home more', 'Too expensive', 'Unhappy with the rides', 'Something else']) {
      await r.see(R5Robot.text(reason));
      expect(R5Robot.text(reason), findsOneWidget, reason: reason);
    }
    await r.see(R5Robot.textHas('Why are you leaving?'));
    expect(R5Robot.textHas('(optional)'), findsWidgets);
    await r.see(R5Robot.textHas('Only away for a while?'));
    expect(R5Robot.textHas("Keep Ravi and your days while you're away."), findsOneWidget);
    await r.see(r.key('keep_my_commute'));
    expect(r.key('keep_my_commute'), findsWidgets);
    await leave(tester);
  });

  testWidgets('R5.3 picker: next rides more than 1 hour away, never skipped; End now; the button follows the choice', (tester) async {
    final r = await R5Robot.start(tester);
    final friMorning = await r.rideOn(fri23Oct);
    await r.read(() => r.api.skipRides([friMorning.id]));
    await r.at(atTime(thu22Oct, 8 * 60)); // 40 minutes before Thu's pickup
    await r.openEnd();

    expect(inEnd(R5Robot.choice(thu22Oct, morningTime)), findsNothing, reason: 'under 1 hour away');
    expect(inEnd(R5Robot.choice(fri23Oct, morningTime)), findsNothing, reason: 'skipped');
    await r.see(R5Robot.choice(thu22Oct, returnTime));
    expect(inEnd(R5Robot.choice(thu22Oct, returnTime)), findsWidgets);
    expect(inEnd(R5Robot.textHas('End now (no more rides)')), findsOneWidget);

    await r.pickLastRide(fri23Oct, returnTime);
    await r.see(R3Robot.buttonStarting('End after'));
    expect(R3Robot.buttonStarting('End after ${dayLabel(fri23Oct)}'), findsOneWidget);
    await r.pickEndNow();
    await r.see(R3Robot.buttonStarting('End now'));
    expect(R3Robot.buttonStarting('End now'), findsOneWidget);
    expect(R3Robot.buttonStarting('End after'), findsNothing);
    expect((await r.backendSeries()).endsOn, isNull, reason: 'the preview changes nothing');
    await leave(tester);
  });

  testWidgets('R5.3 end after a chosen ride with a reason: ends_on, reason, later rides cancelled', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.endAfter(fri23Oct, returnTime, reason: 'Working from home more');

    final s = await r.backendSeries();
    expect(s.endsOn, fri23Oct);
    expect(s.endReason, 'working_from_home');
    expect(s.status, SeriesStatus.active, reason: 'active until the last ride is done');
    expect((await r.rideOn(fri23Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
    final mon = await r.rideOn(mon26Oct);
    expect(mon.status, RideStatus.cancelled);
    expect(mon.cancelReason, 'series_ended');
    await leave(tester);
  });

  testWidgets('R5.3 End now: the series is ended at once, every ride ahead cancelled', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.endNow();

    final s = await r.backendSeries();
    expect(s.status, SeriesStatus.ended);
    expect((await r.rideOn(thu22Oct)).status, RideStatus.cancelled);
    await leave(tester);
  });

  testWidgets('R5.3 Keep my commute leaves without ending', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.openEnd();
    await r.pickLastRide(thu22Oct, returnTime);
    await r.see(r.key('keep_my_commute'));
    await r.tapFinder(r.key('keep_my_commute').last);
    expect(R5Robot.endScreen, findsNothing);
    expect((await r.backendSeries()).endsOn, isNull);
    await leave(tester);
  });

  testWidgets('R5.3 "Pause instead" opens Pause', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.openEnd();
    final link = r.key('pause_instead').evaluate().isNotEmpty ? r.key('pause_instead') : R5Robot.textHas('Pause instead');
    await r.see(link);
    await r.tapFinder(link.first);
    await r.waitFor(R5Robot.screen('PauseScreen'));
    await leave(tester);
  });

  testWidgets('R5.3 the chosen ride passed the cutoff meanwhile: 409 reloads the choices, nothing ends', (tester) async {
    final r = await R5Robot.start(tester);
    await r.at(atTime(thu22Oct, 7 * 60 + 30)); // 70 minutes before Thu's pickup
    await r.openEnd();
    await r.pickLastRide(thu22Oct, morningTime);
    r.clock.value = atTime(thu22Oct, 7 * 60 + 45); // now 55 minutes before
    await r.tapEnd('End after');

    expect((await r.backendSeries()).endsOn, isNull);
    expect(R5Robot.endScreen, findsOneWidget, reason: 'stays open');
    await r.settle(20);
    expect(inEnd(R5Robot.choice(thu22Oct, morningTime)), findsNothing, reason: 'the list was reloaded');
    await leave(tester);
  });
}
