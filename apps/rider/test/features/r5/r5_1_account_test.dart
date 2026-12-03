import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r5_robot.dart';

/// R5.1 Account: the rider, one card per series with its status chip, the
/// usual payment, this month's history line, Past, Sign out, the bottom bar.
void main() {
  Finder inAccount(Finder f) => find.descendant(of: R5Robot.account.first, matching: f);

  testWidgets('R5.1 with one series: name, phone, the card, payments, history line, sign out', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();

    expect(R5Robot.text('Account'), findsWidgets);
    expect(R5Robot.textHas(demoRiderName), findsWidgets);
    expect(R5Robot.textHas('98860'), findsWidgets, reason: 'the phone number');
    expect(R5Robot.text('Your regular rides'), findsOneWidget);
    expect(inAccount(R5Robot.text('Active')), findsOneWidget);
    expect(inAccount(R5Robot.textHas('⇄')), findsWidgets);
    expect(inAccount(R5Robot.textHas('Embassy Tech Village')), findsWidgets);
    expect(inAccount(R5Robot.textHas('paid to Ravi')), findsWidgets);
    expect(R5Robot.textHas('Sedan'), findsWidgets);

    await r.see(R5Robot.text('Payments'));
    expect(R5Robot.textHas('You usually pay drivers by'), findsOneWidget);
    expect(inAccount(R5Robot.text('UPI')), findsWidgets);
    expect(r.key('change'), findsOneWidget);
    await r.see(R5Robot.textHas('Ride history'));
    expect(R5Robot.textHas(RegExp(r'\d+ rides? · \d+ not marked paid')), findsOneWidget);
    expect(r.key('view'), findsOneWidget);
    await r.see(r.key('sign_out'));
    expect(r.key('sign_out'), findsOneWidget);
    expect(R5Robot.text('Past'), findsNothing, reason: 'nothing ended yet');

    expect(r.key('tab.home'), findsOneWidget);
    expect(r.key('tab.schedule'), findsOneWidget);
    expect(r.key('tab.account'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('R5.1 with two series: one card each, newest first', (tester) async {
    final r = await R5Robot.start(tester);
    await r.addSeries(); // the Saturday auto, finding a driver
    await r.openAccount();

    final finding = inAccount(R5Robot.text('Finding your driver'));
    final active = inAccount(R5Robot.text('Active'));
    expect(finding, findsOneWidget);
    expect(active, findsOneWidget);
    expect(tester.getTopLeft(finding).dy, lessThan(tester.getTopLeft(active).dy), reason: 'newest first');
    expect(inAccount(R5Robot.textHas('Koramangala')), findsWidgets);
    await leave(tester);
  });

  testWidgets('R5.1 status chips: Paused until, No driver yet, Finding your driver', (tester) async {
    final r = await R5Robot.start(tester, backend: (now) => FakeRiderApi(now: now, noDriverTypes: {RideType.bike}));
    await r.read(() => r.api.pause(r.seriesId, from: wed21Oct, backOn: mon26Oct));
    await r.addSeries(type: RideType.bike, weekdays: {7}); // nobody eligible: no driver yet
    await r.addSeries(); // finding
    await r.openAccount();

    expect(inAccount(R5Robot.text('Paused until ${dayLabel(mon26Oct)}')), findsOneWidget);
    expect(inAccount(R5Robot.text('No driver yet')), findsOneWidget);
    expect(inAccount(R5Robot.text('Finding your driver')), findsOneWidget);
    expect(inAccount(R5Robot.text('Active')), findsNothing);
    await leave(tester);
  });

  testWidgets('R5.1 a scheduled end shows the orange "Ends {date}" chip; an ended series goes under Past', (tester) async {
    final r = await R5Robot.start(tester);
    final second = await r.addSeries();
    r.clock.advance(const Duration(minutes: 15)); // the Saturday request's round closes: a driver
    await r.read(() => r.api.home());
    expect((await r.backendSeries(second.id)).status, SeriesStatus.active);
    final fri = await r.rideOn(fri23Oct, RideDirection.returnLeg);
    await r.read(() => r.api.endSeries(r.seriesId, lastRideId: fri.id));
    await r.read(() => r.api.endSeries(second.id, now: true));
    await r.openAccount();

    expect(inAccount(R5Robot.text('Ends ${dayLabel(fri23Oct)}')), findsOneWidget);
    await r.see(R5Robot.text('Past'));
    expect(R5Robot.text('Past'), findsOneWidget);
    expect(inAccount(R5Robot.text('Ended ${dayMonth(wed21Oct)}')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('R5.1 the series card opens a sheet with Change times, Pause commute, End commute', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.openSeriesSheet();
    expect(r.key('change_times'), findsOneWidget);
    expect(r.key('pause_commute'), findsOneWidget);
    expect(r.key('end_commute'), findsOneWidget);
    expect(R5Robot.textHas('Change ride type'), findsNothing, reason: 'removed in R5');
    await leave(tester);
  });

  testWidgets('R5.1 sign out asks to confirm, then the Welcome screen', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.signOut();
    await r.waitFor(r.key('welcome.phone'));
    expect(await r.read(() => r.api.restoreSession()), isNull);
    await leave(tester);
  });
}
