import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r5_robot.dart';

/// R5.2 Ride history: the month's rides newest first, the summary line, paid
/// chips, "Mark paid" on an unpaid completed ride (within 7 days).
void main() {
  Finder inHistory(Finder f) => find.descendant(of: R5Robot.history.first, matching: f);

  /// Thu 22 Oct's morning ride completed and not marked; Fri 23 Oct's
  /// completed and marked UPI.
  Future<(Ride, Ride)> twoRides(R5Robot r) async {
    final thu = await r.complete(thu22Oct);
    final fri = await r.complete(fri23Oct);
    await r.read(() => r.api.markPaid(fri.id, PaymentMethod.upi));
    return (thu, fri);
  }

  testWidgets('R5.2 lists the rides newest first with outcome, paid chip and the summary', (tester) async {
    final r = await R5Robot.start(tester);
    await twoRides(r);
    await r.at(DateTime(2026, 10, 24, 10)); // Sat
    await r.openHistory();

    expect(R5Robot.text('Ride history'), findsWidgets);
    expect(r.key('back'), findsWidgets);
    expect(inHistory(R5Robot.textHas(RegExp(r'\d+ rides? · ₹[\d,]+ marked paid · 1 not marked'))), findsOneWidget);
    expect(inHistory(R5Robot.textHas('Home → Embassy Tech Village')), findsWidgets);
    expect(inHistory(R5Robot.text('Completed')), findsWidgets);
    expect(inHistory(R5Robot.text('UPI')), findsWidgets);
    expect(inHistory(R5Robot.text('Not marked')), findsWidgets);
    expect(r.key('mark_paid'), findsWidgets);

    final friRow = inHistory(R5Robot.textHas(dayMonth(fri23Oct)));
    final thuRow = inHistory(R5Robot.textHas(dayMonth(thu22Oct)));
    expect(friRow, findsWidgets);
    expect(thuRow, findsWidgets);
    expect(tester.getTopLeft(friRow.first).dy, lessThan(tester.getTopLeft(thuRow.first).dy), reason: 'newest first');
    await leave(tester);
  });

  testWidgets('R5.2 Mark paid → Paid in cash: the row shows Cash and the backend has the mark', (tester) async {
    final r = await R5Robot.start(tester);
    final (thu, _) = await twoRides(r);
    await r.at(DateTime(2026, 10, 26, 10)); // Mon: within 7 days
    await r.openHistory();

    await r.see(r.key('mark_paid'));
    await r.tapFinder(r.key('mark_paid').first);
    await r.waitFor(r.key('paid_in_cash'));
    expect(r.key('paid_by_upi'), findsOneWidget);
    await r.tap('paid_in_cash');
    await r.settle();

    expect((await r.read(() => r.api.ride(thu.id))).riderPaidMark, PaymentMethod.cash);
    expect(inHistory(R5Robot.text('Cash')), findsWidgets);
    expect(inHistory(R5Robot.text('Not marked')), findsNothing);
    await leave(tester);
  });

  testWidgets('R5.2 after 7 days an unpaid ride stays "Not marked" and cannot be marked', (tester) async {
    final r = await R5Robot.start(tester);
    final (thu, _) = await twoRides(r);
    await r.at(DateTime(2026, 10, 30, 12)); // Fri 30 Oct: 8 days after Thu's ride
    await r.openHistory();

    expect(inHistory(R5Robot.text('Not marked')), findsWidgets);
    final mark = r.key('mark_paid');
    if (mark.evaluate().isNotEmpty && r.tappable(mark.first)) {
      await r.tapFinder(mark.first);
      if (r.key('paid_by_upi').evaluate().isNotEmpty) await r.tap('paid_by_upi');
      await r.settle();
    }
    expect((await r.read(() => r.api.ride(thu.id))).riderPaidMark, isNull);
    expect(inHistory(R5Robot.text('Not marked')), findsWidgets);
    await leave(tester);
  });

  testWidgets('R5.2 Back returns to Account', (tester) async {
    final r = await R5Robot.start(tester);
    await r.openAccount();
    await r.openHistory();
    await r.back();
    expect(R5Robot.history, findsNothing);
    expect(R5Robot.account, findsOneWidget);
    await leave(tester);
  });
}
