import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/r6_robot.dart';

/// R6.1 Plan a ride (spec "R6.1 Plan a ride"): Back; title "One-time
/// ride"; "Where to?"; Pickup (current location) and Drop-off; "When": Now
/// or Schedule for later; saved and recent places; "See ride options".
void main() {
  testWidgets('Home "Where to?" opens R6.1 with its title, fields, Now / Schedule for later', (tester) async {
    final r = await R6Robot.start(tester);
    await r.openBooking();
    expect(find.text('One-time ride'), findsWidgets);
    expect(find.text('Where to?'), findsWidgets);
    expect(await r.shows('Pickup'), isTrue);
    expect(await r.shows('Drop-off'), isTrue);
    expect(await r.shows('Now'), isTrue);
    expect(await r.shows('Schedule for later'), isTrue);
    await r.see(r.key('see_ride_options'));
    expect(r.key('see_ride_options'), findsWidgets);
    await leave(tester);
  });

  testWidgets('pickup defaults to the current location', (tester) async {
    final r = await R6Robot.start(tester);
    await r.openBooking();
    expect(await r.shows('Current location'), isTrue, reason: 'Pickup (current location)');
    await leave(tester);
  });

  testWidgets('See ride options waits for a drop-off; with Forum Mall it opens R6.2', (tester) async {
    final r = await R6Robot.start(tester);
    await r.openBooking();
    await r.see(r.key('see_ride_options'));
    expect(r.tappable('see_ride_options'), isFalse, reason: 'no drop-off yet');
    await r.chooseDrop();
    expect(r.tappable('see_ride_options'), isTrue);
    await r.seeRideOptions();
    expect(find.text('Choose a ride'), findsWidgets);
    await leave(tester);
  });

  testWidgets('Back returns to Home', (tester) async {
    final r = await R6Robot.start(tester);
    await r.openBooking();
    await r.tap('back');
    expect(R6Robot.bookRide, findsNothing);
    expect(r.key('home.whereTo'), findsOneWidget);
    await leave(tester);
  });
}
