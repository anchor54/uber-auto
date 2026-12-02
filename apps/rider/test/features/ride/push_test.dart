import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r2_robot.dart';

/// Ride pushes (backend/API.md "Pushes": ride_on_the_way, ride_arrived,
/// ride_completed, ride_no_show, ride_needs_driver …, each with `ride_id`):
/// Home reads rides.next on any ride push; a tapped push opens its ride;
/// Track ride asks for its ride at once instead of at the next poll.
void main() {
  testWidgets('Home registers the device for pushes once the rider has a commute', (tester) async {
    final r = await R2Robot.start(tester, push: FakePush());
    expect(r.api.pushTokens.toSet(), {'fake-push-token-0001'});
    await leave(tester);
  });

  testWidgets('no push token (permission refused): nothing is registered', (tester) async {
    final r = await R2Robot.start(tester, push: FakePush(deviceToken: null));
    expect(r.api.pushTokens, isEmpty);
    await leave(tester);
  });

  testWidgets('a ride push with the app open makes Home read rides.next again', (tester) async {
    final push = FakePush();
    final r = await R2Robot.start(tester, push: push);
    await r.minutesBeforePickup(20);
    expect(find.text('Driver confirmed'), findsWidgets);
    r.api.driverOnMyWay();
    final id = (await r.nextRide()).id;
    push.deliver(PushEvent(kind: 'ride_on_the_way', rideId: id, opened: false));
    await r.settle();
    expect(find.text('$driverName is on the way'), findsOneWidget, reason: 'no need to leave Home');
    await leave(tester);
  });

  testWidgets('tapping "Ravi is on the way" opens Track ride for that ride, once', (tester) async {
    final push = FakePush();
    final r = await R2Robot.start(tester, push: push);
    await r.minutesBeforePickup(20);
    r.api.driverOnMyWay();
    final id = (await r.nextRide()).id;
    push.deliver(PushEvent(kind: 'ride_on_the_way', rideId: id, opened: true));
    await r.settle();
    expect(find.byType(TrackRideScreen), findsOneWidget);
    // A second tap on the same ride doesn't stack another screen.
    r.api.arrive();
    push.deliver(PushEvent(kind: 'ride_arrived', rideId: id, opened: true));
    await r.settle();
    expect(find.byType(TrackRideScreen), findsOneWidget);
    expect(find.text('$driverName has arrived'), findsWidgets);
    await leave(tester);
  });

  testWidgets('opening the app from "You\'ve arrived" goes to pay and rate', (tester) async {
    final r = await R2Robot.start(tester);
    await r.minutesBeforePickup(20);
    r.api
      ..driverOnMyWay()
      ..arrive()
      ..start();
    r.clock.advance(const Duration(minutes: 60));
    r.api.end();
    final id = (await r.read(r.api.nextRides)).firstWhere((x) => x.status == RideStatus.completed).id;
    await leave(tester);
    final push = FakePush(launchEvent: PushEvent(kind: 'ride_completed', rideId: id, opened: true));
    await pumpRiderApp(tester, api: r.api, push: push, clock: r.clock);
    await r.settle();
    expect(find.byType(ArrivedScreen), findsOneWidget);
    expect(await push.takeLaunchEvent(), isNull, reason: 'taken once');
    await leave(tester);
  });

  testWidgets('a push for the open ride asks ride.live at once, not at the next poll', (tester) async {
    final push = FakePush();
    late _CountingApi api;
    final r = await R2Robot.start(tester, push: push, backend: (now) => api = _CountingApi(now: now));
    await r.trackWithDriverOnTheWay();
    final id = (await r.nextRide()).id;
    final before = api.liveCalls;

    r.api.arrive();
    push.deliver(PushEvent(kind: 'ride_arrived', rideId: id, opened: false));
    await tester.pump();
    await tester.pump();
    expect(api.liveCalls, before + 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('$driverName has arrived'), findsOneWidget);

    // A push about another ride is not this screen's business.
    push.deliver(const PushEvent(kind: 'ride_arrived', rideId: 'ride_other', opened: false));
    await tester.pump();
    await tester.pump();
    expect(api.liveCalls, before + 1);
    await leave(tester);
  });

  test('push data: ride_id is read; without a ride or series id it is ignored', () {
    expect(PushEvent.fromData({'kind': 'ride_on_the_way'}, opened: true), isNull);
    final e = PushEvent.fromData({'kind': 'ride_on_the_way', 'ride_id': 'r1', 'series_id': 's1'}, opened: false)!;
    expect([e.kind, e.rideId, e.opened], ['ride_on_the_way', 'r1', false]);
  });
}

class _CountingApi extends FakeRiderApi {
  _CountingApi({required super.now});
  int liveCalls = 0;

  @override
  Future<LiveRide> live(String id) {
    liveCalls++;
    return super.live(id);
  }
}
