import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// HttpRiderApi's R3 calls against canned responses in the shapes of
/// backend/API.md ("Skip, change and pause"): paths, methods, bodies, and
/// how each answer is read. The spec's running example: Priya's series S-17,
/// Wed 18 Nov 08:30 (03:00 UTC), Ravi.
void main() {
  late List<http.Request> sent;
  final store = MemorySessionStore()..token = 'tok';

  HttpRiderApi apiWith(http.Response Function(http.Request r) respond) {
    sent = [];
    return HttpRiderApi(
      baseUrl: 'http://api.test',
      store: store,
      client: MockClient((r) async {
        sent.add(r);
        return respond(r);
      }),
    );
  }

  http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
      body == null ? const [] : utf8.encode(jsonEncode(body)), status,
      headers: {'content-type': 'application/json; charset=utf-8'});

  Map<String, Object?> bodyOf(http.Request r) => r.body.isEmpty ? {} : jsonDecode(r.body) as Map<String, Object?>;

  const ravi = {
    'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi', 'phone': '9000000201', 'vehicle_type': 'auto',
    'vehicle_number': 'KA 05 AB 1234', 'plate': 'KA 05 AB 1234', 'vehicle_desc': 'Green auto · 3 seats',
    'rating': 4.8, 'upi_id': 'ravi@okaxis',
  };

  Map<String, Object?> rideJson({
    String id = 'r-102',
    String date = '2026-11-18',
    String direction = 'outbound',
    String pickupAt = '2026-11-18T03:00:00Z',
    String time = '08:30',
    String status = 'assigned',
    String label = 'Driver confirmed',
    String? skipReason,
    bool riderChanged = false,
    bool withDriver = true,
  }) =>
      {
        'id': id, 'series_id': 's-17', 'slot_id': 'sl-3', 'local_date': date, 'weekday': 3, 'day': 'WED',
        'direction': direction, 'pickup_at': pickupAt, 'drop_at': '2026-11-18T03:51:00Z',
        'busy_until': '2026-11-18T04:01:00Z', 'local_pickup_time': time, 'local_drop_time': '09:21',
        'time_zone': 'Asia/Kolkata', 'status': status, 'state_label': label,
        'fare': 197, 'usual_payment': 'upi', 'vehicle_type': 'auto', 'travel_minutes': 51, 'distance_km': 15.1,
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'rider_id': 'u-priya', 'rider': {'id': 'u-priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'phone': '9000000101'},
        'driver_id': withDriver ? 'd-ravi' : null, 'driver': withDriver ? ravi : null,
        'previous_driver_id': withDriver ? null : 'd-ravi',
        'version': 4, 'reminder_sent_at': null, 'on_the_way_at': null, 'arrived_at': null, 'picked_up_at': null,
        'completed_at': null, 'no_show_at': null, 'failed_at': null, 'late_notice_at': null, 'running_late': false,
        'on_my_way_opens_at': '2026-11-18T02:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z', 'no_show_opens_at': null,
        'give_up_reason': null, 'fail_reason': null, 'close_reason': null, 'driver_paid_mark': null,
        'rider_paid_mark': null, 'payment_status': 'unmarked', 'rider_stars': null, 'rider_tags': <String>[],
        'rider_note': null, 'driver_flags': <String>[], 'pin': null,
        'skip_reason': skipReason, 'rider_changed': riderChanged,
      };

  Map<String, Object?> pauseJson({String status = 'scheduled', String backOn = '2026-12-07', String lastDay = '2026-12-06'}) => {
        'id': 'p-1', 'series_id': 's-17', 'from_date': '2026-11-23', 'back_on': backOn, 'last_day': lastDay,
        'status': status, 'created_at': '2026-11-16T04:30:00Z', 'ended_early_at': null, 'cancelled_at': null,
      };

  Map<String, Object?> slotJson(int weekday, String day, {String time = '08:30', bool driver = true, bool finding = false}) => {
        'id': 'sl-$weekday', 'weekday': weekday, 'day': day, 'direction': 'outbound', 'timing': 'pickup_at',
        'arrive_by_time': null, 'local_pickup_time': time, 'estimated_drop_time': '09:21',
        'driver_id': driver ? 'd-ravi' : null, 'driver': driver ? ravi : null, 'active': true, 'finding_driver': finding,
      };

  Map<String, Object?> seriesJson({String status = 'active', Object? pause, List<Object?>? slots}) => {
        'id': 's-17', 'rider_id': 'u-priya', 'status': status, 'city': 'blr', 'vehicle_type': 'auto', 'ride_type': 'auto',
        'preferences': <String>[], 'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'}, 'time_zone': 'Asia/Kolkata',
        'start_date': '2026-11-16', 'distance_km': 15.1, 'travel_minutes': 51, 'suggested_fare': 197,
        'usual_payment': 'upi', 'requested_at': '2026-11-10T04:30:00Z', 'version': 3,
        'slots': slots ?? [slotJson(1, 'MON'), slotJson(3, 'WED'), slotJson(5, 'FRI')],
        'offer': null, 'pause': pause,
      };

  Map<String, Object?> err(String code, Object? state, [Map<String, Object?> extra = const {}]) =>
      {'code': code, 'message': 'Message for $code.', 'state': state, ...extra};

  Matcher code(String c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

  group('rides.skip', () {
    test('POST /v1/rides/skip {ride_ids} → the rides, skipped with skip_reason and rider_changed', () async {
      final api = apiWith((_) => json({
            'rides': [rideJson(status: 'skipped', label: 'Skipped', skipReason: 'rider', riderChanged: true, withDriver: false)],
          }));
      final rides = await api.skipRides(['r-102']);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/rides/skip');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(bodyOf(sent.single), {'ride_ids': ['r-102']});
      final r = rides.single;
      expect(r.status, RideStatus.skipped);
      expect(r.skipReason, SkipReason.rider);
      expect(r.riderChanged, isTrue);
      expect(r.driver, isNull);
    });

    test('a date not generated yet: {series_id, date, directions}', () async {
      final api = apiWith((_) => json({
            'rides': [
              rideJson(id: 'r-a', date: '2026-12-09', status: 'skipped', skipReason: 'rider', riderChanged: true, withDriver: false),
              rideJson(id: 'r-b', date: '2026-12-09', direction: 'return', status: 'skipped', skipReason: 'rider', riderChanged: true, withDriver: false),
            ],
          }));
      final rides = await api.skipDate('s-17', DateTime(2026, 12, 9), {RideDirection.outbound, RideDirection.returnLeg});
      expect(sent.single.url.path, '/v1/rides/skip');
      final b = bodyOf(sent.single);
      expect(b['series_id'], 's-17');
      expect(b['date'], '2026-12-09');
      expect((b['directions'] as List).toSet(), {'outbound', 'return'});
      expect(rides.map((r) => r.direction).toSet(), {RideDirection.outbound, RideDirection.returnLeg});
    });

    test('409 too_close_to_pickup lists the ride ids; 409 wrong_status', () async {
      var api = apiWith((_) => json(
          err('too_close_to_pickup', rideJson(), {'ride_ids': ['r-102'], 'cutoff_at': '2026-11-18T02:00:00Z'}), 409));
      try {
        await api.skipRides(['r-102', 'r-104']);
        fail('expected too_close_to_pickup');
      } on ApiException catch (e) {
        expect(e.code, 'too_close_to_pickup');
        expect(e.rideIds, ['r-102']);
      }
      api = apiWith((_) => json(err('wrong_status', rideJson(status: 'skipped')), 409));
      await expectLater(api.skipRides(['r-102']), code('wrong_status'));
    });

    test('a ride skipped by a pause reads skip_reason pause; an untouched ride has none', () async {
      var api = apiWith((_) => json(rideJson(status: 'skipped', label: 'Skipped', skipReason: 'pause', withDriver: false)));
      expect((await api.ride('r-102')).skipReason, SkipReason.pause);
      api = apiWith((_) => json(rideJson()));
      final r = await api.ride('r-102');
      expect(r.skipReason, isNull);
      expect(r.riderChanged, isFalse);
    });
  });

  group('rides.unskip', () {
    Map<String, Object?> preview({bool fits = true}) => {
          'ride_id': 'r-102', 'local_date': '2026-11-20', 'pickup_at': '2026-11-20T03:00:00Z',
          'local_pickup_time': '08:30', 'cutoff_at': '2026-11-20T02:00:00Z', 'fits': fits,
          'reason': fits ? null : 'next_ride', 'driver': {'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi'},
          'message': fits ? 'Ravi can still drive you.' : "Ravi can't make 08:30 on Fri 20 Nov.",
          'needs_confirmation': !fits,
        };

    test('preview: POST /v1/rides/{id}/unskip/preview → fits and the driver', () async {
      final api = apiWith((_) => json(preview()));
      final p = await api.unskipPreview('r-102');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/rides/r-102/unskip/preview');
      expect(p.fits, isTrue);
      expect(p.needsConfirmation, isFalse);
      expect(p.driver!.firstName, 'Ravi');
      expect(p.date, DateTime(2026, 11, 20));
      expect(p.pickupAt.toUtc(), DateTime.utc(2026, 11, 20, 3));
      expect(p.cutoffAt!.toUtc(), DateTime.utc(2026, 11, 20, 2));
    });

    test("preview that doesn't fit: reason and needs_confirmation", () async {
      final api = apiWith((_) => json(preview(fits: false)));
      final p = await api.unskipPreview('r-102');
      expect(p.fits, isFalse);
      expect(p.reason, 'next_ride');
      expect(p.needsConfirmation, isTrue);
    });

    test('unskip: {confirm_driver_change} → the ride', () async {
      var api = apiWith((_) => json(rideJson(riderChanged: true)));
      final r = await api.unskip('r-102');
      expect(sent.single.url.path, '/v1/rides/r-102/unskip');
      expect(bodyOf(sent.single)['confirm_driver_change'] ?? false, isFalse);
      expect(r.status, RideStatus.assigned);
      expect(r.driver!.firstName, 'Ravi');

      api = apiWith((_) => json(rideJson(status: 'needs_driver', label: 'Finding another driver', withDriver: false)));
      final moved = await api.unskip('r-102', confirmDriverChange: true);
      expect(bodyOf(sent.single)['confirm_driver_change'], isTrue);
      expect(moved.status, RideStatus.needsDriver);
    });

    test('409 needs_confirmation and not_rider_skipped', () async {
      var api = apiWith((_) => json(err('needs_confirmation', rideJson(status: 'skipped'), {'preview': preview(fits: false)}), 409));
      await expectLater(api.unskip('r-102'), code('needs_confirmation'));
      api = apiWith((_) => json(err('not_rider_skipped', rideJson()), 409));
      await expectLater(api.unskipPreview('r-102'), code('not_rider_skipped'));
    });
  });

  group('ride.change_time', () {
    Map<String, Object?> preview({bool fits = true, String time = '08:45', String at = '2026-11-18T03:15:00Z'}) => {
          'ride_id': 'r-102', 'local_date': '2026-11-18', 'old_pickup_at': '2026-11-18T03:00:00Z',
          'new_pickup_at': at, 'pickup_at': at, 'local_pickup_time': time, 'new_pickup_time': time,
          'arrive_by_time': null, 'cutoff_at': '2026-11-18T02:00:00Z', 'fits': fits,
          'reason': fits ? null : 'next_ride', 'clash': null,
          'driver': {'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi'},
          'message': '', 'needs_confirmation': !fits,
        };

    test('preview: POST …/change-time/preview {pickup_time: "08:45"} → new pickup, fits', () async {
      final api = apiWith((_) => json(preview()));
      final p = await api.changeTimePreview('r-102', time: 525);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/rides/r-102/change-time/preview');
      final b = bodyOf(sent.single);
      expect(b['pickup_time'] ?? b['time'], '08:45');
      expect(b['arrive_by'], isNull);
      expect(p.fits, isTrue);
      expect(p.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 3, 15));
      expect(p.oldPickupAt!.toUtc(), DateTime.utc(2026, 11, 18, 3));
      expect(p.date, DateTime(2026, 11, 18));
      expect(p.driver!.firstName, 'Ravi');
    });

    test('arrive-by: {arrive_by: "10:00"}; the server works out the pickup', () async {
      final api = apiWith((_) => json({...preview(time: '08:55', at: '2026-11-18T03:25:00Z'), 'arrive_by_time': '10:00'}));
      final p = await api.changeTimePreview('r-102', time: 600, timing: TimingMode.arriveBy);
      final b = bodyOf(sent.single);
      final sentArrival = b['arrive_by'] ?? (b['timing'] == 'arrive_by' ? b['time'] : null);
      expect(sentArrival, '10:00');
      expect(b['pickup_time'], isNull);
      expect(p.arriveByTime, 600);
      expect(p.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 3, 25));
    });

    test("preview that doesn't fit, with its reason", () async {
      final api = apiWith((_) => json(preview(fits: false, time: '09:30', at: '2026-11-18T04:00:00Z')));
      final p = await api.changeTimePreview('r-102', time: 570);
      expect(p.fits, isFalse);
      expect(p.reason, 'next_ride');
      expect(p.needsConfirmation, isTrue);
    });

    test('change: POST …/change-time with confirm_driver_change → the ride at its new time', () async {
      var api = apiWith((_) => json(rideJson(pickupAt: '2026-11-18T03:15:00Z', time: '08:45', riderChanged: true)));
      var r = await api.changeTime('r-102', time: 525);
      expect(sent.single.url.path, '/v1/rides/r-102/change-time');
      expect(bodyOf(sent.single)['pickup_time'] ?? bodyOf(sent.single)['time'], '08:45');
      expect(r.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 3, 15));
      expect(r.riderChanged, isTrue);

      api = apiWith((_) => json(rideJson(
          pickupAt: '2026-11-18T04:00:00Z', time: '09:30', status: 'needs_driver', label: 'Finding another driver',
          riderChanged: true, withDriver: false)));
      r = await api.changeTime('r-102', time: 570, confirmDriverChange: true);
      expect(bodyOf(sent.single)['confirm_driver_change'], isTrue);
      expect(r.status, RideStatus.needsDriver);
      expect(r.driver, isNull);
    });

    test('errors: 409 needs_confirmation, too_close_to_pickup, wrong_status; 422 bad_time', () async {
      for (final (status, c) in [(409, 'needs_confirmation'), (409, 'too_close_to_pickup'), (409, 'wrong_status'), (422, 'bad_time')]) {
        final api = apiWith((_) => json(err(c, rideJson()), status));
        await expectLater(api.changeTime('r-102', time: 570), code(c), reason: c);
      }
    });

    test('by series and date: POST /v1/series/{id}/dates/{date}/change-time[/preview] {direction, pickup_time}', () async {
      var api = apiWith((_) => json(preview()));
      final p = await api.changeDatePreview('s-17', DateTime(2026, 12, 9), RideDirection.returnLeg, time: 1125);
      expect(sent.single.url.path, '/v1/series/s-17/dates/2026-12-09/change-time/preview');
      var b = bodyOf(sent.single);
      expect(b['direction'], 'return');
      expect(b['pickup_time'] ?? b['time'], '18:45');
      expect(p.fits, isTrue);

      api = apiWith((_) => json(rideJson(riderChanged: true)));
      await api.changeDate('s-17', DateTime(2026, 12, 9), RideDirection.outbound, time: 525, confirmDriverChange: true);
      expect(sent.single.url.path, '/v1/series/s-17/dates/2026-12-09/change-time');
      b = bodyOf(sent.single);
      expect(b['direction'], 'outbound');
      expect(b['confirm_driver_change'], isTrue);

      api = apiWith((_) => json(err('bad_date', null), 422));
      await expectLater(api.changeDate('s-17', DateTime(2026, 12, 12), RideDirection.outbound, time: 525), code('bad_date'));
    });
  });

  group('slots.change_time', () {
    Map<String, Object?> weekday(int wd, String day, {bool fits = true, String? outcome}) => {
          'weekday': wd, 'day': day, 'direction': 'outbound', 'slot_id': 'sl-$wd', 'old_pickup_time': '08:30',
          'local_pickup_time': fits ? '08:15' : '09:30', 'arrive_by_time': null, 'first_date': '2026-11-18',
          'fits': fits, 'reason': fits ? null : 'next_ride',
          'driver': {'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi'},
          'message': '', 'needs_confirmation': !fits,
          if (outcome != null) ...{'outcome': outcome, 'rides_moved': fits ? 3 : 0, 'rides_waiting': fits ? 0 : 3},
        };

    test('preview: POST /v1/series/{id}/slots/change-time/preview {weekdays, direction, pickup_time} → per weekday', () async {
      final api = apiWith((_) => json({'series_id': 's-17', 'weekdays': [weekday(1, 'MON'), weekday(5, 'FRI', fits: false)]}));
      final list = await api.changeSlotsPreview('s-17', weekdays: {1, 5}, time: 495);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/slots/change-time/preview');
      final b = bodyOf(sent.single);
      expect((b['weekdays'] as List).toSet(), {1, 5});
      expect(b['direction'], 'outbound');
      expect(b['pickup_time'] ?? b['time'], '08:15');
      expect(list, hasLength(2));
      final mon = list.firstWhere((w) => w.weekday == 1);
      expect(mon.fits, isTrue);
      expect(mon.oldPickupTime, 510);
      expect(mon.pickupTime, 495);
      expect(mon.firstDate, DateTime(2026, 11, 18));
      expect(mon.direction, RideDirection.outbound);
      final fri = list.firstWhere((w) => w.weekday == 5);
      expect(fri.fits, isFalse);
      expect(fri.needsConfirmation, isTrue);
    });

    test('change: per weekday outcome, rides moved / waiting, and the series with finding_driver', () async {
      final api = apiWith((_) => json({
            'weekdays': [
              {...weekday(3, 'WED', fits: false, outcome: 'offered'), 'slot': slotJson(3, 'WED', time: '09:30', driver: false, finding: true)},
            ],
            'series': seriesJson(slots: [slotJson(1, 'MON'), slotJson(3, 'WED', time: '09:30', driver: false, finding: true), slotJson(5, 'FRI')]),
          }));
      final res = await api.changeSlots('s-17', weekdays: {3}, time: 570, confirmDriverChange: true);
      expect(sent.single.url.path, '/v1/series/s-17/slots/change-time');
      expect(bodyOf(sent.single)['confirm_driver_change'], isTrue);
      final w = res.weekdays.single;
      expect(w.outcome, 'offered');
      expect(w.ridesWaiting, 3);
      final wed = res.series!.slotFor(3, RideDirection.outbound)!;
      expect(wed.driver, isNull);
      expect(wed.findingDriver, isTrue);
      expect(wed.pickupTime, 570);
      expect(res.series!.slotFor(1, RideDirection.outbound)!.findingDriver, isFalse);
    });

    test('409 needs_confirmation; 422 bad_time / bad_weekday', () async {
      for (final (status, c) in [(409, 'needs_confirmation'), (422, 'bad_time'), (422, 'bad_weekday')]) {
        final api = apiWith((_) => json(err(c, null), status));
        await expectLater(api.changeSlots('s-17', weekdays: {3}, time: 570), code(c), reason: c);
      }
    });
  });

  group('series.pause', () {
    test('pause: POST /v1/series/{id}/pause {from_date, back_on} → 201, the pause and rides skipped', () async {
      final api = apiWith((_) => json({
            'pause': pauseJson(), 'rides_skipped': ['r-1', 'r-2', 'r-3'], 'commute_days': 6,
            'series': seriesJson(pause: pauseJson()),
          }, 201));
      final res = await api.pause('s-17', from: DateTime(2026, 11, 23), backOn: DateTime(2026, 12, 7));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/pause');
      final b = bodyOf(sent.single);
      expect(b['from_date'], '2026-11-23');
      expect(b['back_on'], '2026-12-07');
      expect(res.pause.id, 'p-1');
      expect(res.pause.from, DateTime(2026, 11, 23));
      expect(res.pause.backOn, DateTime(2026, 12, 7));
      expect(res.pause.lastDay, DateTime(2026, 12, 6));
      expect(res.pause.status, PauseStatus.scheduled);
      expect(res.ridesSkipped, ['r-1', 'r-2', 'r-3']);
      expect(res.commuteDays, 6);
      expect(res.series!.pause!.backOn, DateTime(2026, 12, 7));
    });

    test('the series object carries its pause (or null); a running pause makes it paused', () async {
      var api = apiWith((_) => json(seriesJson(status: 'paused', pause: pauseJson(status: 'running'))));
      var s = await api.getSeries('s-17');
      expect(s.status, SeriesStatus.paused);
      expect(s.pause!.status, PauseStatus.running);
      api = apiWith((_) => json(seriesJson()));
      s = await api.getSeries('s-17');
      expect(s.pause, isNull);
    });

    test('errors: 422 bad_range, 409 pause_exists, 409 wrong_status', () async {
      for (final (status, c) in [(422, 'bad_range'), (409, 'pause_exists'), (409, 'wrong_status')]) {
        final api = apiWith((_) => json(err(c, null, c == 'pause_exists' ? {'pause': pauseJson()} : const {}), status));
        await expectLater(api.pause('s-17', from: DateTime(2026, 11, 23), backOn: DateTime(2026, 12, 7)), code(c), reason: c);
      }
    });

    test('end early: POST /v1/series/{id}/end-pause {back_on} → restored and offered rides', () async {
      final api = apiWith((_) => json({
            'pause': pauseJson(status: 'running', backOn: '2026-11-30', lastDay: '2026-11-29'),
            'rides_restored': ['r-7', 'r-8'], 'rides_offered': ['r-9'],
            'series': seriesJson(status: 'paused', pause: pauseJson(status: 'running', backOn: '2026-11-30', lastDay: '2026-11-29')),
          }));
      final res = await api.endPause('s-17', backOn: DateTime(2026, 11, 30));
      expect(sent.single.url.path, anyOf('/v1/series/s-17/end-pause', '/v1/series/s-17/resume'));
      expect(bodyOf(sent.single)['back_on'], '2026-11-30');
      expect(res.pause.backOn, DateTime(2026, 11, 30));
      expect(res.ridesRestored, ['r-7', 'r-8']);
      expect(res.ridesOffered, ['r-9']);
    });

    test('end early with no date: the server picks tomorrow (no back_on sent)', () async {
      final api = apiWith((_) => json({'pause': pauseJson(status: 'ended'), 'rides_restored': <String>[], 'rides_offered': <String>[]}));
      await api.endPause('s-17');
      expect(bodyOf(sent.single)['back_on'], isNull);
    });

    test('end early errors: 409 no_pause, 422 bad_range', () async {
      for (final (status, c) in [(409, 'no_pause'), (422, 'bad_range')]) {
        final api = apiWith((_) => json(err(c, null), status));
        await expectLater(api.endPause('s-17', backOn: DateTime(2026, 11, 30)), code(c), reason: c);
      }
    });

    test('cancel: POST /v1/series/{id}/cancel-pause → 204; 409 already_started', () async {
      var api = apiWith((_) => http.Response('', 204));
      await api.cancelPause('s-17');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/series/s-17/cancel-pause');
      api = apiWith((_) => json(err('already_started', null), 409));
      await expectLater(api.cancelPause('s-17'), code('already_started'));
    });
  });

  group('schedule.month', () {
    Map<String, Object?> ride({
      String? id = 'r-102',
      String direction = 'outbound',
      String at = '2026-11-18T03:00:00Z',
      String time = '08:30',
      String status = 'assigned',
      String? skipReason,
      bool canChange = true,
      Object? paidMark,
    }) =>
        {
          'id': id, 'direction': direction, 'pickup_at': at, 'local_pickup_time': time, 'status': status,
          'state_label': null, 'skip_reason': skipReason, 'rider_changed': skipReason == 'rider',
          'driver': status == 'skipped' ? null : ravi, 'paid_mark': paidMark, 'payment_status': 'unmarked', 'fare': 197,
          'can_change': canChange, 'cutoff_at': '2026-11-18T02:00:00Z',
        };

    test('GET /v1/series/{id}/schedule?month=YYYY-MM → days, rides, pauses, summary', () async {
      final api = apiWith((_) => json({
            'series_id': 's-17',
            'month': '2026-11',
            'days': [
              {'date': '2026-11-16', 'day': 'MON', 'paused': false, 'rides': [ride(id: 'r-100', at: '2026-11-16T03:00:00Z', status: 'completed', canChange: false, paidMark: 'upi')]},
              {'date': '2026-11-18', 'day': 'WED', 'paused': false, 'rides': [
                ride(status: 'skipped', skipReason: 'rider'),
                ride(id: 'r-103', direction: 'return', at: '2026-11-18T13:00:00Z', time: '18:30'),
              ]},
              {'date': '2026-11-23', 'day': 'MON', 'paused': true, 'rides': [ride(id: 'r-110', at: '2026-11-23T03:00:00Z', status: 'skipped', skipReason: 'pause')]},
              {'date': '2026-11-30', 'day': 'MON', 'paused': false, 'rides': [ride(id: null, at: '2026-11-30T03:00:00Z', status: 'scheduled')]},
            ],
            'pauses': [pauseJson()],
            'summary': {'rides_taken': 1, 'rides_total': 24, 'rides_skipped': 2, 'paid_amount': 197},
          }));
      final m = await api.schedule('s-17', DateTime(2026, 11));
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/series/s-17/schedule');
      expect(sent.single.url.queryParameters['month'], '2026-11');
      expect(m.days, hasLength(4));

      final wed = m.day(DateTime(2026, 11, 18))!;
      expect(wed.rides, hasLength(2));
      final out = wed.rides.firstWhere((r) => r.direction == RideDirection.outbound);
      expect(out.status, RideStatus.skipped);
      expect(out.skipReason, SkipReason.rider);
      expect(out.riderChanged, isTrue);
      expect(out.canChange, isTrue);
      final ret = wed.rides.firstWhere((r) => r.direction == RideDirection.returnLeg);
      expect(ret.driver!.firstName, 'Ravi');
      expect(ret.pickupAt.toUtc(), DateTime.utc(2026, 11, 18, 13));

      final done = m.day(DateTime(2026, 11, 16))!.rides.single;
      expect(done.status, RideStatus.completed);
      expect(done.paidMark, 'upi');
      expect(done.canChange, isFalse);

      final paused = m.day(DateTime(2026, 11, 23))!;
      expect(paused.paused, isTrue);
      expect(paused.rides.single.skipReason, SkipReason.pause);

      final later = m.day(DateTime(2026, 11, 30))!.rides.single;
      expect(later.id, isNull);
      expect(later.status, isNull, reason: '"scheduled": not generated yet');

      expect(m.pauses.single.backOn, DateTime(2026, 12, 7));
      expect(m.summary.ridesTaken, 1);
      expect(m.summary.ridesTotal, 24);
      expect(m.summary.ridesSkipped, 2);
      expect(m.summary.paidAmount, 197);
    });

    test('403 forbidden for another rider\'s series', () async {
      final api = apiWith((_) => json(err('forbidden', null), 403));
      await expectLater(api.schedule('s-99', DateTime(2026, 11)), code('forbidden'));
    });
  });
}
