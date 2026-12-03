import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../helpers/r5_robot.dart'
    show
        apiError,
        atTime,
        dayLabel,
        dayMonth,
        isNamed,
        thu22Oct,
        fri23Oct,
        mon26Oct,
        wed21Oct,
        morningTime,
        returnTime;
import '../helpers/series_fixtures.dart';

/// The demo backend plays R5 the way backend/API.md ("Account and ending a
/// series") says. The commute: every weekday 8:40 AM, back 6:30 PM, Ravi from
/// Thu 22 Oct; the clock starts Wed 21 Oct 9:15 AM.
void main() {
  late DateTime now;
  late FakeRiderApi api;
  late String seriesId;

  Future<Ride> rideOn(DateTime day, [RideDirection d = RideDirection.outbound]) async {
    final list = await api.rides(from: day, days: 1);
    return list.firstWhere((r) => r.direction == d && r.date.day == day.day && r.date.month == day.month);
  }

  /// Plays [day]'s ride through to completed; leaves the clock at its drop-off.
  Future<Ride> complete(DateTime day) async {
    final id = (await rideOn(day)).id;
    now = atTime(day, morningTime - 10);
    api.driverOnMyWay(rideId: id);
    now = atTime(day, morningTime);
    api.arrive(rideId: id);
    api.start(rideId: id);
    now = atTime(day, morningTime + 45);
    return api.end(rideId: id);
  }

  setUp(() async {
    now = DateTime(2026, 10, 21, 9);
    api = FakeRiderApi(now: () => now);
    await api.sendOtp('9886054321');
    await api.verifyOtp('9886054321', FakeRiderApi.demoOtp);
    seriesId = (await api.createSeries(commuteRequest())).id;
    now = now.add(const Duration(minutes: 15));
    await api.home(); // Ravi; two weeks of rides
  });

  group('account', () {
    test('name, phone, one Active card with route, usual payment UPI, nothing past', () async {
      final a = await api.account();
      expect(a.name, demoRiderName);
      expect(a.phone, contains('9886054321'));
      expect(a.usualPayment, PaymentMethod.upi);
      expect(a.series.single.id, seriesId);
      expect(a.series.single.chip, 'Active');
      expect(a.past, isEmpty);
    });

    test('two series newest first; chips follow the status', () async {
      final second = await api.createSeries(commuteRequest(weekdays: {6}, returnTrip: false, rideType: RideType.auto));
      final a = await api.account();
      expect(a.series.map((c) => c.id).toList(), [second.id, seriesId]);
      expect(a.series.first.chip, 'Finding your driver');
    });

    test('a scheduled end: "Ends Fri 23 Oct" and the last-ride line; End now: under Past "Ended 21 Oct"', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id);
      var a = await api.account();
      expect(a.series.single.chip, 'Ends ${dayLabel(fri23Oct)}');
      expect(a.series.single.lastRideLine, startsWith('Your last ride is ${dayLabel(fri23Oct)}'));

      await api.keepSeries(seriesId);
      await api.endSeries(seriesId, now: true);
      a = await api.account();
      expect(a.series, isEmpty);
      expect(a.past.single.id, seriesId);
      expect(a.past.single.chip, 'Ended ${dayMonth(wed21Oct)}');
    });

    test('a pause shows "Paused until {back on}"', () async {
      await api.pause(seriesId, from: wed21Oct, backOn: mon26Oct);
      expect((await api.account()).series.single.chip, 'Paused until ${dayLabel(mon26Oct)}');
    });
  });

  group('end preview', () {
    test('choices: assigned rides more than 1 hour away in pickup order; never skipped; changes nothing', () async {
      final friMorning = await rideOn(fri23Oct);
      await api.skipRides([friMorning.id]);
      now = atTime(thu22Oct, 8 * 60); // 40 min before Thu's pickup
      final p = await api.endPreview(seriesId);
      final ids = p.lastRideChoices.map((c) => c.rideId).toList();
      expect(ids, isNot(contains((await rideOn(thu22Oct)).id)));
      expect(ids, isNot(contains(friMorning.id)));
      expect(ids.first, (await rideOn(thu22Oct, RideDirection.returnLeg)).id);
      final times = p.lastRideChoices.map((c) => c.pickupAt).toList();
      expect(times, [...times]..sort());
      expect(p.driverName, contains('Ravi'));
      final fri = p.lastRideChoices.firstWhere((c) => c.pickupAt.isAtSameMomentAs(atTime(fri23Oct, returnTime)));
      expect(fri.buttonLabel, 'End after ${dayLabel(fri23Oct)}');
      expect(fri.cancelCount, greaterThan(0));
      expect((await api.getSeries(seriesId)).endsOn, isNull);
    });

    test('finding_driver and ended series: wrong_status', () async {
      final second = await api.createSeries(commuteRequest(weekdays: {6}, returnTrip: false, rideType: RideType.auto));
      await expectLater(api.endPreview(second.id), throwsA(apiError('wrong_status')));
      await expectLater(api.endSeries(second.id, now: true), throwsA(apiError('wrong_status')));
      await api.endSeries(seriesId, now: true);
      await expectLater(api.endPreview(seriesId), throwsA(apiError('wrong_status')));
      await expectLater(api.endSeries(seriesId, now: true), throwsA(apiError('wrong_status')));
    });
  });

  group('end', () {
    test('with a last ride: ends_on, reason, later rides cancelled (series_ended), earlier unchanged, still active', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      final res = await api.endSeries(seriesId, lastRideId: last.id, reason: 'working_from_home');
      expect(res.endsOn, fri23Oct);
      expect(res.ended, isFalse);
      final mon = await rideOn(mon26Oct);
      expect(res.ridesCancelled, contains(mon.id));
      expect(mon.status, RideStatus.cancelled);
      expect(mon.cancelReason, 'series_ended');
      expect((await rideOn(fri23Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
      expect((await rideOn(thu22Oct)).status, RideStatus.assigned);
      final s = await api.getSeries(seriesId);
      expect(s.status, SeriesStatus.active);
      expect(s.endsOn, fri23Oct);
      expect(s.endReason, 'working_from_home');
    });

    test('rider-skipped rides after the last ride stay skipped', () async {
      final mon = await rideOn(mon26Oct);
      await api.skipRides([mon.id]);
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id);
      expect((await api.ride(mon.id)).status, RideStatus.skipped);
    });

    test('the series becomes ended at the first read after midnight past ends_on, once', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id);
      now = DateTime(2026, 10, 23, 23, 59);
      expect((await api.getSeries(seriesId)).status, SeriesStatus.active);
      now = DateTime(2026, 10, 24, 0, 1);
      final s = await api.getSeries(seriesId);
      expect(s.status, SeriesStatus.ended);
      expect(s.endedAt, isNotNull);
      final at = s.endedAt;
      now = DateTime(2026, 10, 24, 0, 2);
      expect((await api.getSeries(seriesId)).endedAt, at, reason: 'a second sweep changes nothing');
      expect((await api.home()).series.where((x) => x.id == seriesId), isEmpty);
    });

    test('End now: every ride ahead cancelled, ended at once, ends_on today', () async {
      final res = await api.endSeries(seriesId, now: true, reason: 'too_expensive');
      expect(res.ended, isTrue);
      final s = await api.getSeries(seriesId);
      expect(s.status, SeriesStatus.ended);
      expect(s.endsOn, wed21Oct);
      final ahead = await api.rides(from: thu22Oct, days: 10);
      expect(ahead.where((r) => r.seriesId == seriesId && r.status != RideStatus.cancelled && r.status != RideStatus.skipped), isEmpty);
      expect(res.ridesCancelled, contains((await rideOn(thu22Oct)).id));
    });

    test('a last ride under 1 hour away: too_close_to_pickup; not a future ride: not_a_future_ride', () async {
      now = atTime(thu22Oct, 7 * 60 + 45);
      final thu = await rideOn(thu22Oct);
      await expectLater(api.endSeries(seriesId, lastRideId: thu.id), throwsA(apiError('too_close_to_pickup')));
      final mon = await rideOn(mon26Oct);
      await api.skipRides([mon.id]);
      await expectLater(api.endSeries(seriesId, lastRideId: mon.id), throwsA(apiError('not_a_future_ride')));
      await expectLater(api.endSeries(seriesId, lastRideId: 'ride_nope'), throwsA(anyOf(apiError('not_a_future_ride'), apiError('not_found'))));
      expect((await api.getSeries(seriesId)).endsOn, isNull);
    });
  });

  group('keep', () {
    test('restores the cancelled rides to Ravi; ends_on cleared; again: no_end_scheduled', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id, reason: 'working_from_home');
      final mon = await rideOn(mon26Oct);
      now = DateTime(2026, 10, 22, 10); // Thu
      final res = await api.keepSeries(seriesId);
      expect(res.ridesRestored, contains(mon.id));
      expect(res.series.endsOn, isNull);
      final back = await api.ride(mon.id);
      expect(back.status, RideStatus.assigned);
      expect(back.driver?.firstName, 'Ravi');
      expect((await api.getSeries(seriesId)).endReason, isNull);
      await expectLater(api.keepSeries(seriesId), throwsA(apiError('no_end_scheduled')));
    });

    test('a ride the driver filled meanwhile comes back needs_driver (offered)', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id);
      final mon = await rideOn(mon26Oct);
      api.addCoverRide(atTime(mon26Oct, morningTime - 10), atTime(mon26Oct, morningTime + 30));
      final res = await api.keepSeries(seriesId);
      expect(res.ridesOffered, contains(mon.id));
      expect((await api.ride(mon.id)).status, RideStatus.needsDriver);
      expect((await rideOn(mon26Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
    });

    test('after the series ended: already_ended', () async {
      final last = await rideOn(fri23Oct, RideDirection.returnLeg);
      await api.endSeries(seriesId, lastRideId: last.id);
      now = DateTime(2026, 10, 24, 0, 1);
      await expectLater(api.keepSeries(seriesId), throwsA(apiError('already_ended')));
    });
  });

  group('usual payment', () {
    test('cash: on the series and the rides ahead; ended: 409 ended', () async {
      final s = await api.setUsualPayment(seriesId, PaymentMethod.cash);
      expect(s.usualPayment, PaymentMethod.cash);
      expect((await api.getSeries(seriesId)).usualPayment, PaymentMethod.cash);
      expect((await rideOn(mon26Oct)).usualPayment, PaymentMethod.cash);
      expect((await api.account()).usualPayment, PaymentMethod.cash);
      await api.endSeries(seriesId, now: true);
      await expectLater(api.setUsualPayment(seriesId, PaymentMethod.upi), throwsA(apiError('ended')));
    });
  });

  group('history and paid marks', () {
    test('past rides with an outcome, newest first; marks; 7-day window; not_completed', () async {
      final thu = await complete(thu22Oct);
      final fri = await complete(fri23Oct);
      await api.markPaid(fri.id, PaymentMethod.upi);
      now = DateTime(2026, 10, 24, 10);
      final m = await api.history(DateTime(2026, 10));
      final ids = m.rides.map((r) => r.id).toList();
      expect(ids.indexOf(fri.id), lessThan(ids.indexOf(thu.id)));
      expect(ids, isNot(contains((await rideOn(mon26Oct)).id)), reason: 'booked rides are not listed');
      final friRow = m.rides.firstWhere((r) => r.id == fri.id);
      final thuRow = m.rides.firstWhere((r) => r.id == thu.id);
      expect(isNamed(friRow.outcome, 'completed'), isTrue);
      expect(friRow.paidMark, PaymentMethod.upi);
      expect(friRow.paidLabel, 'UPI');
      expect(thuRow.paidMark, isNull);
      expect(thuRow.paidLabel, 'Not marked');
      expect(thuRow.canMarkPaid, isTrue);

      await expectLater(api.markPaid((await rideOn(mon26Oct)).id, PaymentMethod.cash), throwsA(apiError('not_completed')));

      now = DateTime(2026, 10, 30, 12); // 8 days after Thu's ride
      expect((await api.history(DateTime(2026, 10))).rides.firstWhere((r) => r.id == thu.id).canMarkPaid, isFalse);
      await expectLater(api.markPaid(thu.id, PaymentMethod.cash), throwsA(apiError('too_late')));
      expect((await api.ride(thu.id)).riderPaidMark, isNull);
    });

    test('bad_month: the future, and more than 5 months back', () async {
      await api.history(DateTime(2026, 5)); // 5 before October: fine
      await expectLater(api.history(DateTime(2026, 4)), throwsA(apiError('bad_month')));
      await expectLater(api.history(DateTime(2026, 11)), throwsA(apiError('bad_month')));
    });
  });

  test('sign out: the session is gone; the series and rides are unaffected', () async {
    await api.signOut();
    expect(await api.restoreSession(), isNull);
    expect(api.series!.status, SeriesStatus.active);
  });
}
