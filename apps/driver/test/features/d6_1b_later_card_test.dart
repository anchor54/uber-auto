import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/driver_harness.dart';
import '../helpers/d6_robot.dart';

/// D6.1b One-time ride card (later) (spec "D6.1b One-time ride card
/// (later)"): on Requests, a "One-time ride" card opening the same layout as
/// covering one ride, with a 5-minute window. No switch, location or radius
/// rules: it reaches Ravi with the switch off.
void main() {
  testWidgets('a later request: a "One-time ride" card on Requests, 5-minute window, no full-screen ring', (tester) async {
    final r = await d6App(tester);
    await r.signInToToday();
    r.api.addOneTimeRequest(later: true);
    final o = await r.latestRequest();
    expect(o.expiresAt.difference(o.openedAt), const Duration(minutes: 5));
    await r.settle();
    expect(D6Robot.requestCard, findsNothing, reason: 'later rides don\'t ring');
    await r.openRequests();
    expect(await r.shows('One-time ride'), isTrue);
    await r.see(r.key('requests.interested.${o.id}'));
    expect(r.tappable('requests.interested.${o.id}'), isTrue);
    await leave(tester);
  });

  testWidgets('interested from the card; the window closes after 5 minutes and Ravi is picked: an assigned ride', (tester) async {
    final r = await d6App(tester);
    await r.signInToToday();
    r.api.addOneTimeRequest(later: true);
    final o = await r.latestRequest();
    await r.openRequests();
    await r.tap('requests.interested.${o.id}');
    expect((await r.read(() => r.api.offer(o.id))).interested, isTrue);
    r.api.oneTimePicked(o.id);
    final rides = (await r.run(days: 8)).rides.where((x) => x.seriesId == null).toList();
    expect(rides, hasLength(1));
    expect(rides.single.status, RideStatus.assigned, reason: 'a later ride is assigned, like a cover ride');
    await leave(tester);
  });

  testWidgets('the card opens the one-ride layout', (tester) async {
    final r = await d6App(tester);
    await r.signInToToday();
    r.api.addOneTimeRequest(later: true);
    final o = await r.latestRequest();
    await r.openRequests();
    await r.tap('requests.card.${o.id}');
    expect(await r.shows('₹${o.farePerRide}'), isTrue);
    await r.see(r.key('detail.interested'));
    expect(r.key('detail.interested'), findsWidgets);
    await leave(tester);
  });
}
