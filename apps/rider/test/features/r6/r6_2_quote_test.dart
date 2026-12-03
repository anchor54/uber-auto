import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/models.dart';
import 'package:rider/ui/widgets.dart' show PrimaryButton;

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.2 Choose a ride (spec "R6.2 Choose a ride" and its design change):
/// one row per type with ₹{fare} and, for Now, "{n} min away" from the
/// nearest available driver or "None nearby"; "Pay the driver directly ·
/// {UPI or Cash}"; "Book {type}" / "Book {type} for {day} {time}".
void main() {
  Future<List<dynamic>> quoted(R6Robot r, {DateTime? later}) async {
    final places = await r.read(() => r.api.searchPlaces('Forum'));
    final home = (await r.read(() => r.api.searchPlaces('HSR'))).firstWhere((p) => p.id == 'home');
    final forum = places.firstWhere((p) => p.id == 'forum');
    final q = await r.read(() => r.api.oneTimeQuote(pickup: home, drop: forum, pickupAt: later));
    return q.rideTypes;
  }

  testWidgets('now: every ride type with its fare and "min away"; the route line; pay the driver directly', (tester) async {
    final r = await R6Robot.start(tester);
    await r.toQuote();
    expect(find.text('Choose a ride'), findsWidgets);
    for (final t in RideType.values) {
      expect(await r.shows(t.label), isTrue, reason: '${t.label} row');
    }
    expect(find.textContaining('min away'), findsWidgets);
    expect(find.textContaining(RegExp(r'km · about \d+ min')), findsWidgets, reason: '"{km} km · about {n} min"');
    expect(await r.shows('Pay the driver directly · '), isTrue);
    expect(await r.shows('Pay this fare to your driver at the end of the ride.'), isTrue);
    await leave(tester);
  });

  testWidgets('the fares on screen are the quote\'s (fare rules for the road distance)', (tester) async {
    final r = await R6Robot.start(tester);
    await r.toQuote();
    final options = await quoted(r);
    expect(options, hasLength(greaterThanOrEqualTo(2)));
    for (final o in options) {
      expect(o.fare, greaterThan(0));
      expect(await r.shows('₹${o.fare}'), isTrue, reason: '${(o.type as RideType).label} ₹${o.fare}');
    }
    await leave(tester);
  });

  testWidgets('Book {type} follows the picked row', (tester) async {
    final r = await R6Robot.start(tester);
    await r.toQuote();
    await r.pickType(RideType.auto);
    expect(R6Robot.buttonStarting('Book Auto'), findsOneWidget);
    await r.pickType(RideType.cabSedan);
    expect(R6Robot.buttonStarting('Book Cab · Sedan'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a type with no available driver now reads "None nearby" and can\'t be booked', (tester) async {
    final r = await R6Robot.start(tester, noDriverTypes: {RideType.cabSuv});
    await r.toQuote();
    expect(await r.shows('None nearby'), isTrue);
    final suv = (await quoted(r)).firstWhere((o) => o.type == RideType.cabSuv);
    expect(suv.noneNearby, isTrue);
    expect(suv.minAway, isNull);
    // Tapping the SUV row doesn't make it bookable.
    final row = find.text(RideType.cabSuv.label);
    await r.see(row);
    await tester.tap(row.first, warnIfMissed: false);
    await r.settle();
    final book = R6Robot.buttonStarting('Book Cab · SUV');
    expect(book.evaluate().isEmpty || !isTappable(tester, book), isTrue, reason: 'None nearby can\'t be booked now');
    await leave(tester);
  });

  testWidgets('later: no "min away"; Book {type} for {day} {time}', (tester) async {
    final r = await R6Robot.start(tester);
    await r.toQuote(later: thu9am);
    expect(find.textContaining('min away'), findsNothing, reason: 'for later rides the "min away" part is hidden');
    expect(find.text('None nearby'), findsNothing);
    await r.pickType(RideType.auto);
    final book = R6Robot.buttonStarting('Book Auto for ');
    expect(book, findsOneWidget);
    expect(tester.widget<PrimaryButton>(book).label, contains('9:00'), reason: '"Book Auto for Thu 9:00 AM"');
    final options = await quoted(r, later: thu9am);
    for (final o in options) {
      expect(o.minAway, isNull);
      expect(o.noneNearby, isFalse);
    }
    await leave(tester);
  });

  testWidgets('Back returns to R6.1 with the drop-off kept', (tester) async {
    final r = await R6Robot.start(tester);
    await r.toQuote();
    await r.tap('back');
    expect(R6Robot.bookRide, findsOneWidget);
    expect(await r.shows(forumMall), isTrue);
    expect(find.byKey(const Key('see_ride_options')), findsWidgets);
    await leave(tester);
  });
}
