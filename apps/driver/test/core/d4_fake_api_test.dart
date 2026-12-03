import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/d4_robot.dart' show isNamed, wed18Nov, thu19Nov, fri20Nov, sat21Nov, mon23Nov, wed25Nov, tue17Nov;

/// The demo backend plays D4 the way backend/API.md ("Driver can't make it
/// and time off") says: leave preview/add/list/change with the range,
/// overlap and 15-minute rules; cover status per ride; cancel/shorten gives
/// back only rides still finding cover; slot release and the day-off change
/// apply at once. Clock Mon 16 Nov 2026 21:00; Ravi drives Priya Mon/Wed/Fri
/// 08:30 and Ankit every weekday 09:50; day off SUN.
void main() {
  late DateTime now;
  late FakeDriverApi api;

  setUp(() async {
    now = DateTime(2026, 11, 16, 21);
    api = FakeDriverApi(now: () => now, seed: false, seedRun: true);
    await api.sendOtp(FakeDriverApi.demoPhone);
    await api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp);
  });

  Future<String?> code(Future<Object?> Function() call) async {
    try {
      await call();
      return null;
    } on ApiException catch (e) {
      return e.code;
    }
  }

  bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  Future<DriverRide?> held(String rider, DateTime day) async {
    for (final r in (await api.run(days: 14)).rides) {
      if (r.riderFirstName == rider && sameDay(r.date, day)) return r;
    }
    return null;
  }

  group('leave.preview', () {
    test('Wed 18 Nov: 2 rides need a cover, Priya 08:30 and Ankit 09:50', () async {
      final p = await api.leavePreview(from: wed18Nov, to: wed18Nov);
      expect(p.days, 1);
      expect(p.rideCount, 2);
      expect(p.message, '2 rides need a cover');
      expect(p.rides.map((x) => x.riderName.split(' ').first).toSet(), {'Priya', 'Ankit'});
      expect(p.rides.map((x) => x.pickupTime).toSet(), {8 * 60 + 30, 9 * 60 + 50});
    });

    test('Wed 18 – Fri 20: 3 days, 5 rides; nothing changes', () async {
      final p = await api.leavePreview(from: wed18Nov, to: fri20Nov);
      expect(p.days, 3);
      expect(p.rideCount, 5);
      expect(await held('Priya', wed18Nov), isNotNull);
      expect(await api.leaves(), isEmpty);
    });

    test('bad_range: From before today, To before From, over 30 days', () async {
      expect(await code(() => api.leavePreview(from: DateTime(2026, 11, 15), to: wed18Nov)), 'bad_range');
      expect(await code(() => api.leavePreview(from: fri20Nov, to: wed18Nov)), 'bad_range');
      expect(await code(() => api.leavePreview(from: wed18Nov, to: DateTime(2026, 12, 18))), 'bad_range', reason: '31 days');
      expect(await code(() => api.leavePreview(from: wed18Nov, to: DateTime(2026, 12, 17))), isNull, reason: '30 days is fine');
    });

    test('from today is allowed', () async {
      expect(await code(() => api.leavePreview(from: DateTime(2026, 11, 16), to: tue17Nov)), isNull);
    });

    test('rides on the way or within 15 minutes are left out', () async {
      now = DateTime(2026, 11, 18, 8);
      final priya = (await held('Priya', wed18Nov))!;
      await api.onMyWay(priya.id);
      var p = await api.leavePreview(from: wed18Nov, to: wed18Nov);
      expect(p.rides.map((x) => x.rideId), isNot(contains(priya.id)));
      expect(p.rideCount, 1);
      now = DateTime(2026, 11, 18, 9, 40); // Ankit's 09:50 is 10 minutes away
      p = await api.leavePreview(from: wed18Nov, to: wed18Nov);
      expect(p.rideCount, 0);
    });
  });

  group('leave.add / leave.list', () {
    test('the rides go to cover: needs_driver, out of the run, cover_status finding', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      expect(l.from, wed18Nov);
      expect(l.to, wed18Nov);
      expect(l.rideCount, 2);
      expect(await held('Priya', wed18Nov), isNull);
      expect(await held('Ankit', wed18Nov), isNull);
      expect(await held('Ankit', thu19Nov), isNotNull);
      expect(await held('Priya', fri20Nov), isNotNull);
      final listed = (await api.leaves()).single;
      expect(listed.id, l.id);
      expect(listed.rides, hasLength(2));
      expect(listed.rides.every((x) => isNamed(x.coverStatus, 'finding') && x.cover == null), isTrue);
    });

    test('back on: the day after the leave', () async {
      final l = await api.addLeave(from: wed18Nov, to: fri20Nov);
      expect(l.backOn, sat21Nov);
      expect(l.days, 3);
    });

    test('409 leave_overlaps for any shared day; adjacent is fine', () async {
      await api.addLeave(from: wed18Nov, to: thu19Nov);
      expect(await code(() => api.addLeave(from: thu19Nov, to: fri20Nov)), 'leave_overlaps');
      expect(await code(() => api.addLeave(from: tue17Nov, to: wed18Nov)), 'leave_overlaps');
      expect(await code(() => api.addLeave(from: fri20Nov, to: fri20Nov)), isNull);
      expect(await api.leaves(), hasLength(2));
    });

    test('add: bad_range as for the preview', () async {
      expect(await code(() => api.addLeave(from: DateTime(2026, 11, 10), to: wed18Nov)), 'bad_range');
      expect(await api.leaves(), isEmpty);
    });

    test('week() drops the rides on leave', () async {
      await api.addLeave(from: wed18Nov, to: wed18Nov);
      final week = await api.week(start: DateTime(2026, 11, 16));
      expect(week.rides.where((x) => sameDay(x.date, wed18Nov)), isEmpty);
      expect(week.rides.where((x) => sameDay(x.date, thu19Nov)), isNotEmpty);
    });
  });

  group('covers (hooks)', () {
    test('coverTaken: covered with the cover\'s name; noCoverFound: no_cover', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      final priya = l.rides.firstWhere((x) => x.riderName.startsWith('Priya'));
      final ankit = l.rides.firstWhere((x) => x.riderName.startsWith('Ankit'));
      api.coverTaken(priya.rideId, 'Suresh M.');
      api.noCoverFound(ankit.rideId);
      final now = (await api.leaves()).single;
      final p = now.rides.firstWhere((x) => x.rideId == priya.rideId);
      final a = now.rides.firstWhere((x) => x.rideId == ankit.rideId);
      expect(isNamed(p.coverStatus, 'covered'), isTrue);
      expect(p.cover?.name, 'Suresh M.');
      expect(isNamed(a.coverStatus, 'no_cover'), isTrue);
      expect(a.cover, isNull);
    });
  });

  group('leave.change', () {
    test('cancel before covers: rides back to Ravi (assigned); the leave goes; again is already_ended', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      final res = await api.changeLeave(l.id, cancel: true);
      expect(res.ridesReturned, hasLength(2));
      expect(res.ridesCovered, isEmpty);
      expect((await held('Priya', wed18Nov))?.status, RideStatus.assigned);
      expect((await held('Ankit', wed18Nov))?.status, RideStatus.assigned);
      expect(await api.leaves(), isEmpty);
      expect(await code(() => api.changeLeave(l.id, cancel: true)), 'already_ended');
    });

    test('cancel after a cover: the covered ride stays with the cover; the other comes back', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      final priya = l.rides.firstWhere((x) => x.riderName.startsWith('Priya'));
      api.coverTaken(priya.rideId, 'Suresh M.');
      final res = await api.changeLeave(l.id, cancel: true);
      expect(res.ridesCovered, [priya.rideId]);
      expect(res.ridesReturned, hasLength(1));
      expect(await held('Priya', wed18Nov), isNull);
      expect(await held('Ankit', wed18Nov), isNotNull);
    });

    test('a ride with no cover found stays failed after a cancel', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      final ankit = l.rides.firstWhere((x) => x.riderName.startsWith('Ankit'));
      api.noCoverFound(ankit.rideId);
      final res = await api.changeLeave(l.id, cancel: true);
      expect(res.ridesReturned, isNot(contains(ankit.rideId)));
      expect(await held('Ankit', wed18Nov), isNull);
    });

    test('shorten Wed–Fri to Wed: Thu and Fri come back; Wed stays on leave', () async {
      final l = await api.addLeave(from: wed18Nov, to: fri20Nov);
      final res = await api.changeLeave(l.id, toDate: wed18Nov);
      expect(res.ridesReturned, hasLength(3));
      expect((await api.leaves()).single.to, wed18Nov);
      expect(await held('Ankit', thu19Nov), isNotNull);
      expect(await held('Priya', fri20Nov), isNotNull);
      expect(await held('Ankit', fri20Nov), isNotNull);
      expect(await held('Priya', wed18Nov), isNull);
    });

    test('lengthen Wed to Thu: Thursday\'s ride goes to cover too', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      await api.changeLeave(l.id, toDate: thu19Nov);
      expect((await api.leaves()).single.to, thu19Nov);
      expect(await held('Ankit', thu19Nov), isNull);
    });

    test('a new To date over 30 days in all: bad_range', () async {
      final l = await api.addLeave(from: wed18Nov, to: wed18Nov);
      expect(await code(() => api.changeLeave(l.id, toDate: DateTime(2026, 12, 25))), 'bad_range');
    });
  });

  group('regular days', () {
    test('Priya Mon/Wed/Fri 08:30 and Ankit Mon–Fri 09:50; day off 7', () async {
      final d = await api.regularDays();
      expect(d.dayOff, 7);
      final priya = d.riders.firstWhere((x) => x.firstName == 'Priya');
      expect(priya.slots.map((s) => s.weekday).toSet(), {1, 3, 5});
      expect(priya.slots.every((s) => s.pickupTime == 8 * 60 + 30 && s.direction == RideDirection.outbound), isTrue);
      final ankit = d.riders.firstWhere((x) => x.firstName == 'Ankit');
      expect(ankit.slots.map((s) => s.weekday).toSet(), {1, 2, 3, 4, 5});
    });

    test('release preview lists the slot\'s future rides; nothing changes', () async {
      final wed = (await api.regularDays()).riders.firstWhere((x) => x.firstName == 'Priya').slots.firstWhere((s) => s.weekday == 3);
      final p = await api.releaseSlotPreview(wed.slotId);
      expect(p.rides.map((x) => x.date), containsAll([wed18Nov, wed25Nov]));
      expect(p.rides.every((x) => x.date.weekday == 3 && x.riderFirstName == 'Priya'), isTrue);
      expect(await held('Priya', wed18Nov), isNotNull);
    });

    test('release: the slot leaves regular days; its rides leave the run; others stay', () async {
      final wed = (await api.regularDays()).riders.firstWhere((x) => x.firstName == 'Priya').slots.firstWhere((s) => s.weekday == 3);
      await api.releaseSlot(wed.slotId);
      final priya = (await api.regularDays()).riders.firstWhere((x) => x.firstName == 'Priya');
      expect(priya.slots.map((s) => s.weekday).toSet(), {1, 5});
      expect(await held('Priya', wed18Nov), isNull);
      expect(await held('Priya', wed25Nov), isNull);
      expect(await held('Priya', mon23Nov), isNotNull);
      expect(await held('Ankit', wed18Nov), isNotNull);
      expect(await code(() => api.releaseSlot(wed.slotId)), anyOf('not_your_slot', 'not_found'));
    });

    test('someone else\'s slot: not_your_slot (or not_found)', () async {
      expect(await code(() => api.releaseSlotPreview('slot_not_ravis')), anyOf('not_your_slot', 'not_found'));
      expect(await code(() => api.releaseSlot('slot_not_ravis')), anyOf('not_your_slot', 'not_found'));
    });

    test('day-off preview FRI: Priya\'s and Ankit\'s Friday; nothing changes', () async {
      final p = await api.dayOffPreview(5);
      expect(p.slots, hasLength(2));
      expect(p.slots.every((s) => s.weekday == 5), isTrue);
      expect(p.message, contains("You'll stop driving:"));
      expect(p.message, contains('Priya'));
      expect(p.message, contains('Ankit'));
      expect((await api.regularDays()).dayOff, 7);
    });

    test('day-off preview SAT (no rides): no slots', () async {
      expect((await api.dayOffPreview(6)).slots, isEmpty);
    });

    test('change day off to FRI: day off 5; Friday slots and rides go; the rest stay', () async {
      await api.changeDayOff(5);
      final d = await api.regularDays();
      expect(d.dayOff, 5);
      expect(d.riders.expand((x) => x.slots).where((s) => s.weekday == 5), isEmpty);
      expect(await held('Priya', fri20Nov), isNull);
      expect(await held('Ankit', fri20Nov), isNull);
      expect(await held('Ankit', thu19Nov), isNotNull);
    });

    test('change day off to SAT: just the day off, nothing released', () async {
      await api.changeDayOff(6);
      expect((await api.regularDays()).dayOff, 6);
      expect(await held('Priya', fri20Nov), isNotNull);
    });

    test('a bad weekday: bad_weekday', () async {
      expect(await code(() => api.dayOffPreview(8)), 'bad_weekday');
      expect(await code(() => api.changeDayOff(0)), 'bad_weekday');
    });
  });
}
