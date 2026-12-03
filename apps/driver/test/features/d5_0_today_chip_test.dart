import 'package:flutter_test/flutter_test.dart';

import '../helpers/d5_robot.dart';
import '../helpers/driver_harness.dart';

/// The Today chip (D5 design change): "{month} fee due · {n} days left" in
/// Today's header while the renewal is due; none while paid; Today itself
/// still lists the rides (they go ahead during the grace).
void main() {
  group('D5 Today chip', () {
    testWidgets('27 Nov, paid: no chip', (tester) async {
      final r = await d5SignedIn(tester);
      await r.openTodayTab();
      expect(find.byType(TodayScreen), findsOneWidget);
      expect(D5Robot.text('fee due'), findsNothing);
      await leave(tester);
    });

    testWidgets('28 Nov: "December fee due · 6 days left"', (tester) async {
      final r = await d5SignedIn(tester, at: nov28);
      await r.openTodayTab();
      expect(find.byType(TodayScreen), findsOneWidget);
      expect(D5Robot.text('December fee due · 6 days left'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('1 Dec 07:00: "December fee due · 3 days left" and Ankit\'s 9:50 ride still on Today', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 1, 7));
      await r.openTodayTab();
      expect(D5Robot.text('December fee due · 3 days left'), findsOneWidget);
      expect(await r.showsText('Ankit'), isTrue);
      final ankit = await r.ankitRide();
      expect(isNamed(ankit.status, 'assigned'), isTrue, reason: 'rides go ahead during the grace');
      await leave(tester);
    });

    testWidgets('4 Dec: due today', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 4, 7));
      await r.openTodayTab();
      expect(D5Robot.text('December fee due today'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('confirmed: the chip goes', (tester) async {
      final r = await d5SignedIn(tester, at: DateTime(2026, 12, 1, 7));
      await r.read(() => r.api.claimPayment());
      r.api.adminConfirmPayment();
      await r.openTodayTab();
      expect(D5Robot.text('fee due'), findsNothing);
      await leave(tester);
    });
  });
}
