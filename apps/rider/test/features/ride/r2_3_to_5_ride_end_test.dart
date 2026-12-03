import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r2_robot.dart';

/// R2.3 In the ride, R2.4 Arrived (pay and rate) and R2.5 the no-show
/// notice (spec "Screen designs").
void main() {
  group('R2.3 In the ride', () {
    testWidgets('"Morning ride · in progress", "Arriving {time}", "{n} min to {drop-off}", progress, driver, Share trip, SOS', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideInProgress();
      expect(find.text('Morning ride · in progress'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Arriving \d{1,2}:\d{2} [AP]M$')), findsOneWidget);
      expect(find.textContaining(RegExp('^\\d+ min to .*$dropTitle')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      expect(find.textContaining(driverName), findsWidgets);
      expect(find.textContaining(demoPlate), findsWidgets);
      expect(r.tappable('share_trip'), isTrue);
      expect(r.tappable('sos'), isTrue);
      // Spec change: drop-off changes on the day aren't supported. HLD: no PIN.
      expect(find.text('Change drop'), findsNothing);
      expect(find.textContaining('PIN'), findsNothing);
      await leave(tester);
    });

    testWidgets('SOS asks first, then dials 112', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideInProgress();
      final calls = r.recordCalls();
      await r.tap('sos');
      expect(calls, isEmpty, reason: 'nothing is dialled before the confirm');
      await r.tap('call_112');
      expect(calls.single.toString(), 'tel:112');
      await leave(tester);
    });

    testWidgets('becomes "You\'re there" once Ravi taps End ride', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideInProgress();
      r.clock.advance(const Duration(minutes: 40));
      await r.driver(r.api.end);
      expect(find.byType(ArrivedScreen), findsOneWidget);
      expect(find.byType(InRideScreen), findsNothing);
      await leave(tester);
    });
  });

  group('R2.4 Arrived, pay and rate', () {
    testWidgets('"You\'re there", "Dropped at {time}", "Pay Ravi directly" ₹{fare}, UPI ID with Copy', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      final ride = await r.nextRideOrCompleted();
      expect(find.text("You're there"), findsOneWidget);
      expect(find.text('Dropped at ${time12(r.now)}'), findsOneWidget);
      expect(find.text('Pay $driverName directly'), findsOneWidget);
      expect(find.text('₹${ride.fare}'), findsWidgets);
      expect(find.text('UPI · $demoUpi'), findsOneWidget);
      expect(r.tappable('copy'), isTrue);
      expect(r.tappable('paid_by_upi'), isTrue);
      expect(r.tappable('paid_in_cash'), isTrue);
      expect(find.text("How was today's ride with $driverName?"), findsOneWidget);
      for (final tag in ['On time', 'Smooth driving', 'Clean vehicle', 'Good route']) {
        expect(find.text(tag), findsOneWidget, reason: tag);
      }
      for (var s = 1; s <= 5; s++) {
        expect(r.key('star_$s'), findsOneWidget);
      }
      expect(r.key('note_for_ravi'), findsOneWidget);
      expect(find.text('Note for $driverName'), findsWidgets);
      expect(r.tappable('done'), isTrue);
      expect(r.tappable('report_problem_with_this_ride'), isTrue);
      await leave(tester);
    });

    testWidgets('Copy puts the UPI ID on the clipboard', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await r.tap('copy');
      expect(copied, demoUpi);
      await leave(tester);
    });

    testWidgets('Paid by UPI, five stars, a tag and a note are saved; Done goes Home', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      final id = (await r.nextRideOrCompleted()).id;
      await r.tap('paid_by_upi');
      await r.tap('star_5');
      await r.tapText('On time');
      await r.tapText('Smooth driving');
      await tester.enterText(r.key('note_for_ravi'), 'Thanks!');
      await r.settle();
      await r.tap('done');
      expect(find.byType(ArrivedScreen), findsNothing);
      expect(find.byType(NextRideCard), findsOneWidget);

      final done = await r.rideById(id);
      expect(done.status, RideStatus.completed);
      expect(done.riderPaidMark, PaymentMethod.upi);
      expect(done.riderStars, 5);
      expect(done.riderTags, unorderedEquals(['on_time', 'smooth_driving']));
      expect(done.riderNote, 'Thanks!');
      await leave(tester);
    });

    testWidgets('Paid in cash is saved', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      final id = (await r.nextRideOrCompleted()).id;
      await r.tap('paid_in_cash');
      expect((await r.rideById(id)).riderPaidMark, PaymentMethod.cash);
      await leave(tester);
    });

    testWidgets('paying and rating are optional: Done alone goes Home and saves nothing', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      final id = (await r.nextRideOrCompleted()).id;
      await r.tap('done');
      expect(find.byType(NextRideCard), findsOneWidget);
      final ride = await r.rideById(id);
      expect(ride.riderPaidMark, isNull);
      expect(ride.riderStars, isNull);
      await leave(tester);
    });

    testWidgets('the next ride line shows the return ride', (tester) async {
      final r = await R2Robot.start(tester);
      await r.rideCompleted();
      expect(find.textContaining(time12(firstReturn)), findsWidgets);
      await leave(tester);
    });

    testWidgets('the API: rating twice is already_rated; paying before completion is not_completed', (tester) async {
      final r = await R2Robot.start(tester);
      final id = (await r.nextRide()).id;
      Future<String?> code(Future<Object?> Function() call) => r.read(() async {
            try {
              await call();
              return null;
            } on ApiException catch (e) {
              return e.code;
            }
          });
      expect(await code(() => r.api.markPaid(id, PaymentMethod.upi)), 'not_completed');
      expect(await code(() => r.api.rate(id, stars: 5)), 'not_completed');
      await r.minutesBeforePickup(20);
      r.api
        ..driverOnMyWay()
        ..arrive()
        ..start()
        ..end();
      expect(await code(() => r.api.rate(id, stars: 4, tags: ['good_route'])), isNull);
      expect(await code(() => r.api.rate(id, stars: 5)), 'already_rated');
      expect(await code(() => r.api.rate(id, stars: 0)), anyOf('bad_stars', 'already_rated'));
      expect(await code(() => r.api.markPaid(id, PaymentMethod.cash)), isNull);
      await leave(tester);
    });
  });

  group('R2.5 No-show notice', () {
    testWidgets('a card on Home: "Ravi waited 10 minutes at {pickup} and had to leave…" with Got it', (tester) async {
      final r = await R2Robot.start(tester);
      await r.minutesBeforePickup(20);
      r.api
        ..driverOnMyWay()
        ..arrive();
      r.clock.value = firstPickup.add(const Duration(minutes: 10));
      r.api.driverNoShow();
      await r.reopenHome();
      expect(find.textContaining('$driverName waited 10 minutes at '), findsOneWidget);
      expect(find.textContaining('and had to leave. This ride is marked as missed.'), findsOneWidget);
      expect(find.textContaining('₹'), findsNothing, reason: 'nothing is owed');
      await r.tap('got_it');
      expect(find.textContaining('had to leave'), findsNothing);
      // Later rides are unaffected: the return ride is still booked. (rides.next
      // keeps the no-show for an hour, API.md, so read the schedule.)
      final next = (await r.read(() => r.api.rides())).firstWhere((x) => x.direction == RideDirection.returnLeg);
      expect(next.status, RideStatus.assigned);
      await leave(tester);
    });

    testWidgets('a no-show while Track ride is open leaves the tracking screen for Home', (tester) async {
      final r = await R2Robot.start(tester);
      await r.trackWithDriverOnTheWay();
      await r.driver(r.api.arrive);
      r.clock.advance(const Duration(minutes: 32));
      await r.driver(r.api.driverNoShow);
      await r.settle();
      // Either Home's R2.5 card or the tracking screen stating the outcome.
      expect(find.textContaining('marked as missed'), findsWidgets);
      expect(find.textContaining(RegExp(r'min away')), findsNothing);
      await leave(tester);
    });
  });
}

extension on R2Robot {
  /// The ride that just completed (rides.next keeps it for an hour), or
  /// failing that the first ride of the commute.
  Future<Ride> nextRideOrCompleted() async {
    final rides = await read(api.nextRides);
    return rides.firstWhere((x) => x.status == RideStatus.completed, orElse: () => rides.first);
  }
}
