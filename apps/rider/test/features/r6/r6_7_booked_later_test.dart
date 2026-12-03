import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.7 Booked for later (spec "R6.7 Booked for later (Home card)"):
/// "One-time ride · {day} {date} {time}", "{from} → {to} · {type}", and a
/// state: "Finding a driver", "{driver} will pick you up" with vehicle and
/// plate, or "No driver found" with "Try again"; "Cancel" (until 1 hour
/// before) and "Details". Booked Wed 21 Oct 9:00 AM for Thu 22 Oct 9:00 AM.
void main() {
  testWidgets('searching: the Home card with the date, route, type, "Finding a driver", Cancel and Details', (tester) async {
    final r = await R6Robot.start(tester);
    final ride = await r.bookLater(thu9am);
    expect(ride.seriesId, isNull);
    expect(ride.pickupAt, thu9am);
    expect(await r.shows('One-time ride · Thu'), isTrue);
    expect(await r.shows('22 Oct'), isTrue);
    expect(await r.shows('9:00 AM'), isTrue);
    expect(await r.shows('$forumMall · Auto'), isTrue, reason: '"{from} → {to} · {type}"');
    expect(await r.shows('Finding a driver'), isTrue);
    await r.see(r.key('cancel'));
    expect(r.tappable('cancel'), isTrue);
    expect(r.key('details'), findsWidgets);
    await leave(tester);
  });

  testWidgets('a driver is picked: "{driver} will pick you up" with vehicle and plate', (tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookLater(thu9am);
    r.api.oneTimeDriverFound(booked.id, 'Farhan');
    await r.reopenHome();
    final ride = await r.rideById(booked.id);
    expect(ride.status, RideStatus.assigned, reason: 'a later ride is assigned at the pick');
    expect(await r.shows('Farhan will pick you up'), isTrue);
    expect(await r.shows(ride.driver!.plate), isTrue);
    expect(find.text('Finding a driver'), findsNothing);
    await leave(tester);
  });

  testWidgets('no driver: "No driver found" with Try again, which searches again', (tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookLater(thu9am);
    r.api.noneNearby();
    await r.reopenHome();
    expect((await r.rideById(booked.id)).status, RideStatus.failed);
    expect(await r.shows('No driver found'), isTrue);
    await r.tap('try_again');
    await r.reopenHome();
    final again = await r.latestOneTime();
    expect(again.id, isNot(booked.id));
    expect(again.status, RideStatus.needsDriver);
    expect(again.pickupAt, thu9am);
    expect(await r.shows('Finding a driver'), isTrue);
    await leave(tester);
  });

  testWidgets('Cancel (more than an hour ahead) cancels it; the card goes', (tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookLater(thu9am);
    await r.tap('cancel');
    await r.confirmCancel();
    await r.reopenHome();
    expect((await r.rideById(booked.id)).status, RideStatus.cancelled);
    expect(find.text('Finding a driver'), findsNothing);
    expect(find.textContaining('One-time ride · Thu'), findsNothing);
    await leave(tester);
  });

  testWidgets('within an hour of pickup there is no Cancel (too_close_to_pickup)', (tester) async {
    final r = await R6Robot.start(tester);
    final booked = await r.bookLater(thu9am);
    r.api.oneTimeDriverFound(booked.id, 'Farhan');
    r.clock.value = thu9am.subtract(const Duration(minutes: 40));
    await r.reopenHome();
    expect(r.tappable('cancel'), isFalse);
    expect(await r.errorCode(() => r.api.cancelRide(booked.id)), 'too_close_to_pickup');
    expect((await r.rideById(booked.id)).status, RideStatus.assigned);
    await leave(tester);
  });
}
