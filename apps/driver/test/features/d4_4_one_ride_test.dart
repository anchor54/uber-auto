import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart';
import '../helpers/driver_harness.dart';

/// D4.4 One ride to cover and D4.5 Covering result (spec "D4.4 One ride to
/// cover", the compact Requests card, and D4.5). The demo seed's one-ride
/// offer: Kavya N., Tue 17 Nov 9:00 AM, Indiranagar → Manyata Tech Park,
/// 38 min, ₹155, usually cash; opened Mon 16 Nov 21:00 for 5 minutes.
void main() {
  Future<(D4Robot, Offer)> onRequests(WidgetTester tester) async {
    final r = await d4App(tester, offers: true);
    await r.signInToRequests();
    return (r, await r.rideOffer());
  }

  testWidgets('Requests card: "One ride", route, "{date} · {time} · cover for another driver", minutes left', (tester) async {
    final (r, o) = await onRequests(tester);
    expect(o.kind, OfferKind.ride);
    expect(o.round, 1);
    final card = r.key('requests.card.${o.id}');
    await r.see(card);
    expect(find.descendant(of: card, matching: find.text('One ride')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Indiranagar → Manyata Tech Park')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('cover for another driver')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining(minutes12(9 * 60))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('min left')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a round-2 offer is tagged "Still open"', (tester) async {
    final (r, _) = await onRequests(tester);
    final again = r.api.addRideOffer(round: 2);
    await r.openRequests();
    final card = r.key('requests.card.${again.id}');
    await r.see(card);
    expect(find.descendant(of: card, matching: find.text('Still open')), findsOneWidget);
    await leave(tester);
  });

  testWidgets('D4.4: One ride, Closes in, Cover one ride, date line, one ride only, route, fare, payment, the note', (tester) async {
    final (r, o) = await onRequests(tester);
    await r.tap('requests.card.${o.id}');
    expect(find.text('One ride'), findsWidgets);
    expect(find.textContaining('Closes in '), findsOneWidget);
    expect(find.text('Cover one ride'), findsOneWidget);
    expect(find.textContaining(minutes12(9 * 60)), findsWidgets);
    expect(await r.shows('This is one ride only.'), isTrue);
    expect(await r.shows('Indiranagar'), isTrue);
    expect(await r.shows('about 38 min later'), isTrue);
    expect(await r.shows('Fare, paid to you'), isTrue);
    expect(find.textContaining('₹155'), findsWidgets);
    expect(await r.shows('Usually pays by'), isTrue);
    expect(find.textContaining('Cash'), findsWidgets);
    expect(
        await r.shows("Saying you're interested isn't a booking. When this closes, one interested driver whose day fits is picked at random. If it's you, the ride joins your run for that day."),
        isTrue);
    expect(find.textContaining('Rides a month'), findsNothing, reason: 'one date only');
    expect(r.tappable('detail.interested'), isTrue);
    expect(r.tappable('detail.notForMe'), isTrue);
    await leave(tester);
  });

  testWidgets('I\'m interested → "Interested" with "Not interested any more"; withdrawing undoes it', (tester) async {
    final (r, o) = await onRequests(tester);
    await r.tap('requests.card.${o.id}');
    await r.tap('detail.interested');
    expect(find.text('Interested'), findsWidgets);
    await r.see(r.key('detail.withdraw'));
    expect(find.text('Not interested any more'), findsOneWidget);
    expect((await r.read(() => r.api.offer(o.id))).interested, isTrue);
    await r.tap('detail.withdraw');
    expect((await r.read(() => r.api.offer(o.id))).interested, isFalse);
    await leave(tester);
  });

  testWidgets('Not for me: the offer leaves Requests', (tester) async {
    final (r, o) = await onRequests(tester);
    await r.tap('requests.card.${o.id}');
    await r.tap('detail.notForMe');
    await r.openRequests();
    expect(r.key('requests.card.${o.id}'), findsNothing);
    await leave(tester);
  });

  testWidgets('D4.5: picked → "You\'re covering Kavya, …" on Requests; the ride joins Tuesday with a Cover tag', (tester) async {
    final (r, o) = await onRequests(tester);
    await r.interested(o);
    await r.advance(const Duration(minutes: 6));
    await r.openRequests();
    expect(await r.shows("You're covering Kavya"), isTrue);

    final run = await r.read(() => r.api.run(from: tue17Nov, days: 1));
    final cover = run.rides.firstWhere((x) => x.riderFirstName == 'Kavya');
    expect(cover.isCover, isTrue);
    expect(cover.pickupAt, DateTime(2026, 11, 17, 9));
    final ankit = run.rides.firstWhere((x) => x.riderFirstName == 'Ankit');
    expect(ankit.isCover, isFalse);

    await r.at(DateTime(2026, 11, 17, 7));
    await r.openToday();
    expect(await r.shows('Kavya'), isTrue);
    expect(find.text('Cover'), findsWidgets);
    await leave(tester);
  });

  testWidgets('D4.5: went to another driver → "This one went to another driver"; nothing joins the run', (tester) async {
    final (r, o) = await onRequests(tester);
    await r.interested(o);
    r.api.goesToAnotherDriver(o.id);
    await r.openRequests();
    expect(await r.shows('This one went to another driver'), isTrue);
    final run = await r.read(() => r.api.run(from: tue17Nov, days: 1));
    expect(run.rides.where((x) => x.riderFirstName == 'Kavya'), isEmpty);
    await leave(tester);
  });
}
