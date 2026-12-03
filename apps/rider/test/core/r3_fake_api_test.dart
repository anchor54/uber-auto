import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';

import '../helpers/r3_robot.dart'
    show
        atTime,
        apiError,
        errorCode,
        isNamed,
        thu22Oct,
        fri23Oct,
        mon26Oct,
        tue27Oct,
        wed28Oct,
        thu29Oct,
        fri30Oct,
        mon2Nov,
        wed4Nov,
        mon9Nov,
        wed11Nov,
        morningTime,
        returnTime,
        fitsTime,
        earlierFits,
        notFitTime;
import '../helpers/series_fixtures.dart';

/// The demo backend plays R3 the way backend/API.md ("Skip, change and
/// pause") says: the 1-hour cutoff on the earlier of the old and new pickup,
/// all-or-nothing skips, undo, the fit check (Ravi also drives someone at
/// 09:50 every weekday), one-date and weekday changes, and pause ranges.
///
/// The commute: every weekday 8:40 AM, back 6:30 PM, Ravi from Thu 22 Oct;
/// rides exist to Wed 4 Nov (14 days ahead of Wed 21 Oct).
void main() {
  late DateTime now;
  late FakeRiderApi api;
  late String seriesId;

  setUp(() async {
    now = DateTime(2026, 10, 21, 9);
    api = FakeRiderApi(now: () => now);
    await api.sendOtp('9886054321');
    await api.verifyOtp('9886054321', FakeRiderApi.demoOtp);
    seriesId = (await api.createSeries(commuteRequest())).id;
    now = now.add(const Duration(minutes: 15));
    await api.home(); // round 1 closes: Ravi, two weeks of rides
  });

  Future<Ride> rideOn(DateTime day, [RideDirection d = RideDirection.outbound]) async {
    final list = await api.rides(from: day, days: 1);
    return list.firstWhere((r) => r.direction == d);
  }

  Future<List<Ride>> ridesBetween(DateTime from, DateTime to) async {
    final days = to.difference(from).inDays + 1;
    return api.rides(from: from, days: days);
  }

  group('rides.skip', () {
    test('one ride: skipped, skip_reason rider, rider_changed, no driver; the return is untouched', () async {
      final r = await rideOn(wed28Oct);
      final out = await api.skipRides([r.id]);
      expect(out.single.id, r.id);
      final got = await api.ride(r.id);
      expect(got.status, RideStatus.skipped);
      expect(isNamed(got.skipReason, 'rider'), isTrue);
      expect(got.riderChanged, isTrue);
      expect(got.driver, isNull);
      expect(got.stateLabel, 'Skipped');
      final ret = await rideOn(wed28Oct, RideDirection.returnLeg);
      expect(ret.status, RideStatus.assigned);
      expect(ret.driver!.firstName, 'Ravi');
    });

    test('both rides of a day in one call', () async {
      final a = await rideOn(wed28Oct);
      final b = await rideOn(wed28Oct, RideDirection.returnLeg);
      final out = await api.skipRides([a.id, b.id]);
      expect(out.map((r) => r.status).toSet(), {RideStatus.skipped});
    });

    test('the cutoff: allowed until 1 hour before pickup, not at 1 hour', () async {
      final r = await rideOn(thu22Oct);
      now = atTime(thu22Oct, morningTime).subtract(const Duration(hours: 1));
      expect(await errorCode(() => api.skipRides([r.id])), 'too_close_to_pickup');
      expect((await api.ride(r.id)).status, RideStatus.assigned, reason: 'unchanged');
      now = now.subtract(const Duration(seconds: 1));
      expect(await errorCode(() => api.skipRides([r.id])), isNull);
      expect((await api.ride(r.id)).status, RideStatus.skipped);
    });

    test('all or nothing: one ride past the cutoff refuses the whole call', () async {
      final today = await rideOn(thu22Oct);
      final later = await rideOn(fri23Oct);
      now = DateTime(2026, 10, 22, 7, 45); // 55 min before 8:40
      await expectLater(api.skipRides([today.id, later.id]), throwsA(apiError('too_close_to_pickup')));
      expect((await api.ride(later.id)).status, RideStatus.assigned);
      expect((await api.ride(today.id)).status, RideStatus.assigned);
    });

    test('only assigned or needs_driver: skipping a skipped ride is wrong_status', () async {
      final r = await rideOn(wed28Oct);
      await api.skipRides([r.id]);
      expect(await errorCode(() => api.skipRides([r.id])), 'wrong_status');
    });

    test('a needs_driver ride can be skipped', () async {
      final r = await rideOn(wed28Oct);
      api.driverGivesUp(rideId: r.id);
      await api.skipRides([r.id]);
      expect((await api.ride(r.id)).status, RideStatus.skipped);
    });

    test('a date not generated yet: the rows are made early, already skipped', () async {
      expect(await api.rides(from: wed11Nov, days: 1), isEmpty, reason: 'beyond the 14-day horizon');
      final out = await api.skipDate(seriesId, wed11Nov, {RideDirection.outbound, RideDirection.returnLeg});
      expect(out, hasLength(2));
      final rows = await api.rides(from: wed11Nov, days: 1);
      expect(rows, hasLength(2));
      expect(rows.every((r) => r.status == RideStatus.skipped && isNamed(r.skipReason, 'rider')), isTrue);
    });

    test('skipDate for one direction only skips that leg', () async {
      final out = await api.skipDate(seriesId, wed28Oct, {RideDirection.returnLeg});
      expect(out.single.direction, RideDirection.returnLeg);
      expect((await rideOn(wed28Oct)).status, RideStatus.assigned);
      expect((await rideOn(wed28Oct, RideDirection.returnLeg)).status, RideStatus.skipped);
    });
  });

  group('rides.unskip', () {
    test('undo a skip: preview fits with Ravi; back to assigned with Ravi', () async {
      final r = await rideOn(fri30Oct);
      await api.skipRides([r.id]);
      final p = await api.unskipPreview(r.id);
      expect(p.fits, isTrue);
      expect(p.driver!.firstName, 'Ravi');
      final back = await api.unskip(r.id);
      expect(back.status, RideStatus.assigned);
      expect(back.driver!.firstName, 'Ravi');
      expect(back.pickupAt, atTime(fri30Oct, morningTime));
    });

    test('a ride that is not skipped, or was skipped by a pause: not_rider_skipped', () async {
      final r = await rideOn(fri30Oct);
      expect(await errorCode(() => api.unskipPreview(r.id)), 'not_rider_skipped');
      expect(await errorCode(() => api.unskip(r.id)), 'not_rider_skipped');
      await api.pause(seriesId, from: mon2Nov, backOn: DateTime(2026, 11, 4));
      final paused = await rideOn(mon2Nov);
      expect(isNamed(paused.skipReason, 'pause'), isTrue);
      expect(await errorCode(() => api.unskip(paused.id)), 'not_rider_skipped');
    });

    test('undo past the cutoff: too_close_to_pickup', () async {
      final r = await rideOn(fri23Oct);
      await api.skipRides([r.id]);
      now = DateTime(2026, 10, 23, 7, 50);
      expect(await errorCode(() => api.unskip(r.id)), 'too_close_to_pickup');
    });

    test('undo after Ravi took a cover ride in that gap: warn; on confirm needs_driver', () async {
      final r = await rideOn(fri30Oct);
      await api.skipRides([r.id]);
      api.addCoverRide(DateTime(2026, 10, 30, 8, 20), DateTime(2026, 10, 30, 9, 10));
      final p = await api.unskipPreview(r.id);
      expect(p.fits, isFalse);
      expect(p.needsConfirmation, isTrue);
      await expectLater(api.unskip(r.id), throwsA(apiError('needs_confirmation')));
      expect((await api.ride(r.id)).status, RideStatus.skipped, reason: 'nothing changed without confirming');
      final back = await api.unskip(r.id, confirmDriverChange: true);
      expect(back.status, RideStatus.needsDriver);
      expect(back.driver, isNull);
      expect(back.stateLabel, 'Finding another driver');
    });
  });

  group('ride.change_time (one date)', () {
    test('a time that fits: preview fits; the ride moves and keeps Ravi; rider_changed', () async {
      final r = await rideOn(wed28Oct);
      final p = await api.changeTimePreview(r.id, time: fitsTime);
      expect(p.fits, isTrue);
      expect(p.pickupAt, atTime(wed28Oct, fitsTime));
      expect(p.pickupTime, fitsTime);
      expect(p.driver!.firstName, 'Ravi');
      final moved = await api.changeTime(r.id, time: fitsTime);
      expect(moved.pickupAt, atTime(wed28Oct, fitsTime));
      expect(moved.status, RideStatus.assigned);
      expect(moved.driver!.firstName, 'Ravi');
      expect(moved.riderChanged, isTrue);
    });

    test('a time that does not fit: needs_confirmation, then needs_driver; next week stays with Ravi', () async {
      final r = await rideOn(wed28Oct);
      final p = await api.changeTimePreview(r.id, time: notFitTime);
      expect(p.fits, isFalse);
      expect(p.reason, isNotNull);
      expect(p.needsConfirmation, isTrue);
      expect(p.pickupAt, atTime(wed28Oct, notFitTime));

      await expectLater(api.changeTime(r.id, time: notFitTime), throwsA(apiError('needs_confirmation')));
      final same = await api.ride(r.id);
      expect(same.pickupAt, atTime(wed28Oct, morningTime));
      expect(same.driver!.firstName, 'Ravi');

      final moved = await api.changeTime(r.id, time: notFitTime, confirmDriverChange: true);
      expect(moved.pickupAt, atTime(wed28Oct, notFitTime));
      expect(moved.status, RideStatus.needsDriver);
      expect(moved.driver, isNull);
      expect(moved.riderChanged, isTrue);

      final nextWeek = await rideOn(wed4Nov);
      expect(nextWeek.pickupAt, atTime(wed4Nov, morningTime));
      expect(nextWeek.driver!.firstName, 'Ravi');
      final friday = await rideOn(fri30Oct);
      expect(friday.driver!.firstName, 'Ravi');
    });

    test('the cutoff uses the earlier of the old and new time', () async {
      final r = await rideOn(thu22Oct);
      now = DateTime(2026, 10, 22, 6, 50); // 8:40 → 7:45: cutoff 6:45
      expect(await errorCode(() => api.changeTimePreview(r.id, time: 465)), 'too_close_to_pickup');
      expect(await errorCode(() => api.changeTime(r.id, time: 465)), 'too_close_to_pickup');
      now = DateTime(2026, 10, 22, 6, 40);
      expect(await errorCode(() => api.changeTime(r.id, time: 465)), isNull);
      expect((await api.ride(r.id)).pickupAt, DateTime(2026, 10, 22, 7, 45));
    });

    test('moving later is allowed until 1 hour before the OLD pickup', () async {
      final r = await rideOn(thu22Oct);
      now = DateTime(2026, 10, 22, 7, 41);
      expect(await errorCode(() => api.changeTime(r.id, time: fitsTime)), 'too_close_to_pickup');
    });

    test('a skipped ride cannot be moved: wrong_status', () async {
      final r = await rideOn(wed28Oct);
      await api.skipRides([r.id]);
      expect(await errorCode(() => api.changeTime(r.id, time: fitsTime)), 'wrong_status');
    });

    test('by series and date: a date not generated yet gets its ride at the new time', () async {
      final p = await api.changeDatePreview(seriesId, wed11Nov, RideDirection.outbound, time: fitsTime);
      expect(p.fits, isTrue);
      final r = await api.changeDate(seriesId, wed11Nov, RideDirection.outbound, time: fitsTime);
      expect(r.pickupAt, atTime(wed11Nov, fitsTime));
      expect(r.riderChanged, isTrue);
      expect((await api.rides(from: wed11Nov, days: 1)).map((x) => x.id), contains(r.id));
    });

    test('by series and date: a date with no ride that weekday is bad_date', () async {
      final saturday = DateTime(2026, 10, 31);
      expect(await errorCode(() => api.changeDate(seriesId, saturday, RideDirection.outbound, time: fitsTime)), 'bad_date');
    });
  });

  group('slots.change_time (a weekday for good)', () {
    int slotTime(Series s, int weekday) => s.slotFor(weekday, RideDirection.outbound)!.pickupTime;

    test('fits: preview per weekday with its first date; nothing saved', () async {
      final p = await api.changeSlotsPreview(seriesId, weekdays: {3}, time: earlierFits);
      final w = p.single;
      expect(w.weekday, 3);
      expect(w.fits, isTrue);
      expect(w.pickupTime, earlierFits);
      expect(w.firstDate, wed28Oct);
      expect(slotTime(await api.getSeries(seriesId), 3), morningTime);
    });

    test('fits: the slot and every future Wednesday move; Ravi keeps it; outcome moved', () async {
      final out = await api.changeSlots(seriesId, weekdays: {3}, time: earlierFits);
      expect(isNamed(out.weekdays.single.outcome, 'moved'), isTrue);
      final s = await api.getSeries(seriesId);
      expect(slotTime(s, 3), earlierFits);
      expect(s.slotFor(3, RideDirection.outbound)!.driver!.firstName, 'Ravi');
      expect(slotTime(s, 1), morningTime, reason: 'Monday untouched');
      expect((await rideOn(wed28Oct)).pickupAt, atTime(wed28Oct, earlierFits));
      expect((await rideOn(wed4Nov)).pickupAt, atTime(wed4Nov, earlierFits));
      expect((await rideOn(thu29Oct)).pickupAt, atTime(thu29Oct, morningTime));
      expect((await rideOn(wed28Oct, RideDirection.returnLeg)).pickupAt, atTime(wed28Oct, returnTime));
    });

    test('a date changed by hand keeps its own time (rider_changed)', () async {
      final r = await rideOn(wed28Oct);
      await api.changeTime(r.id, time: fitsTime);
      await api.changeSlots(seriesId, weekdays: {3}, time: earlierFits);
      expect((await api.ride(r.id)).pickupAt, atTime(wed28Oct, fitsTime));
      expect((await rideOn(wed4Nov)).pickupAt, atTime(wed4Nov, earlierFits));
    });

    test("doesn't fit: needs_confirmation and nothing changes; confirmed: the slot loses Ravi, its rides need a driver", () async {
      final p = await api.changeSlotsPreview(seriesId, weekdays: {3}, time: notFitTime);
      expect(p.single.fits, isFalse);
      await expectLater(
        api.changeSlots(seriesId, weekdays: {3}, time: notFitTime),
        throwsA(apiError('needs_confirmation')),
      );
      expect(slotTime(await api.getSeries(seriesId), 3), morningTime);

      final out = await api.changeSlots(seriesId, weekdays: {3}, time: notFitTime, confirmDriverChange: true);
      expect(isNamed(out.weekdays.single.outcome, 'offered'), isTrue);
      final s = await api.getSeries(seriesId);
      final wed = s.slotFor(3, RideDirection.outbound)!;
      expect(wed.pickupTime, notFitTime);
      expect(wed.driver, isNull);
      expect(wed.findingDriver, isTrue);
      for (final d in [wed28Oct, wed4Nov]) {
        final r = await rideOn(d);
        expect(r.status, RideStatus.needsDriver, reason: '$d');
        expect(r.driver, isNull);
        expect(r.pickupAt, atTime(d, notFitTime));
      }
      expect(s.slotFor(1, RideDirection.outbound)!.driver!.firstName, 'Ravi');
      expect(s.slotFor(5, RideDirection.outbound)!.driver!.firstName, 'Ravi');
      expect(s.slotFor(3, RideDirection.returnLeg)!.driver!.firstName, 'Ravi', reason: 'the Wednesday return stays');
      expect((await rideOn(fri30Oct)).driver!.firstName, 'Ravi');
    });

    test('several weekdays in one call: one result per weekday', () async {
      final p = await api.changeSlotsPreview(seriesId, weekdays: {1, 5}, time: earlierFits);
      expect(p.map((w) => w.weekday).toList()..sort(), [1, 5]);
      await api.changeSlots(seriesId, weekdays: {1, 5}, time: earlierFits);
      final s = await api.getSeries(seriesId);
      expect(slotTime(s, 1), earlierFits);
      expect(slotTime(s, 5), earlierFits);
      expect(slotTime(s, 3), morningTime);
    });

    test('a weekday change never moves a ride past the cutoff', () async {
      now = DateTime(2026, 10, 22, 7, 50); // Thu 8:40 is past its cutoff
      await api.changeSlots(seriesId, weekdays: {4}, time: earlierFits);
      expect((await rideOn(thu22Oct)).pickupAt, atTime(thu22Oct, morningTime));
      expect((await rideOn(thu29Oct)).pickupAt, atTime(thu29Oct, earlierFits));
    });
  });

  group('series.pause', () {
    test('pause two weeks: every ride in the range skipped (pause), rows made early, Ravi keeps every slot', () async {
      final res = await api.pause(seriesId, from: mon26Oct, backOn: mon9Nov);
      expect(res.pause.from, mon26Oct);
      expect(res.pause.backOn, mon9Nov);
      expect(res.pause.lastDay, DateTime(2026, 11, 8));
      expect(isNamed(res.pause.status, 'scheduled'), isTrue);
      // 26 Oct – 6 Nov: 10 weekdays × 2 rides (4–6 Nov beyond the horizon, made early).
      expect(res.ridesSkipped, hasLength(20));
      final inRange = await ridesBetween(mon26Oct, DateTime(2026, 11, 8));
      expect(inRange, hasLength(20));
      expect(inRange.every((r) => r.status == RideStatus.skipped && isNamed(r.skipReason, 'pause')), isTrue);
      expect((await rideOn(fri23Oct)).status, RideStatus.assigned, reason: 'before the pause');
      final s = await api.getSeries(seriesId);
      expect(s.status, SeriesStatus.active, reason: 'not started yet');
      expect(s.pause!.backOn, mon9Nov);
      expect(s.slots.every((x) => x.driver?.firstName == 'Ravi'), isTrue);
    });

    test('range rules: from today on; back on 1 to 90 days after the start', () async {
      final yesterday = DateTime(2026, 10, 20);
      expect(await errorCode(() => api.pause(seriesId, from: yesterday, backOn: mon26Oct)), 'bad_range');
      expect(await errorCode(() => api.pause(seriesId, from: mon26Oct, backOn: mon26Oct)), 'bad_range');
      expect(await errorCode(() => api.pause(seriesId, from: mon26Oct, backOn: DateTime(2026, 10, 25))), 'bad_range');
      expect(await errorCode(() => api.pause(seriesId, from: mon26Oct, backOn: mon26Oct.add(const Duration(days: 91)))), 'bad_range');
      expect(await errorCode(() => api.pause(seriesId, from: mon26Oct, backOn: DateTime(2026, 10, 27))), isNull, reason: 'one day');
    });

    test('90 days is allowed', () async {
      expect(await errorCode(() => api.pause(seriesId, from: mon26Oct, backOn: DateTime(2027, 1, 24))), isNull);
    });

    test('one pause at a time: pause_exists; cancel before it starts restores every ride; then pause again', () async {
      final r = await rideOn(tue27Oct);
      await api.pause(seriesId, from: mon26Oct, backOn: mon2Nov);
      expect(await errorCode(() => api.pause(seriesId, from: mon9Nov, backOn: DateTime(2026, 11, 12))), 'pause_exists');
      await api.cancelPause(seriesId);
      final back = await api.ride(r.id);
      expect(back.status, RideStatus.assigned);
      expect(back.driver!.firstName, 'Ravi');
      expect((await api.getSeries(seriesId)).pause, isNull);
      expect(await errorCode(() => api.pause(seriesId, from: mon9Nov, backOn: DateTime(2026, 11, 12))), isNull);
    });

    test('cancel keeps the rides the rider skipped themselves', () async {
      final mine = await rideOn(tue27Oct);
      await api.skipRides([mine.id]);
      await api.pause(seriesId, from: mon26Oct, backOn: mon2Nov);
      await api.cancelPause(seriesId);
      final r = await api.ride(mine.id);
      expect(r.status, RideStatus.skipped);
      expect(isNamed(r.skipReason, 'rider'), isTrue);
      expect((await rideOn(wed28Oct)).status, RideStatus.assigned);
    });

    test('cancel after the start: already_started; with no pause: no_pause', () async {
      expect(await errorCode(() => api.cancelPause(seriesId)), 'no_pause');
      await api.pause(seriesId, from: mon26Oct, backOn: mon2Nov);
      now = DateTime(2026, 10, 26, 10);
      expect(await errorCode(() => api.cancelPause(seriesId)), 'already_started');
    });

    test('a pause from today: rides past the cutoff stay booked; the series is paused at once', () async {
      now = DateTime(2026, 10, 22, 7, 50); // 8:40 is 50 min away
      await api.pause(seriesId, from: thu22Oct, backOn: mon26Oct);
      expect((await rideOn(thu22Oct)).status, RideStatus.assigned);
      expect((await rideOn(thu22Oct, RideDirection.returnLeg)).status, RideStatus.skipped);
      expect((await rideOn(fri23Oct)).status, RideStatus.skipped);
      final s = await api.getSeries(seriesId);
      expect(s.status, SeriesStatus.paused);
      expect(isNamed(s.pause!.status, 'running'), isTrue);
    });

    test('the series is paused while today is inside the pause, active again from back-on', () async {
      await api.pause(seriesId, from: mon26Oct, backOn: mon2Nov);
      now = DateTime(2026, 10, 26, 0, 5);
      expect((await api.getSeries(seriesId)).status, SeriesStatus.paused);
      now = DateTime(2026, 11, 2, 0, 5);
      expect((await api.getSeries(seriesId)).status, SeriesStatus.active);
    });
  });

  group('series.end_pause', () {
    setUp(() async {
      await api.pause(seriesId, from: mon26Oct, backOn: mon9Nov);
      now = DateTime(2026, 10, 27, 9); // inside the pause
    });

    test('end early: rides from the new back-on return to Ravi; earlier ones stay skipped', () async {
      final res = await api.endPause(seriesId, backOn: fri30Oct);
      expect(res.pause.backOn, fri30Oct);
      expect(res.ridesOffered, isEmpty);
      expect(res.ridesRestored, isNotEmpty);
      final back = await rideOn(fri30Oct);
      expect(back.status, RideStatus.assigned);
      expect(back.driver!.firstName, 'Ravi');
      expect((await rideOn(mon2Nov)).status, RideStatus.assigned);
      final still = await rideOn(wed28Oct);
      expect(still.status, RideStatus.skipped);
      expect(isNamed(still.skipReason, 'pause'), isTrue);
    });

    test('a ride that no longer fits goes to needs_driver with an offer, without a warning', () async {
      api.addCoverRide(DateTime(2026, 10, 30, 8, 20), DateTime(2026, 10, 30, 9, 10));
      final res = await api.endPause(seriesId, backOn: fri30Oct);
      final clash = await rideOn(fri30Oct);
      expect(clash.status, RideStatus.needsDriver);
      expect(res.ridesOffered, [clash.id]);
      expect((await rideOn(fri30Oct, RideDirection.returnLeg)).status, RideStatus.assigned);
      expect((await rideOn(mon2Nov)).status, RideStatus.assigned);
    });

    test('the new back-on must be tomorrow or later and before the current one: bad_range', () async {
      expect(await errorCode(() => api.endPause(seriesId, backOn: tue27Oct)), 'bad_range', reason: 'today');
      expect(await errorCode(() => api.endPause(seriesId, backOn: mon9Nov)), 'bad_range', reason: 'not earlier');
      expect(await errorCode(() => api.endPause(seriesId, backOn: DateTime(2026, 11, 12))), 'bad_range');
    });

    test('ending a pause on its last day: bad_range', () async {
      now = DateTime(2026, 11, 8, 9); // last paused day; tomorrow is the back-on date
      expect(await errorCode(() => api.endPause(seriesId, backOn: mon9Nov)), 'bad_range');
    });

    test('the series is active again from the new back-on date', () async {
      await api.endPause(seriesId, backOn: wed28Oct);
      now = DateTime(2026, 10, 28, 0, 5);
      expect((await api.getSeries(seriesId)).status, SeriesStatus.active);
    });

    test('no pause: no_pause', () async {
      await api.endPause(seriesId, backOn: wed28Oct);
      now = DateTime(2026, 10, 29, 9);
      expect(await errorCode(() => api.endPause(seriesId, backOn: fri30Oct)), 'no_pause');
    });
  });

  group('schedule.month', () {
    test('each date with its rides, state, driver; skipped and paused days; summary', () async {
      final skipped = await rideOn(tue27Oct);
      await api.skipRides([skipped.id]);
      await api.pause(seriesId, from: fri30Oct, backOn: mon2Nov);
      final m = await api.schedule(seriesId, DateTime(2026, 10));
      DateTime d(DateTime x) => DateTime(x.year, x.month, x.day);
      final byDate = {for (final day in m.days) d(day.date): day};

      final wed = byDate[wed28Oct]!;
      expect(wed.rides, hasLength(2));
      expect(wed.rides.first.direction, RideDirection.outbound);
      expect(wed.rides.first.pickupAt, atTime(wed28Oct, morningTime));
      expect(wed.rides.first.driver!.firstName, 'Ravi');
      expect(wed.rides.first.canChange, isTrue);
      expect(wed.paused, isFalse);

      final tue = byDate[tue27Oct]!;
      final tueOut = tue.rides.firstWhere((r) => r.direction == RideDirection.outbound);
      expect(isNamed(tueOut.status, 'skipped'), isTrue);
      expect(isNamed(tueOut.skipReason, 'rider'), isTrue);

      expect(byDate[fri30Oct]!.paused, isTrue);
      expect(m.pauses, hasLength(1));
      expect(m.summary.ridesSkipped, greaterThanOrEqualTo(1));
      expect(m.summary.ridesTaken, 0);
    });

    test('a ride past the cutoff cannot be changed', () async {
      now = DateTime(2026, 10, 22, 7, 50);
      final m = await api.schedule(seriesId, DateTime(2026, 10));
      final thu = m.days.firstWhere((x) => x.date.day == 22 && x.date.month == 10);
      expect(thu.rides.firstWhere((r) => r.direction == RideDirection.outbound).canChange, isFalse);
      expect(thu.rides.firstWhere((r) => r.direction == RideDirection.returnLeg).canChange, isTrue);
    });

    test('dates beyond the 14-day horizon come back with no ride id yet', () async {
      final m = await api.schedule(seriesId, DateTime(2026, 11));
      final late = m.days.firstWhere((x) => x.date.day == 30);
      expect(late.rides, isNotEmpty);
      expect(late.rides.every((r) => r.id == null), isTrue);
      final early = m.days.firstWhere((x) => x.date.day == 2);
      expect(early.rides.every((r) => r.id != null), isTrue);
    });
  });
}
