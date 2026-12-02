import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../helpers/series_fixtures.dart';

/// The demo backend plays one daily ride the way backend/API.md (R2) says,
/// with its hooks standing in for the driver.
void main() {
  late DateTime now;
  late FakeRiderApi api;

  /// Wed 21 Oct 9:00; the commute (every weekday 8:40, back 6:30 PM) gets
  /// Ravi when round 1 closes at 9:15. The first ride is Thu 22 Oct 8:40.
  setUp(() async {
    now = DateTime(2026, 10, 21, 9);
    api = FakeRiderApi(now: () => now);
    await api.sendOtp('9886054321');
    await api.verifyOtp('9886054321', FakeRiderApi.demoOtp);
    await api.createSeries(commuteRequest());
    now = now.add(const Duration(minutes: 15));
    await api.home(); // the round closes: Ravi is picked, the rides are made
  });

  final pickup = DateTime(2026, 10, 22, 8, 40);

  Future<String?> code(Future<Object?> Function() call) async {
    try {
      await call();
      return null;
    } on ApiException catch (e) {
      return e.code;
    }
  }

  test('rides.next: the next ride of the series, assigned to Ravi, "Driver confirmed"', () async {
    final rides = await api.nextRides();
    expect(rides, hasLength(1));
    final r = rides.single;
    expect(r.status, RideStatus.assigned);
    expect(r.stateLabel, 'Driver confirmed');
    expect(r.pickupAt, pickup);
    expect(r.driver!.firstName, 'Ravi');
    expect(r.direction, RideDirection.outbound);
  });

  test('on the way → arrived → picked up → completed, with the state labels of API.md', () async {
    final id = (await api.nextRides()).single.id;
    now = pickup.subtract(const Duration(minutes: 20));
    api.driverOnMyWay();
    var r = await api.ride(id);
    expect(r.status, RideStatus.onTheWay);
    expect(r.stateLabel, 'Ravi is on the way');

    var live = await api.live(id);
    expect(live.position, isNotNull);
    expect(live.etaMinutes, greaterThanOrEqualTo(1));
    expect(live.pin, isNull, reason: 'HLD: no PIN');
    expect(live.stale, isFalse);

    now = now.add(const Duration(minutes: 2));
    live = await api.live(id);
    expect(live.stale, isTrue, reason: 'over a minute old');
    expect(live.positionAgeSeconds, 120);

    api.arrive();
    r = await api.ride(id);
    expect(r.status, RideStatus.onTheWay);
    expect(r.stateLabel, 'Ravi has arrived');
    expect(r.arrivedAt, now);

    api.start();
    r = await api.ride(id);
    expect(r.pickedUpAt, now);
    expect(r.stateLabel, 'In the ride');

    now = now.add(const Duration(minutes: 40));
    api.end();
    r = await api.ride(id);
    expect(r.status, RideStatus.completed);
    expect(r.completedAt, now);
    expect((await api.nextRides()).map((x) => x.id), contains(id), reason: 'kept for an hour after completion');
  });

  test('ride.live: no position before On my way', () async {
    final id = (await api.nextRides()).single.id;
    final live = await api.live(id);
    expect(live.status, RideStatus.assigned);
    expect(live.position, isNull);
    expect(live.etaMinutes, isNull);
  });

  test('running late: only on the way and not picked up, once', () async {
    final id = (await api.nextRides()).single.id;
    expect(await code(() => api.runningLate(id)), 'wrong_status');
    now = pickup.subtract(const Duration(minutes: 20));
    api.driverOnMyWay();
    expect(await code(() => api.runningLate(id)), isNull);
    expect((await api.ride(id)).runningLate, isTrue);
    expect(await code(() => api.runningLate(id)), 'already_sent');
  });

  test('paid and rate: only once completed; rate once; marks saved', () async {
    final id = (await api.nextRides()).single.id;
    expect(await code(() => api.markPaid(id, PaymentMethod.upi)), 'not_completed');
    expect(await code(() => api.rate(id, stars: 5)), 'not_completed');
    now = pickup.subtract(const Duration(minutes: 20));
    api
      ..driverOnMyWay()
      ..arrive()
      ..start()
      ..end();
    expect((await api.markPaid(id, PaymentMethod.cash)).riderPaidMark, PaymentMethod.cash);
    expect((await api.markPaid(id, PaymentMethod.upi)).riderPaidMark, PaymentMethod.upi);
    final rated = await api.rate(id, stars: 4, tags: ['on_time', 'clean_vehicle'], note: 'Good');
    expect([rated.riderStars, rated.riderTags, rated.riderNote], [4, ['on_time', 'clean_vehicle'], 'Good']);
    expect(await code(() => api.rate(id, stars: 5)), 'already_rated');
  });

  test('a no-show leaves the return ride booked', () async {
    final first = (await api.nextRides()).single;
    now = pickup.subtract(const Duration(minutes: 20));
    api
      ..driverOnMyWay()
      ..arrive();
    now = pickup.add(const Duration(minutes: 10));
    api.driverNoShow();
    expect((await api.ride(first.id)).status, RideStatus.riderNoShow);
    expect((await api.ride(first.id)).stateLabel, 'Missed');
    now = now.add(const Duration(hours: 2));
    final next = (await api.nextRides()).single;
    expect(next.id, isNot(first.id));
    expect(next.status, RideStatus.assigned);
    expect(next.direction, RideDirection.returnLeg);
  });

  test('a give-up is "Finding another driver"; no driver is "No driver found"', () async {
    final id = (await api.nextRides()).single.id;
    api.driverGivesUp();
    var r = await api.ride(id);
    expect(r.status, RideStatus.needsDriver);
    expect(r.stateLabel, 'Finding another driver');
    api.noDriverFound();
    r = await api.ride(id);
    expect(r.status, RideStatus.failed);
    expect(r.stateLabel, 'No driver found');
  });

  test('an unknown ride is not_found', () async {
    expect(await code(() => api.ride('nope')), 'not_found');
    expect(await code(() => api.live('nope')), 'not_found');
  });
}
