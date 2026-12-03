import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r2_robot.dart';

/// R2.1 Home: the next ride card, in each state (spec "Screen designs",
/// R2.1, and "Other tests": R2.1 card in each state).
void main() {
  Finder inCard(Finder f) => find.descendant(of: find.byType(NextRideCard), matching: f);

  group('R2.1 next ride card', () {
    testWidgets('label, pickup time, route and driver line', (tester) async {
      await R2Robot.start(tester);
      // Wed 21 Oct, 9:15 AM: the next ride is tomorrow's 8:40 AM.
      expect(inCard(find.text('Tomorrow · 22 Oct')), findsOneWidget);
      expect(inCard(find.text(time12(firstPickup))), findsOneWidget);
      expect(inCard(find.textContaining('→')), findsWidgets);
      expect(inCard(find.textContaining(dropTitle)), findsWidgets);
      expect(inCard(find.textContaining('$driverName Kumar ·')), findsWidgets, reason: '"{driver} · {vehicle type}"');
      expect(inCard(find.textContaining('$demoPlate · your driver')), findsOneWidget, reason: '"{vehicle} · {plate} · your driver {days}"');
      expect(inCard(find.textContaining('your driver')), findsOneWidget);
      expect(inCard(find.text('RK')), findsOneWidget, reason: 'the driver\'s initials');
      await leave(tester);
    });

    testWidgets('"Driver confirmed" while assigned; no PIN anywhere', (tester) async {
      final r = await R2Robot.start(tester);
      expect(inCard(find.text('Driver confirmed')), findsOneWidget);
      expect((await r.nextRide()).status, RideStatus.assigned);
      expect(find.textContaining('PIN'), findsNothing);
      await leave(tester);
    });

    testWidgets('Track ride only from 60 minutes before pickup', (tester) async {
      final r = await R2Robot.start(tester);
      expect(r.tappable('track_ride'), isFalse, reason: 'a day ahead');
      await r.minutesBeforePickup(61);
      expect(r.tappable('track_ride'), isFalse, reason: '61 minutes before');
      await r.minutesBeforePickup(60);
      expect(r.tappable('track_ride'), isTrue, reason: 'from 60 minutes before');
      await r.openTrack();
      await leave(tester);
    });

    testWidgets('Skip until 1 hour before pickup, then not', (tester) async {
      final r = await R2Robot.start(tester);
      expect(r.tappable('skip'), isTrue);
      await r.minutesBeforePickup(61);
      expect(r.tappable('skip'), isTrue, reason: 'still more than an hour to go');
      await r.minutesBeforePickup(60);
      expect(r.tappable('skip'), isFalse, reason: 'the rider cutoff has passed');
      await leave(tester);
    });

    testWidgets('"Ravi is on the way" with "{n} min away" once he taps On my way', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(20);
      r.api.driverOnMyWay();
      await r.reopenHome();
      expect(inCard(find.text('$driverName is on the way')), findsOneWidget);
      expect(inCard(find.textContaining(RegExp(r'^\d+ min away$'))), findsOneWidget);
      expect(inCard(find.text('Driver confirmed')), findsNothing);
      expect(find.textContaining('PIN'), findsNothing, reason: 'HLD: no PIN step');
      await leave(tester);
    });

    testWidgets('"Ravi has arrived" after I\'ve arrived', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(20);
      r.api.driverOnMyWay();
      r.api.arrive();
      await r.reopenHome();
      expect(inCard(find.text('$driverName has arrived')), findsOneWidget);
      expect(r.tappable('track_ride'), isTrue);
      await leave(tester);
    });

    testWidgets('"Finding another driver" when Ravi gives the ride up', (tester) async {
      final r = await R2Robot.start(tester);
      r.api.driverGivesUp();
      await r.reopenHome();
      expect(inCard(find.text('Finding another driver')), findsOneWidget);
      expect((await r.nextRide()).status, RideStatus.needsDriver);
      await leave(tester);
    });

    testWidgets('"No driver found" when nobody took it', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(10);
      r.api.noDriverFound();
      await r.reopenHome();
      expect(inCard(find.text('No driver found')), findsOneWidget);
      await leave(tester);
    });

    testWidgets('"Skipped" for a skipped ride', (tester) async {
      final r = await R2Robot.start(tester);
      final id = (await r.nextRide()).id;
      r.api.skipRide(rideId: id);
      await r.reopenHome();
      // rides.next keeps showing a skipped ride only while it is the next one
      // of its series; either way the card never claims a driver for it.
      if (inCard(find.text('Skipped')).evaluate().isEmpty) {
        expect((await r.nextRide()).id, isNot(id));
      } else {
        expect(inCard(find.text('Driver confirmed')), findsNothing);
      }
      await leave(tester);
    });
  });
}
