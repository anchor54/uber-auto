import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../helpers/app_harness.dart';
import '../helpers/r5_robot.dart';

/// Flow R5 end to end on the demo backend, the way a rider moves through it.
void main() {
  testWidgets('end after a chosen last ride → Home and Account show "Ends …" → Keep my commute restores', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.endAfter(fri23Oct, returnTime, reason: 'Working from home more');

    await r.openAccount();
    expect(find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Ends ${dayLabel(fri23Oct)}')), findsOneWidget);
    await r.openHome();
    expect(R5Robot.text('Ends ${dayLabel(fri23Oct)}'), findsWidgets);
    expect(R5Robot.textHas('Your last ride is ${dayLabel(fri23Oct)}'), findsOneWidget);
    expect((await r.rideOn(mon26Oct)).status, RideStatus.cancelled);

    await r.see(r.key('keep_my_commute'));
    await r.tapFinder(r.key('keep_my_commute').first);
    await r.settle();
    expect(R5Robot.textHas('Ends ${dayLabel(fri23Oct)}'), findsNothing);
    final s = await r.backendSeries();
    expect(s.endsOn, isNull);
    expect(s.endReason, isNull);
    expect((await r.rideOn(mon26Oct)).status, RideStatus.assigned);
    await r.openAccount();
    expect(find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Active')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('End now → ended at once; Home has no commute; Account lists it under Past', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.endNow(reason: 'Too expensive');

    final s = await r.backendSeries();
    expect(s.status, SeriesStatus.ended);
    expect(s.endReason, 'too_expensive');
    await r.openAccount();
    expect(find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Active')), findsNothing);
    await r.see(R5Robot.text('Past'));
    expect(R5Robot.text('Ended ${dayMonth(wed21Oct)}'), findsOneWidget);
    await r.openHome();
    await r.waitFor(r.key('home.empty'));
    await leave(tester);
  });

  testWidgets('change the usual payment to Cash: Account and the series say Cash, rides ahead too', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.changeUsualPayment(PaymentMethod.cash);

    expect(R5Robot.paymentSheet, findsNothing);
    expect(find.descendant(of: R5Robot.account.first, matching: R5Robot.text('Cash')), findsWidgets);
    expect((await r.backendSeries()).usualPayment, PaymentMethod.cash);
    expect((await r.rideOn(mon26Oct)).usualPayment, PaymentMethod.cash);
    await leave(tester);
  });

  testWidgets('history: one ride marked in time, the other refused after 7 days', (tester) async {
    final r = await R5Robot.start(tester);
    final thu = await r.complete(thu22Oct);
    final fri = await r.complete(fri23Oct);

    await r.at(DateTime(2026, 10, 27, 10)); // Tue: Fri's ride is 4 days old
    await r.openHistory();
    final friRow = R5Robot.textHas(dayMonth(fri23Oct));
    await r.see(friRow);
    // Rows are newest first: the first Mark paid belongs to Fri.
    await r.tapFinder(r.key('mark_paid').first);
    await r.waitFor(r.key('paid_by_upi'));
    await r.tap('paid_by_upi');
    await r.settle();
    expect((await r.read(() => r.api.ride(fri.id))).riderPaidMark, PaymentMethod.upi);
    await r.back();

    await r.at(DateTime(2026, 10, 30, 12)); // Fri 30 Oct: Thu's ride is 8 days old
    await expectLater(r.read(() => r.api.markPaid(thu.id, PaymentMethod.cash)), throwsA(apiError('too_late')));
    await r.openHistory();
    expect(find.descendant(of: R5Robot.history.first, matching: R5Robot.text('Not marked')), findsWidgets);
    expect(find.descendant(of: R5Robot.history.first, matching: R5Robot.text('UPI')), findsWidgets);
    expect((await r.read(() => r.api.ride(thu.id))).riderPaidMark, isNull);
    await leave(tester);
  });

  testWidgets('sign out → Welcome; rides are unaffected', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.signOut();
    await r.waitFor(r.key('welcome.phone'));
    expect(r.api.series!.status, SeriesStatus.active);
    await leave(tester);
  });
}
