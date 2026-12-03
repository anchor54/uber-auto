@Tags(['contract'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:driver/core/api.dart';
import 'package:driver/core/fake_api.dart';
import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// One script of D4 DriverApi calls (leave preview/add/list/change, regular
/// days, the day-off preview, slot release errors), run against the demo
/// backend and, when DRIVER_API_URL is set, against the real backend
/// (backend/API.md, "Driver can't make it and time off"). Both must answer
/// with the same shapes and the same error codes.
///
///   DRIVER_API_URL=http://localhost:8080 flutter test --tags contract
///
/// The backend must run with FIXED_OTP=123456, ENABLE_DEV_ROUTES=true and the
/// spec seed (live auto driver Anil, 9000000203). The leave is put 15–25
/// days ahead of the server clock (no rides there yet, so nothing is handed
/// over) and cancelled again; leave left over from an earlier run is
/// cancelled first.
void main() {
  HttpOverrides.global = null;
  final url = Platform.environment['DRIVER_API_URL'] ?? '';
  final driverPhone = Platform.environment['DRIVER_PHONE'] ?? '9000000203';

  final backends = <String, _Backend Function()>{
    'demo backend': _DemoBackend.new,
    if (url.isNotEmpty) 'real backend ($url)': () => _RealBackend(url),
  };

  for (final MapEntry(key: name, value: make) in backends.entries) {
    group('D4 $name', () {
      late _Backend b;
      late DateTime today;
      final rnd = Random();

      DateTime day(int n) => DateTime(today.year, today.month, today.day + n);

      Matcher code(Object c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

      setUpAll(() async {
        b = make();
        final phone = b is _DemoBackend ? FakeDriverApi.demoPhone : driverPhone;
        await b.api.sendOtp(phone);
        await b.api.verifyOtp(phone, FakeDriverApi.demoOtp);
        today = await b.today();
        for (final l in await b.api.leaves()) {
          await b.api.changeLeave(l.id, cancel: true);
        }
      });

      test('regular_days: a day off in 1..7 or null; slots with weekdays and times', () async {
        final d = await b.api.regularDays();
        if (d.dayOff != null) expect(d.dayOff, inInclusiveRange(1, 7));
        for (final r in d.riders) {
          expect(r.name, isNotEmpty);
          for (final s in r.slots) {
            expect(s.slotId, isNotEmpty);
            expect(s.weekday, inInclusiveRange(1, 7));
            expect(s.pickupTime, inInclusiveRange(0, 1439));
          }
        }
      });

      test('day_off.preview of the current day off releases nothing; a bad weekday is bad_weekday', () async {
        final d = await b.api.regularDays();
        if (d.dayOff != null) {
          final p = await b.api.dayOffPreview(d.dayOff);
          expect(p.slots, isEmpty);
          expect(p.dayOff, d.dayOff);
        }
        await expectLater(b.api.dayOffPreview(8), code('bad_weekday'));
      });

      test('slot.release of a slot that isn\'t this driver\'s: not_your_slot (or not_found)', () async {
        await expectLater(b.api.releaseSlotPreview(b.unknownId), code(anyOf('not_your_slot', 'not_found')));
        await expectLater(b.api.releaseSlot(b.unknownId), code(anyOf('not_your_slot', 'not_found')));
      });

      test('leave.preview: bad_range for the past, To before From, over 30 days', () async {
        await expectLater(b.api.leavePreview(from: day(-1), to: day(1)), code('bad_range'));
        await expectLater(b.api.leavePreview(from: day(5), to: day(4)), code('bad_range'));
        await expectLater(b.api.leavePreview(from: day(1), to: day(31)), code('bad_range'));
        final ok = await b.api.leavePreview(from: day(1), to: day(30));
        expect(ok.days, 30);
      });

      test('leave: add, list, overlap, shorten, cancel, already_ended', () async {
        final start = 15 + rnd.nextInt(10);
        final from = day(start), to = day(start + 2);

        final p = await b.api.leavePreview(from: from, to: to);
        expect(p.days, 3);
        expect(p.rideCount, p.rides.length);

        final l = await b.api.addLeave(from: from, to: to);
        expect(l.id, isNotEmpty);
        expect(l.from, from);
        expect(l.to, to);
        expect(l.days, 3);
        expect(l.backOn, day(start + 3));

        final listed = (await b.api.leaves()).firstWhere((x) => x.id == l.id);
        expect(listed.from, from);
        expect(listed.rideCount, listed.rides.length);

        await expectLater(b.api.addLeave(from: to, to: day(start + 4)), code('leave_overlaps'));

        final shorter = await b.api.changeLeave(l.id, toDate: from);
        expect(shorter.ridesCovered, isEmpty);
        expect((await b.api.leaves()).firstWhere((x) => x.id == l.id).to, from);

        final cancelled = await b.api.changeLeave(l.id, cancel: true);
        expect(cancelled.ridesCovered, isEmpty);
        expect((await b.api.leaves()).where((x) => x.id == l.id), isEmpty);
        await expectLater(b.api.changeLeave(l.id, cancel: true), code('already_ended'));
      });
    });
  }
}

abstract class _Backend {
  DriverApi get api;

  /// Today by the backend's clock.
  Future<DateTime> today();
  String get unknownId;
}

class _DemoBackend implements _Backend {
  _DemoBackend() {
    fake = FakeDriverApi(now: () => _now, seed: false, seedRun: true);
  }

  final DateTime _now = DateTime.now();
  late final FakeDriverApi fake;

  @override
  DriverApi get api => fake;

  @override
  Future<DateTime> today() async => DateTime(_now.year, _now.month, _now.day);

  @override
  String get unknownId => 'slot_nope';
}

class _RealBackend implements _Backend {
  _RealBackend(this.url) : api = HttpDriverApi(baseUrl: url, store: MemorySessionStore());

  final String url;

  @override
  final DriverApi api;

  @override
  String get unknownId => '00000000-0000-4000-8000-000000000000';

  /// The dev clock's now (moved on 0.6 s), as a date in IST.
  @override
  Future<DateTime> today() async {
    final res = await http.post(Uri.parse('$url/dev/clock/advance'),
        headers: {'content-type': 'application/json'}, body: jsonEncode({'minutes': 0.01}));
    expect(res.statusCode, 200, reason: res.body);
    final now = DateTime.parse((jsonDecode(res.body) as Map<String, dynamic>)['now'] as String)
        .toUtc()
        .add(const Duration(hours: 5, minutes: 30));
    return DateTime(now.year, now.month, now.day);
  }
}
