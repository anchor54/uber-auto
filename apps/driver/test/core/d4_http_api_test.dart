import 'dart:convert';

import 'package:driver/core/http_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/core/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/d4_robot.dart' show isNamed;

/// HttpDriverApi's D4 calls against canned responses in the shapes of
/// backend/API.md ("Driver can't make it and time off"): paths, methods,
/// bodies, and how each answer is read. Ravi takes Wed 18 Nov off (Priya
/// 08:30, Ankit 09:50); Suresh covers Priya.
void main() {
  late List<http.Request> sent;
  final store = MemorySessionStore()..token = 'tok';

  HttpDriverApi apiWith(http.Response Function(http.Request r) respond) {
    sent = [];
    return HttpDriverApi(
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

  Map<String, Object?> err(String code, Object? state) => {'code': code, 'message': 'msg', 'state': state};

  Matcher apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

  Map<String, Object?> leaveRide(String id, String rider, String time, {String status = 'finding', Map<String, Object?>? cover}) => {
        'ride_id': id, 'local_date': '2026-11-18', 'day': 'WED', 'direction': 'outbound', 'local_pickup_time': time,
        'rider_id': 'u-$rider', 'rider_name': '$rider Sharma', 'status': cover == null ? 'needs_driver' : 'assigned',
        'cover_status': status, 'cover_label': cover == null ? 'Finding cover' : '${cover['name']} · auto',
        'cover': cover, 'offer_id': 'of-$id',
      };

  const suresh = {'id': 'd-suresh', 'name': 'Suresh M.', 'first_name': 'Suresh', 'vehicle_type': 'auto', 'vehicle_number': 'KA 03 MN 5678'};

  Map<String, Object?> leaveJson({String status = 'scheduled', List<Map<String, Object?>>? rides, String to = '2026-11-18'}) => {
        'id': 'l-1', 'driver_id': 'd-ravi', 'from_date': '2026-11-18', 'to_date': to, 'days': 1, 'back_on': '2026-11-19',
        'status': status, 'created_at': '2026-11-16T15:30:00Z', 'changed_at': null, 'cancelled_at': null,
        'ride_count': (rides ?? []).length,
        'rides': rides ?? [leaveRide('r-102', 'Priya', '08:30'), leaveRide('r-103', 'Ankit', '09:50')],
        'riders': <Object?>[],
      };

  Map<String, Object?> slotJson(String id, int weekday, String day, String rider, String time) => {
        'slot_id': id, 'series_id': 's-$rider', 'weekday': weekday, 'day': day, 'direction': 'outbound',
        'local_pickup_time': time, 'rider_id': 'u-$rider', 'rider_name': '$rider Sharma',
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
      };

  Map<String, Object?> rideJson({String id = 'r-102', String status = 'assigned', bool isCover = false}) => {
        'id': id, 'series_id': 's-17', 'slot_id': 'sl-3', 'local_date': '2026-11-18', 'weekday': 3, 'day': 'WED',
        'direction': 'outbound', 'pickup_at': '2026-11-18T03:00:00Z', 'drop_at': '2026-11-18T03:51:00Z',
        'busy_until': '2026-11-18T04:01:00Z', 'local_pickup_time': '08:30', 'local_drop_time': '09:21',
        'time_zone': 'Asia/Kolkata', 'status': status, 'state_label': 'Driver confirmed',
        'fare': 197, 'usual_payment': 'upi', 'vehicle_type': 'auto', 'travel_minutes': 51, 'distance_km': 15.1,
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'rider_id': 'u-Priya', 'rider': {'id': 'u-Priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'phone': '9000000101'},
        'driver_id': 'd-ravi', 'driver': null, 'version': 1, 'on_the_way_at': null, 'arrived_at': null,
        'picked_up_at': null, 'completed_at': null, 'no_show_at': null, 'failed_at': null, 'late_notice_at': null,
        'running_late': false, 'on_my_way_opens_at': '2026-11-18T02:00:00Z', 'no_show_opens_at': null,
        'give_up_reason': null, 'fail_reason': null, 'driver_paid_mark': null, 'rider_paid_mark': null,
        'driver_flags': <String>[], 'pin': null, 'is_cover': isCover, 'needs_driver_reason': null,
        'reminder_sent_at': null, 'sets_off_by': '2026-11-18T02:45:00Z', 'close_reason': null,
        'payment_status': 'unmarked', 'rider_stars': null, 'rider_tags': <String>[], 'rider_note': null,
      };

  group('leave', () {
    test('leave.preview: POST /v1/driver/leave/preview {from_date, to_date}; count, message, rides', () async {
      final api = apiWith((_) => json({
            'from_date': '2026-11-18', 'to_date': '2026-11-18', 'days': 1, 'ride_count': 2,
            'message': '2 rides need a cover',
            'rides': [leaveRide('r-102', 'Priya', '08:30'), leaveRide('r-103', 'Ankit', '09:50')],
            'riders': [
              {'rider_id': 'u-Priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'ride_count': 1, 'times': ['08:30'], 'rides': <Object?>[]},
              {'rider_id': 'u-Ankit', 'name': 'Ankit Sharma', 'first_name': 'Ankit', 'ride_count': 1, 'times': ['09:50'], 'rides': <Object?>[]},
            ],
          }));
      final p = await api.leavePreview(from: DateTime(2026, 11, 18), to: DateTime(2026, 11, 18));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/leave/preview');
      expect(bodyOf(sent.single), containsPair('from_date', '2026-11-18'));
      expect(bodyOf(sent.single), containsPair('to_date', '2026-11-18'));
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(p.days, 1);
      expect(p.rideCount, 2);
      expect(p.message, '2 rides need a cover');
      expect(p.rides.first.rideId, 'r-102');
      expect(p.rides.first.pickupTime, 8 * 60 + 30);
      expect(p.rides.first.riderName, 'Priya Sharma');
      expect(p.rides.first.date, DateTime(2026, 11, 18));
    });

    test('leave.preview: 422 bad_range', () async {
      final api = apiWith((_) => json(err('bad_range', null), 422));
      await expectLater(api.leavePreview(from: DateTime(2026, 11, 18), to: DateTime(2026, 11, 17)), apiError('bad_range'));
    });

    test('leave.add: POST /v1/driver/leave → 201 {leave, rides, offers}; the leave is read', () async {
      final api = apiWith((_) => json({
            'leave': leaveJson(),
            'rides': [rideJson(status: 'needs_driver')],
            'offers': [
              {'id': 'of-1', 'kind': 'ride', 'ride_id': 'r-102', 'round': 1, 'status': 'open', 'reason': 'leave',
               'opened_at': '2026-11-16T15:30:00Z', 'expires_at': '2026-11-16T15:35:00Z'},
            ],
          }, 201));
      final l = await api.addLeave(from: DateTime(2026, 11, 18), to: DateTime(2026, 11, 18));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/leave');
      expect(bodyOf(sent.single), containsPair('from_date', '2026-11-18'));
      expect(l.id, 'l-1');
      expect(l.from, DateTime(2026, 11, 18));
      expect(l.to, DateTime(2026, 11, 18));
      expect(l.backOn, DateTime(2026, 11, 19));
      expect(l.rides, hasLength(2));
      expect(isNamed(l.status, 'scheduled'), isTrue);
    });

    test('leave.add: 409 leave_overlaps with the leave in the way', () async {
      final api = apiWith((_) => json(err('leave_overlaps', leaveJson()), 409));
      await expectLater(api.addLeave(from: DateTime(2026, 11, 18), to: DateTime(2026, 11, 19)), apiError('leave_overlaps'));
    });

    test('leave.list: GET /v1/driver/leave; cover status finding / covered (with the cover) / no_cover', () async {
      final api = apiWith((_) => json({
            'leaves': [
              leaveJson(rides: [
                leaveRide('r-102', 'Priya', '08:30', status: 'covered', cover: suresh),
                leaveRide('r-103', 'Ankit', '09:50', status: 'no_cover'),
                leaveRide('r-104', 'Meera', '18:00'),
              ]),
            ],
          }));
      final list = await api.leaves();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/driver/leave');
      final rides = list.single.rides;
      expect(isNamed(rides[0].coverStatus, 'covered'), isTrue);
      expect(rides[0].cover?.name, 'Suresh M.');
      expect(rides[0].cover?.vehicleNumber, 'KA 03 MN 5678');
      expect(isNamed(rides[1].coverStatus, 'no_cover'), isTrue);
      expect(rides[1].cover, isNull);
      expect(isNamed(rides[2].coverStatus, 'finding'), isTrue);
      expect(rides[2].pickupTime, 18 * 60);
    });

    test('leave.change shorten: POST /v1/driver/leave/{id}/change {to_date}; returned / covered / still open', () async {
      final api = apiWith((_) => json({
            'leave': leaveJson(to: '2026-11-18'),
            'rides_returned': ['r-201', 'r-202'],
            'rides_covered': ['r-203'],
            'rides_still_open': <String>[],
          }));
      final res = await api.changeLeave('l-1', toDate: DateTime(2026, 11, 18));
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/leave/l-1/change');
      expect(bodyOf(sent.single), containsPair('to_date', '2026-11-18'));
      expect(res.ridesReturned, ['r-201', 'r-202']);
      expect(res.ridesCovered, ['r-203']);
      expect(res.ridesStillOpen, isEmpty);
      expect(res.leave?.to, DateTime(2026, 11, 18));
    });

    test('leave.change cancel: DELETE /v1/driver/leave/{id} or POST …/change {cancel: true}', () async {
      final api = apiWith((_) => json({
            'leave': leaveJson(status: 'cancelled'),
            'rides_returned': ['r-103'],
            'rides_covered': ['r-102'],
            'rides_still_open': <String>[],
          }));
      final res = await api.changeLeave('l-1', cancel: true);
      final r = sent.single;
      final viaDelete = r.method == 'DELETE' && r.url.path == '/v1/driver/leave/l-1';
      final viaPost = r.method == 'POST' && r.url.path == '/v1/driver/leave/l-1/change' && bodyOf(r)['cancel'] == true;
      expect(viaDelete || viaPost, isTrue, reason: '${r.method} ${r.url.path} ${r.body}');
      expect(res.ridesReturned, ['r-103']);
      expect(res.ridesCovered, ['r-102']);
    });

    test('leave.change: 409 already_ended', () async {
      final api = apiWith((_) => json(err('already_ended', leaveJson(status: 'cancelled')), 409));
      await expectLater(api.changeLeave('l-1', cancel: true), apiError('already_ended'));
    });
  });

  group('regular days', () {
    test('regular_days.get: GET /v1/driver/regular-days; day off and riders with slots', () async {
      final api = apiWith((_) => json({
            'day_off': 7,
            'day_off_name': 'SUN',
            'riders': [
              {
                'rider_id': 'u-Priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'series_id': 's-Priya',
                'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
                'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
                'slots': [slotJson('sl-1', 1, 'MON', 'Priya', '08:30'), slotJson('sl-3', 3, 'WED', 'Priya', '08:30')],
              },
            ],
          }));
      final d = await api.regularDays();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/v1/driver/regular-days');
      expect(d.dayOff, 7);
      final priya = d.riders.single;
      expect(priya.firstName, 'Priya');
      expect(priya.name, 'Priya Sharma');
      expect(priya.seriesId, 's-Priya');
      expect(priya.slots.map((s) => s.slotId), ['sl-1', 'sl-3']);
      expect(priya.slots[1].weekday, 3);
      expect(priya.slots[1].pickupTime, 8 * 60 + 30);
      expect(priya.slots[1].direction, RideDirection.outbound);
    });

    test('a driver with no fixed day off reads day_off null', () async {
      final api = apiWith((_) => json({'day_off': null, 'day_off_name': null, 'riders': <Object?>[]}));
      final d = await api.regularDays();
      expect(d.dayOff, isNull);
      expect(d.riders, isEmpty);
    });

    test('slot.release.preview: POST /v1/driver/slots/{id}/release/preview; the rides and message', () async {
      final api = apiWith((_) => json({
            'slot_id': 'sl-3',
            'slot': slotJson('sl-3', 3, 'WED', 'Priya', '08:30'),
            'rides': [rideJson(), rideJson(id: 'r-109')],
            'message': "From now on Priya's Wednesday rides go to another driver. Your other days with Priya stay.",
          }));
      final p = await api.releaseSlotPreview('sl-3');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/slots/sl-3/release/preview');
      expect(p.slotId, 'sl-3');
      expect(p.rides.map((x) => x.id), ['r-102', 'r-109']);
      expect(p.message, contains("Priya's Wednesday rides"));
    });

    test('slot.release: POST /v1/driver/slots/{id}/release; 409 not_your_slot', () async {
      var api = apiWith((_) => json({
            'slot': slotJson('sl-3', 3, 'WED', 'Priya', '08:30'),
            'offer': {'id': 'of-7', 'kind': 'slot', 'slot_id': 'sl-3', 'round': 1, 'status': 'open'},
            'rides': [rideJson(status: 'needs_driver')],
            'series': null,
          }));
      await api.releaseSlot('sl-3');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/slots/sl-3/release');

      api = apiWith((_) => json(err('not_your_slot', null), 409));
      await expectLater(api.releaseSlot('sl-9'), apiError('not_your_slot'));
    });

    test('day_off.preview: POST /v1/driver/day-off/preview {day_off: 5 | "FRI"}; slots and message', () async {
      final api = apiWith((_) => json({
            'day_off': 5,
            'day_off_name': 'FRI',
            'slots': [slotJson('sl-5', 5, 'FRI', 'Priya', '08:30'), slotJson('sl-15', 5, 'FRI', 'Ankit', '09:50')],
            'message': "You'll stop driving: Priya Friday 08:30, Ankit Friday 09:50. We'll find them new drivers.",
          }));
      final p = await api.dayOffPreview(5);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/day-off/preview');
      expect(bodyOf(sent.single)['day_off'], anyOf(5, 'FRI'));
      expect(p.dayOff, 5);
      expect(p.slots.map((s) => s.slotId), ['sl-5', 'sl-15']);
      expect(p.message, startsWith("You'll stop driving:"));
    });

    test('day_off.preview for "no fixed day off" sends day_off null', () async {
      final api = apiWith((_) => json({'day_off': null, 'day_off_name': null, 'slots': <Object?>[], 'message': ''}));
      final p = await api.dayOffPreview(null);
      final body = bodyOf(sent.single);
      expect(body.containsKey('day_off'), isTrue);
      expect(body['day_off'], isNull);
      expect(p.slots, isEmpty);
    });

    test('day_off.change: POST /v1/driver/day-off/change {day_off}; 422 bad_weekday', () async {
      var api = apiWith((_) => json({
            'driver': {'id': 'd-ravi', 'name': 'Ravi Kumar', 'day_off': 5, 'day_off_name': 'FRI', 'day_off_set': true},
            'day_off': 5,
            'slots_released': ['sl-5', 'sl-15'],
            'offers': <Object?>[],
          }));
      await api.changeDayOff(5);
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/v1/driver/day-off/change');
      expect(bodyOf(sent.single)['day_off'], anyOf(5, 'FRI'));

      api = apiWith((_) => json(err('bad_weekday', null), 422));
      await expectLater(api.changeDayOff(9), apiError('bad_weekday'));
    });
  });

  group('covers in rides and offers', () {
    test('rides.schedule reads is_cover', () async {
      final api = apiWith((_) => json({
            'from': '2026-11-18', 'to': '2026-11-18', 'days': 1, 'plan_paid_till': '2026-12-31',
            'ride_count': 2, 'regular_riders': 1,
            'rides': [rideJson(isCover: true), rideJson(id: 'r-103')],
          }));
      final run = await api.run(from: DateTime(2026, 11, 18));
      expect(run.rides[0].isCover, isTrue);
      expect(run.rides[1].isCover, isFalse);
    });

    test('a ride without is_cover reads false', () async {
      final ride = rideJson()..remove('is_cover');
      final api = apiWith((_) => json(ride));
      expect((await api.ride('r-102')).isCover, isFalse);
    });

    test('a one-ride offer in round 2 reads round 2', () async {
      final api = apiWith((_) => json({
            'id': 'of-2', 'kind': 'ride', 'series_id': 's-17', 'ride_id': 'r-102', 'round': 2, 'status': 'open',
            'reason': 'leave', 'outcome': null, 'opened_at': '2026-11-16T15:35:00Z', 'expires_at': '2026-11-16T15:40:00Z',
            'seconds_left': 240, 'can_respond': true, 'interested': false, 'interested_at': null, 'dismissed': false,
            'result': null, 'local_date': '2026-11-18', 'pickup_at': '2026-11-18T03:00:00Z', 'local_pickup_time': '08:30',
            'rider': {'first_name': 'Priya', 'name': 'Priya S.', 'rating': 4.8}, 'vehicle_type': 'auto',
            'preferences': <String>[], 'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
            'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'}, 'start_date': '2026-11-18',
            'distance_km': 15.1, 'travel_minutes': 51, 'fare_per_ride': 197, 'rides_per_month': 1, 'fare_per_month': 197,
            'usual_payment': 'upi',
            'slots': [
              {
                'weekday': 3, 'day': 'WED', 'direction': 'outbound', 'timing': 'pickup_at', 'arrive_by_time': null,
                'local_pickup_time': '08:30', 'estimated_drop_time': '09:21',
              },
            ],
          }));
      final o = await api.offer('of-2');
      expect(o.kind, OfferKind.ride);
      expect(o.round, 2);
    });
  });
}
