import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r5_robot.dart';

/// R5.4 Ending scheduled: the orange "Ends {date}" chip and "Your last ride
/// is {day} {date}, {time}." with Keep my commute, on Home and Account; after
/// the end the card leaves Home.
void main() {
  Future<R5Robot> endingFriday(WidgetTester tester) async {
    final r = await R5Robot.start(tester);
    final last = await r.rideOn(fri23Oct, RideDirection.returnLeg);
    await r.read(() => r.api.endSeries(r.seriesId, lastRideId: last.id, reason: 'working_from_home'));
    return r;
  }

  testWidgets('R5.4 on Home: Ends chip, last-ride line, Keep my commute', (tester) async {
    final r = await endingFriday(tester);
    await r.openHome();
    expect(R5Robot.text('Ends ${dayLabel(fri23Oct)}'), findsWidgets);
    expect(R5Robot.textHas('Your last ride is ${dayLabel(fri23Oct)}'), findsOneWidget);
    expect(R5Robot.choice(fri23Oct, returnTime), findsWidgets, reason: 'the line names 18:30 / 6:30 PM');
    await r.see(r.key('keep_my_commute'));
    expect(r.key('keep_my_commute'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('R5.4 on Account: the card has the chip and Keep my commute', (tester) async {
    final r = await endingFriday(tester);
    await r.openAccount();
    final inAccount = find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Ends ${dayLabel(fri23Oct)}'));
    expect(inAccount, findsOneWidget);
    expect(R5Robot.textHas('Your last ride is ${dayLabel(fri23Oct)}'), findsWidgets);
    await r.see(r.key('keep_my_commute'));
    expect(r.key('keep_my_commute'), findsWidgets);
    await leave(tester);
  });

  testWidgets('R5.4 Keep my commute on Home: the chip goes, rides are back', (tester) async {
    final r = await endingFriday(tester);
    await r.openHome();
    await r.see(r.key('keep_my_commute'));
    await r.tapFinder(r.key('keep_my_commute').first);
    await r.settle();

    expect(R5Robot.textHas('Ends ${dayLabel(fri23Oct)}'), findsNothing);
    expect(R5Robot.textHas('Your last ride is'), findsNothing);
    expect((await r.backendSeries()).endsOn, isNull);
    expect((await r.rideOn(mon26Oct)).status, RideStatus.assigned);
    await leave(tester);
  });

  testWidgets('R5.4 after the last day the series ends: Home shows the empty card, Account shows it under Past', (tester) async {
    final r = await endingFriday(tester);
    await r.at(DateTime(2026, 10, 24, 0, 5), accountTab: false); // first read after midnight
    expect((await r.backendSeries()).status, SeriesStatus.ended);
    await r.waitFor(r.key('home.empty'));
    expect(R5Robot.textHas('Ends ${dayLabel(fri23Oct)}'), findsNothing);

    await r.openAccount();
    await r.see(R5Robot.text('Past'));
    expect(R5Robot.text('Ended ${dayMonth(sat24Oct)}'), findsOneWidget);
    await leave(tester);
  });
}
