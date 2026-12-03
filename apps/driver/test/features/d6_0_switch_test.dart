import 'package:driver/core/fake_api.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/driver_harness.dart';
import '../helpers/d6_robot.dart';

/// D6.0 Today: the one-time switch (spec "D6.0 Today: the one-time switch"
/// and its rules): in a free stretch "{from} – {to} · Free", a switch "Take
/// one-time rides", and when on "Requests stop at {time} so you're on time
/// for {rider} at {next pickup}." The server works out the stop time (next
/// regular pickup − travel − 10 min − 10 min). The app sends its location
/// every 30 seconds while the switch is on.
void main() {
  testWidgets('the free stretch shows the switch, off at first', (tester) async {
    final r = await d6App(tester);
    await r.signInToToday();
    await r.see(D6Robot.oneTimeSwitch);
    expect(D6Robot.oneTimeSwitch, findsOneWidget);
    expect(await r.shows('Take one-time rides'), isTrue);
    expect(await r.shows('· Free'), isTrue, reason: '"{from} – {to} · Free"');
    expect(r.switchOn, isFalse);
    expect(find.textContaining('Requests stop at'), findsNothing);
    await leave(tester);
  });

  testWidgets('on: "Requests stop at {time} so you\'re on time for Priya at 8:30 AM", the server\'s time', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    final s = await r.switchState();
    expect(s.open, isTrue);
    final stop = s.requestsStopAt as DateTime;
    expect(stop.isAfter(d6Now), isTrue);
    expect(stop.isAfter(priyaPickup.subtract(const Duration(minutes: 20))), isFalse,
        reason: 'pickup − travel − 10 − 10 is no later than 8:10');
    expect(await r.shows('Requests stop at ${hm12(stop)}'), isTrue);
    expect(await r.shows("so you're on time for Priya at 8:30 AM"), isTrue);
    await leave(tester);
  });

  testWidgets('off again: the stop line goes; the backend has it off', (tester) async {
    final r = await d6App(tester);
    await r.switchOnToday();
    await r.flipSwitch();
    expect(r.switchOn, isFalse);
    expect(find.textContaining('Requests stop at'), findsNothing);
    expect((await r.switchState()).open, isFalse);
    await leave(tester);
  });

  testWidgets('while on, the location goes every 30 seconds; not once off', (tester) async {
    late _RecordingApi api;
    final r = await d6App(tester, backend: (clock) => api = _RecordingApi(clock));
    await r.switchOnToday();
    final before = api.idleLocations;
    await r.tick(31);
    await r.tick(30);
    expect(api.idleLocations - before, greaterThanOrEqualTo(2), reason: 'every 30 seconds while on');
    await r.flipSwitch();
    final off = api.idleLocations;
    await r.tick(61);
    expect(api.idleLocations, off, reason: 'nothing sent once off');
    await leave(tester);
  });
}

class _RecordingApi extends FakeDriverApi {
  _RecordingApi(DateTime Function() now) : super(now: now, seed: false, seedRun: true);

  int idleLocations = 0;

  @override
  Future<void> sendLocationIdle(double lat, double lng, double accuracy) {
    idleLocations++;
    return super.sendLocationIdle(lat, lng, accuracy);
  }
}
