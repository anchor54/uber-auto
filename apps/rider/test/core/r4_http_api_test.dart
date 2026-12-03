import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rider/core/http_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/session_store.dart';

/// HttpRiderApi reads R4's ride fields (backend/API.md, "Driver can't make it
/// and time off": "Ride objects gain is_cover, needs_driver_reason,
/// reason_line, finding, offer, regular_driver and regular_driver_next_date")
/// from rides.next and ride.get. The spec's running example: Priya's Wed 18
/// Nov 08:30 (03:00 UTC); Ravi on leave; Suresh covers.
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

  const ravi = {
    'id': 'd-ravi', 'name': 'Ravi Kumar', 'first_name': 'Ravi', 'phone': '9000000201', 'vehicle_type': 'auto',
    'vehicle_number': 'KA 05 AB 1234', 'plate': 'KA 05 AB 1234', 'vehicle_desc': 'Green auto · 3 seats',
    'rating': 4.8, 'upi_id': 'ravi@okaxis',
  };
  const suresh = {
    'id': 'd-suresh', 'name': 'Suresh M.', 'first_name': 'Suresh', 'phone': '9000000202', 'vehicle_type': 'auto',
    'vehicle_number': 'KA 03 MN 5678', 'plate': 'KA 03 MN 5678', 'vehicle_desc': 'Yellow auto · 3 seats',
    'rating': 4.7, 'upi_id': 'suresh@okicici',
  };

  /// A ride as the backend sends it; [r4] adds the R4 fields.
  Map<String, Object?> rideJson({
    String id = 'r-102',
    String status = 'assigned',
    String label = 'Driver confirmed',
    Map<String, Object?>? driver = ravi,
    Map<String, Object?>? r4,
    String? failReason,
  }) =>
      {
        'id': id, 'series_id': 's-17', 'slot_id': 'sl-3', 'local_date': '2026-11-18', 'weekday': 3, 'day': 'WED',
        'direction': 'outbound', 'pickup_at': '2026-11-18T03:00:00Z', 'drop_at': '2026-11-18T03:51:00Z',
        'busy_until': '2026-11-18T04:01:00Z', 'local_pickup_time': '08:30', 'local_drop_time': '09:21',
        'time_zone': 'Asia/Kolkata', 'status': status, 'state_label': label,
        'fare': 197, 'usual_payment': 'upi', 'vehicle_type': 'auto', 'travel_minutes': 51, 'distance_km': 15.1,
        'pickup': {'lat': 12.9352, 'lng': 77.6245, 'label': 'Koramangala'},
        'drop': {'lat': 12.9698, 'lng': 77.7178, 'label': 'Whitefield'},
        'rider_id': 'u-priya', 'rider': {'id': 'u-priya', 'name': 'Priya Sharma', 'first_name': 'Priya', 'phone': '9000000101'},
        'driver_id': driver?['id'], 'driver': driver, 'previous_driver_id': driver == null ? 'd-ravi' : null,
        'version': 4, 'reminder_sent_at': null, 'on_the_way_at': null, 'arrived_at': null, 'picked_up_at': null,
        'completed_at': null, 'no_show_at': null, 'failed_at': failReason == null ? null : '2026-11-18T02:50:00Z',
        'late_notice_at': null, 'running_late': false,
        'on_my_way_opens_at': '2026-11-18T02:00:00Z', 'sets_off_by': '2026-11-18T02:45:00Z', 'no_show_opens_at': null,
        'give_up_reason': null, 'fail_reason': failReason, 'close_reason': null, 'driver_paid_mark': null,
        'rider_paid_mark': null, 'payment_status': 'unmarked', 'rider_stars': null, 'rider_tags': <String>[],
        'rider_note': null, 'driver_flags': <String>[], 'pin': null, 'skip_reason': null, 'rider_changed': false,
        ...?r4,
      };

  test('rides.next: a ride needing a driver reads finding, the reason line and the regular driver', () async {
    final api = apiWith((_) => json({
          'rides': [
            rideJson(status: 'needs_driver', label: 'Finding another driver', driver: null, r4: {
              'is_cover': false,
              'needs_driver_reason': 'leave',
              'reason_line': 'Ravi is off on Wednesday',
              'finding': true,
              'offer': {'id': 'of-9', 'kind': 'ride', 'round': 1, 'status': 'open', 'expires_at': '2026-11-16T15:35:00Z'},
              'regular_driver': ravi,
              'regular_driver_next_date': '2026-11-20',
            }),
          ],
        }));
    final r = (await api.nextRides()).single;
    expect(sent.single.method, 'GET');
    expect(sent.single.url.path, '/v1/rides/next');
    expect(r.status, RideStatus.needsDriver);
    expect(r.driver, isNull);
    expect(r.finding, isTrue);
    expect(r.isCover, isFalse);
    expect(r.reasonLine, 'Ravi is off on Wednesday');
    expect(r.regularDriver?.name, 'Ravi Kumar');
    expect(r.regularDriverNextDate, DateTime(2026, 11, 20));
  });

  test('ride.get: a cover ride reads is_cover, the cover as driver and Ravi as the regular', () async {
    final api = apiWith((_) => json(rideJson(driver: suresh, r4: {
          'is_cover': true,
          'needs_driver_reason': 'leave',
          'reason_line': null,
          'finding': false,
          'offer': null,
          'regular_driver': ravi,
          'regular_driver_next_date': '2026-11-20',
        })));
    final r = await api.ride('r-102');
    expect(sent.single.url.path, '/v1/rides/r-102');
    expect(r.status, RideStatus.assigned);
    expect(r.isCover, isTrue);
    expect(r.finding, isFalse);
    expect(r.driver?.name, 'Suresh M.');
    expect(r.driver?.plate, 'KA 03 MN 5678');
    expect(r.regularDriver?.name, 'Ravi Kumar');
    expect(r.regularDriverNextDate, DateTime(2026, 11, 20));
  });

  test('a failed ride (no_driver) reads not finding', () async {
    final api = apiWith((_) => json({
          'rides': [
            rideJson(status: 'failed', label: 'No driver found', driver: null, failReason: 'no_driver', r4: {
              'is_cover': false, 'needs_driver_reason': 'gave_up', 'reason_line': "Ravi can't make this ride",
              'finding': false, 'offer': null, 'regular_driver': ravi, 'regular_driver_next_date': '2026-11-20',
            }),
          ],
        }));
    final r = (await api.nextRides()).single;
    expect(r.status, RideStatus.failed);
    expect(r.failReason, 'no_driver');
    expect(r.finding, isFalse);
  });

  test('a ride without the R4 fields reads as no cover, not finding, nulls', () async {
    final api = apiWith((_) => json({'rides': [rideJson()]}));
    final r = (await api.nextRides()).single;
    expect(r.isCover, isFalse);
    expect(r.finding, isFalse);
    expect(r.reasonLine, isNull);
    expect(r.regularDriver, isNull);
    expect(r.regularDriverNextDate, isNull);
  });

  test('null R4 fields read the same as absent ones', () async {
    final api = apiWith((_) => json({
          'rides': [
            rideJson(r4: {
              'is_cover': null, 'finding': null, 'reason_line': null, 'regular_driver': null,
              'regular_driver_next_date': null, 'offer': null, 'needs_driver_reason': null,
            }),
          ],
        }));
    final r = (await api.nextRides()).single;
    expect(r.isCover, isFalse);
    expect(r.finding, isFalse);
    expect(r.regularDriverNextDate, isNull);
  });
}
