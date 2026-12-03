import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../helpers/r3_robot.dart' show thu22Oct, fri23Oct, mon26Oct, errorCode;
import '../helpers/series_fixtures.dart';

/// The demo backend plays R4 the way backend/API.md ("Driver can't make it
/// and time off", rider side) says: a ride that loses its driver is
/// needs_driver with `finding` and a reason line; a pick makes it a cover
/// (is_cover, the regular driver and their next date); no pick fails it
/// (no_driver); a skip while finding stops the search. Only that ride moves.
///
/// The commute: every weekday 8:40 AM, back 6:30 PM, Ravi from Thu 22 Oct.
void main() {
  late DateTime now;
  late FakeRiderApi api;

  setUp(() async {
    now = DateTime(2026, 10, 21, 9);
    api = FakeRiderApi(now: () => now);
    await api.sendOtp('9886054321');
    await api.verifyOtp('9886054321', FakeRiderApi.demoOtp);
    await api.createSeries(commuteRequest());
    now = now.add(const Duration(minutes: 15));
    await api.home(); // Ravi picked, two weeks of rides
  });

  Future<Ride> rideOn(DateTime day, [RideDirection d = RideDirection.outbound]) async {
    final list = await api.rides(from: day, days: 1);
    return list.firstWhere((r) => r.direction == d);
  }

  test('a new ride is no cover, not finding, no reason line; its regular driver is Ravi (or not given)', () async {
    final r = await rideOn(thu22Oct);
    expect(r.isCover, isFalse);
    expect(r.finding, isFalse);
    expect(r.reasonLine, isNull);
    expect(r.driver?.name, startsWith('Ravi'));
    if (r.regularDriver != null) expect(r.regularDriver!.name, startsWith('Ravi'));
  });

  test('driverCantMakeIt: needs_driver, no driver, finding, "Ravi can\'t make this ride", Ravi regular', () async {
    final id = (await rideOn(thu22Oct)).id;
    final hooked = api.driverCantMakeIt(id);
    expect(hooked.id, id);
    final r = await api.ride(id);
    expect(r.status, RideStatus.needsDriver);
    expect(r.driver, isNull);
    expect(r.finding, isTrue);
    expect(r.isCover, isFalse);
    expect(r.reasonLine, contains("Ravi can't make this ride"));
    expect(r.regularDriver?.name, startsWith('Ravi'));
    expect((await api.nextRides()).firstWhere((x) => x.id == id).finding, isTrue, reason: 'rides.next agrees');
  });

  test('only that ride moves: the same day\'s return and the next days stay with Ravi', () async {
    api.driverCantMakeIt((await rideOn(thu22Oct)).id);
    for (final x in [await rideOn(thu22Oct, RideDirection.returnLeg), await rideOn(fri23Oct), await rideOn(mon26Oct)]) {
      expect(x.status, RideStatus.assigned);
      expect(x.driver?.name, startsWith('Ravi'));
      expect(x.finding, isFalse);
    }
  });

  test('coverPicked: assigned to Suresh, is_cover, not finding; Ravi regular with his next date', () async {
    final ride = await rideOn(thu22Oct);
    api.driverCantMakeIt(ride.id);
    now = now.add(const Duration(minutes: 6));
    api.coverPicked(ride.id, 'Suresh');
    final r = await api.ride(ride.id);
    expect(r.status, RideStatus.assigned);
    expect(r.isCover, isTrue);
    expect(r.finding, isFalse);
    expect(r.driver?.name, startsWith('Suresh'));
    expect(r.driver!.plate, isNotEmpty);
    expect(r.driver!.rating, greaterThan(0));
    expect(r.regularDriver?.name, startsWith('Ravi'));
    final next = r.regularDriverNextDate;
    expect(next, isNotNull);
    expect(next!.isBefore(thu22Oct), isFalse);
    expect(next.isAfter(mon26Oct), isFalse, reason: 'Ravi drives the commute again within days');
  });

  test('a cover ride keeps its fare', () async {
    final ride = await rideOn(thu22Oct);
    api.driverCantMakeIt(ride.id);
    api.coverPicked(ride.id, 'Suresh');
    expect((await api.ride(ride.id)).fare, ride.fare);
  });

  test('noCover: failed, no_driver, not finding, no driver', () async {
    final ride = await rideOn(thu22Oct);
    api.driverCantMakeIt(ride.id);
    api.noCover(ride.id);
    final r = await api.ride(ride.id);
    expect(r.status, RideStatus.failed);
    expect(r.failReason, 'no_driver');
    expect(r.finding, isFalse);
    expect(r.driver, isNull);
  });

  test('the rider skips while finding: skipped, the search stops', () async {
    final ride = await rideOn(thu22Oct);
    api.driverCantMakeIt(ride.id);
    final skipped = (await api.skipRides([ride.id])).single;
    expect(skipped.status, RideStatus.skipped);
    expect(skipped.finding, isFalse);
    expect((await api.ride(ride.id)).finding, isFalse);
  });

  test('a needs_driver ride can still be skipped up to an hour before pickup, not after', () async {
    final ride = await rideOn(thu22Oct);
    api.driverCantMakeIt(ride.id);
    now = DateTime(2026, 10, 22, 8, 0);
    // too_close_to_pickup (or, if the demo backend has already failed the
    // search by now, wrong_status): either way it isn't skipped.
    expect(await errorCode(() => api.skipRides([ride.id])), anyOf('too_close_to_pickup', 'wrong_status'));
    expect((await api.ride(ride.id)).status, isNot(RideStatus.skipped));
  });
}
