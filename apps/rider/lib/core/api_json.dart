/// JSON shapes of the backend API (backend/API.md), mapped to the app's models.
library;

import 'models.dart';
import 'schedule.dart';

String timingKey(TimingMode t) => switch (t) {
      TimingMode.pickupAt => 'pickup_at',
      TimingMode.arriveBy => 'arrive_by',
    };

TimingMode timingFrom(Object? s) => s == 'arrive_by' ? TimingMode.arriveBy : TimingMode.pickupAt;

String directionKey(RideDirection d) => d == RideDirection.returnLeg ? 'return' : 'outbound';

RideDirection directionFrom(Object? s) => s == 'return' ? RideDirection.returnLeg : RideDirection.outbound;

String preferenceKey(RidePreference p) => switch (p) {
      RidePreference.acOn => 'ac',
      RidePreference.quiet => 'quiet',
      RidePreference.womanDriver => 'woman_driver',
    };

RidePreference? _preferenceFrom(Object? s) => switch (s) {
      'ac' || 'ac_on' => RidePreference.acOn,
      'quiet' => RidePreference.quiet,
      'woman_driver' => RidePreference.womanDriver,
      _ => null,
    };

Set<RidePreference> preferencesFrom(Object? list) =>
    {for (final p in (list as List? ?? const [])) if (_preferenceFrom(p) case final v?) v};

PaymentMethod paymentFrom(Object? s) => s == 'cash' ? PaymentMethod.cash : PaymentMethod.upi;

String paymentKey(PaymentMethod m) => m.name; // 'upi' | 'cash'

SeriesStatus seriesStatusFrom(Object? s) => switch (s) {
      'finding_driver' => SeriesStatus.findingDriver,
      'active' => SeriesStatus.active,
      'paused' => SeriesStatus.paused,
      'no_driver_found' => SeriesStatus.noDriverFound,
      _ => SeriesStatus.ended,
    };

OfferStatus offerStatusFrom(Object? s) => switch (s) {
      'open' => OfferStatus.open,
      'closing' => OfferStatus.closing,
      _ => OfferStatus.closed,
    };

OfferOutcome? offerOutcomeFrom(Object? s) => switch (s) {
      'assigned' => OfferOutcome.assigned,
      'no_fit' => OfferOutcome.noFit,
      'cancelled' => OfferOutcome.cancelled,
      _ => null,
    };

/// "2026-10-22" as a local date.
DateTime dateFrom(String s) {
  final p = s.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

String dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

double _num(Object? v) => (v as num).toDouble();

/// What the backend's series request takes: `{lat, lng, label}`.
Map<String, Object?> placeToJson(Place p) => {'lat': p.lat, 'lng': p.lng, 'label': p.title};

/// Place search results (`{id, title, detail, lat, lng}`) and series places
/// (`{lat, lng, label}`).
Place placeFromJson(Map<String, Object?> j) {
  final title = (j['title'] as String?) ?? (j['label'] as String?) ?? '';
  return Place(
    id: (j['id'] as String?) ?? title,
    title: title,
    detail: (j['detail'] as String?) ?? '',
    lat: _num(j['lat']),
    lng: _num(j['lng']),
  );
}

Map<String, Object?> slotToJson(SlotRequest s) => {
      'weekday': s.weekday,
      'direction': directionKey(s.direction),
      'timing': timingKey(s.timing),
      'time': clockKey(s.time),
    };

/// The series request body (series.preview, series.create, series.retry).
Map<String, Object?> commuteRequestToJson(CommuteRequest r) => {
      'pickup': placeToJson(r.pickup),
      'drop': placeToJson(r.drop),
      'vehicle_type': r.rideType.configKey,
      'preferences': [for (final p in r.preferences) preferenceKey(p)],
      'slots': [for (final s in r.slots) slotToJson(s)],
      'usual_payment': paymentKey(r.usualPayment),
      if (r.startDate != null) 'start_date': dateKey(r.startDate!),
    };

int? _clockOrNull(Object? s) => s is String && s.isNotEmpty ? parseClock(s) : null;

Driver driverFromJson(Map<String, Object?> j) => Driver(
      id: j['id'] as String,
      name: (j['name'] as String?) ?? '',
      vehicle: (j['vehicle_desc'] as String?) ?? (j['vehicle'] as String?) ?? '',
      plate: (j['vehicle_number'] as String?) ?? (j['plate'] as String?) ?? '',
      rating: j['rating'] == null ? 0 : _num(j['rating']),
      upiId: (j['upi_id'] as String?) ?? (j['upiId'] as String?) ?? '',
      phone: j['phone'] as String?,
      rideType: RideTypeInfo.tryKey(j['vehicle_type'] as String?),
    );

SeriesSlot seriesSlotFromJson(Map<String, Object?> j) => SeriesSlot(
      id: j['id'] as String?,
      weekday: (j['weekday'] as num).toInt(),
      direction: directionFrom(j['direction']),
      timing: timingFrom(j['timing']),
      arriveByTime: _clockOrNull(j['arrive_by_time']),
      pickupTime: parseClock(j['local_pickup_time'] as String),
      estimatedDropTime: _clockOrNull(j['estimated_drop_time']),
      driver: j['driver'] is Map<String, Object?> ? driverFromJson(j['driver'] as Map<String, Object?>) : null,
      active: (j['active'] as bool?) ?? true,
      findingDriver: (j['finding_driver'] as bool?) ?? false,
    );

List<SeriesSlot> _slots(Object? list) => [for (final s in (list as List? ?? const [])) seriesSlotFromJson(s as Map<String, Object?>)];

DateTime? _time(Object? s) => s == null ? null : DateTime.parse(s as String).toLocal();

SeriesPreview seriesPreviewFromJson(Map<String, Object?> j) => SeriesPreview(
      rideType: RideTypeInfo.fromKey((j['vehicle_type'] ?? j['ride_type']) as String),
      distanceKm: _num(j['distance_km']),
      travelMinutes: (j['travel_minutes'] as num).toInt(),
      startDate: dateFrom(j['start_date'] as String),
      suggestedFare: (j['suggested_fare'] as num).toInt(),
      ridesPerMonth: (j['rides_per_month'] as num?)?.toInt() ?? 0,
      slots: _slots(j['slots']),
    );

SeriesOffer? _offerFrom(Object? j) {
  if (j is! Map<String, Object?>) return null;
  return SeriesOffer(
    id: j['id'] as String,
    round: (j['round'] as num).toInt(),
    status: offerStatusFrom(j['status']),
    openedAt: _time(j['opened_at'])!,
    expiresAt: _time(j['expires_at'])!,
    outcome: offerOutcomeFrom(j['outcome']),
  );
}

Series seriesFromJson(Map<String, Object?> j) => Series(
      id: j['id'] as String,
      status: seriesStatusFrom(j['status']),
      city: (j['city'] as String?) ?? 'blr',
      rideType: RideTypeInfo.fromKey((j['vehicle_type'] ?? j['ride_type']) as String),
      preferences: preferencesFrom(j['preferences']),
      pickup: placeFromJson(j['pickup'] as Map<String, Object?>),
      drop: placeFromJson(j['drop'] as Map<String, Object?>),
      startDate: dateFrom(j['start_date'] as String),
      distanceKm: _num(j['distance_km']),
      travelMinutes: (j['travel_minutes'] as num).toInt(),
      suggestedFare: (j['suggested_fare'] as num).toInt(),
      usualPayment: paymentFrom(j['usual_payment']),
      requestedAt: _time(j['requested_at'])!,
      version: (j['version'] as num?)?.toInt() ?? 1,
      slots: _slots(j['slots']),
      offer: _offerFrom(j['offer']),
      pause: j['pause'] is Map<String, Object?> ? pauseFromJson(j['pause'] as Map<String, Object?>) : null,
      endsOn: j['ends_on'] is String ? dateFrom(j['ends_on'] as String) : null,
      endReason: j['end_reason'] as String?,
      // As sent (UTC): screens show it with toLocal().
      endedAt: j['ended_at'] is String ? DateTime.parse(j['ended_at'] as String) : null,
      lastRide: lastRideFromJson(j['last_ride']),
      statusLabel: j['status_label'] as String?,
    );

RiderProfile riderFromJson(Map<String, Object?> j) {
  final name = j['name'] as String?;
  final features = j['features'];
  final oneTime = j['one_time_rides_enabled'] ?? (features is Map<String, Object?> ? features['one_time_rides'] : null);
  return RiderProfile(
    phone: j['phone'] as String,
    name: name == null || name.isEmpty ? null : name,
    oneTimeRidesEnabled: oneTime == true,
  );
}

// ---------------------------------------------------------------- flow R2

RideStatus rideStatusFrom(Object? s) => switch (s) {
      'assigned' => RideStatus.assigned,
      'needs_driver' => RideStatus.needsDriver,
      'on_the_way' => RideStatus.onTheWay,
      'completed' => RideStatus.completed,
      'rider_no_show' => RideStatus.riderNoShow,
      'failed' => RideStatus.failed,
      'skipped' => RideStatus.skipped,
      _ => RideStatus.cancelled,
    };

String rideStatusKey(RideStatus s) => switch (s) {
      RideStatus.assigned => 'assigned',
      RideStatus.needsDriver => 'needs_driver',
      RideStatus.onTheWay => 'on_the_way',
      RideStatus.completed => 'completed',
      RideStatus.riderNoShow => 'rider_no_show',
      RideStatus.failed => 'failed',
      RideStatus.skipped => 'skipped',
      RideStatus.cancelled => 'cancelled',
    };

PaymentStatus paymentStatusFrom(Object? s) => switch (s) {
      'paid' => PaymentStatus.paid,
      'paid_by_rider' => PaymentStatus.paidByRider,
      'unpaid' => PaymentStatus.unpaid,
      'disputed' => PaymentStatus.disputed,
      _ => PaymentStatus.unmarked,
    };

DriverPaymentMark? driverMarkFrom(Object? s) => switch (s) {
      'upi' => DriverPaymentMark.upi,
      'cash' => DriverPaymentMark.cash,
      'not_paid' => DriverPaymentMark.notPaid,
      _ => null,
    };

Map<String, Object?> ratingToJson(RideRating r) => {
      'stars': r.stars,
      'tags': r.tags,
      if (r.note != null && r.note!.trim().isNotEmpty) 'note': r.note!.trim(),
    };

List<String> _strings(Object? list) => [for (final t in (list as List? ?? const [])) t as String];

Ride rideFromJson(Map<String, Object?> j) {
  final driver = j['driver'];
  final regular = j['regular_driver'];
  final regularNext = j['regular_driver_next_date'];
  final rideType = RideTypeInfo.tryKey((j['vehicle_type'] ?? j['ride_type']) as String?) ?? RideType.auto;
  return Ride(
    id: j['id'] as String,
    seriesId: j['series_id'] as String?,
    date: dateFrom(j['local_date'] as String),
    direction: directionFrom(j['direction']),
    status: rideStatusFrom(j['status']),
    stateLabel: j['state_label'] as String?,
    pickup: placeFromJson(j['pickup'] as Map<String, Object?>),
    drop: placeFromJson(j['drop'] as Map<String, Object?>),
    pickupAt: _time(j['pickup_at'])!,
    dropAt: _time(j['drop_at']),
    travelMinutes: (j['travel_minutes'] as num?)?.toInt() ?? 0,
    distanceKm: j['distance_km'] == null ? 0 : _num(j['distance_km']),
    fare: (j['fare'] as num?)?.toInt() ?? 0,
    rideType: rideType,
    usualPayment: paymentFrom(j['usual_payment']),
    driver: driver is Map<String, Object?> ? driverFromJson(driver) : null,
    onTheWayAt: _time(j['on_the_way_at']),
    arrivedAt: _time(j['arrived_at']),
    pickedUpAt: _time(j['picked_up_at']),
    completedAt: _time(j['completed_at']),
    noShowAt: _time(j['no_show_at']),
    failedAt: _time(j['failed_at']),
    lateNoticeAt: _time(j['late_notice_at']) ?? ((j['running_late'] as bool? ?? false) ? DateTime.fromMillisecondsSinceEpoch(0) : null),
    onMyWayOpensAt: _time(j['on_my_way_opens_at']),
    setsOffBy: _time(j['sets_off_by']),
    noShowOpensAt: _time(j['no_show_opens_at']),
    failReason: j['fail_reason'] as String?,
    riderPaidMark: j['rider_paid_mark'] == null ? null : paymentFrom(j['rider_paid_mark']),
    driverPaidMark: driverMarkFrom(j['driver_paid_mark']),
    paymentStatus: paymentStatusFrom(j['payment_status']),
    riderStars: (j['rider_stars'] as num?)?.toInt(),
    riderTags: _strings(j['rider_tags']),
    riderNote: j['rider_note'] as String?,
    route: j['route'] as String?,
    skipReason: skipReasonFrom(j['skip_reason']),
    riderChanged: (j['rider_changed'] as bool?) ?? false,
    isCover: (j['is_cover'] as bool?) ?? false,
    finding: (j['finding'] as bool?) ?? false,
    needsDriverReason: j['needs_driver_reason'] as String?,
    reasonLine: j['reason_line'] as String?,
    regularDriver: regular is Map<String, Object?> ? driverFromJson(regular) : null,
    regularDriverNextDate: regularNext is String && regularNext.isNotEmpty ? dateFrom(regularNext.substring(0, 10)) : null,
    isOneTime: j['kind'] == 'one_time',
    bookedForLater: j['booked_for'] == 'later',
    offer: rideOfferFromJson(j['offer']),
    etaMinutes: (j['eta_minutes'] as num?)?.toInt(),
    canCancel: (j['can_cancel'] as bool?) ?? false,
    cancelNeedsReason: (j['cancel_needs_reason'] as bool?) ?? false,
    cancelUntil: _time(j['cancel_until']),
    cancelReason: j['cancel_reason'] as String?,
    cancelledAt: _time(j['cancelled_at']),
    retryOf: j['retry_of'] as String?,
    makeItWeekly: makeItWeeklyFromJson(j['make_it_weekly'], fallbackType: rideType),
    bookOneTime: (j['book_one_time'] as bool?) ?? false,
  );
}

// ---------------------------------------------------------------- flow R6

/// The ride object's `offer`: `{ id, kind, round, status, expires_at }`.
RideOffer? rideOfferFromJson(Object? j) {
  if (j is! Map<String, Object?>) return null;
  return RideOffer(
    id: j['id'] as String,
    round: (j['round'] as num?)?.toInt() ?? 1,
    status: offerStatusFrom(j['status']),
    expiresAt: _time(j['expires_at']),
  );
}

/// R6.6's card: `{ pickup, drop, ride_type, weekday, local_pickup_time }`.
MakeItWeekly? makeItWeeklyFromJson(Object? j, {RideType fallbackType = RideType.auto}) {
  if (j is! Map<String, Object?>) return null;
  final time = j['local_pickup_time'];
  return MakeItWeekly(
    pickup: placeFromJson(j['pickup'] as Map<String, Object?>),
    drop: placeFromJson(j['drop'] as Map<String, Object?>),
    rideType: RideTypeInfo.tryKey((j['ride_type'] ?? j['vehicle_type']) as String?) ?? fallbackType,
    weekday: (j['weekday'] as num?)?.toInt() ?? 1,
    pickupTime: time is String && time.isNotEmpty ? parseClock(time) : 0,
  );
}

/// The quote and book body: `{ pickup, drop, when, pickup_at? }`.
Map<String, Object?> oneTimeWhereToJson(Place pickup, Place drop, DateTime? pickupAt) => {
      'pickup': placeToJson(pickup),
      'drop': placeToJson(drop),
      'when': pickupAt == null ? 'now' : 'later',
      if (pickupAt != null) 'pickup_at': pickupAt.toUtc().toIso8601String(),
    };

OneTimeOption oneTimeOptionFromJson(Map<String, Object?> j) => OneTimeOption(
      type: RideTypeInfo.fromKey((j['ride_type'] ?? j['vehicle_type']) as String),
      fare: (j['fare'] as num?)?.toInt() ?? 0,
      seats: (j['seats'] as num?)?.toInt() ?? 0,
      tripMinutes: (j['trip_minutes'] as num?)?.toInt() ?? 0,
      distanceKm: j['distance_km'] == null ? 0 : _num(j['distance_km']),
      available: (j['available'] as bool?) ?? !((j['none_nearby'] as bool?) ?? false),
      noneNearby: (j['none_nearby'] as bool?) ?? false,
      minAway: (j['min_away'] as num?)?.toInt(),
    );

OneTimeQuote oneTimeQuoteFromJson(Map<String, Object?> j, {required Place pickup, required Place drop}) => OneTimeQuote(
      pickup: pickup,
      drop: drop,
      pickupAt: j['booked_for'] == 'later' ? _time(j['pickup_at']) : null,
      distanceKm: j['distance_km'] == null ? 0 : _num(j['distance_km']),
      tripMinutes: (j['trip_minutes'] as num?)?.toInt() ?? 0,
      rideTypes: [
        for (final t in (j['ride_types'] as List? ?? const []).cast<Map<String, Object?>>())
          if (RideTypeInfo.tryKey((t['ride_type'] ?? t['vehicle_type']) as String?) != null) oneTimeOptionFromJson(t),
      ],
    );

/// one_time.book / retry: `{ ride, offer }` (or the bare ride): the ride,
/// with the answer's offer when the ride itself doesn't carry it.
Ride oneTimeBookingFromJson(Map<String, Object?> j) {
  final ride = j['ride'];
  if (ride is! Map<String, Object?>) return rideFromJson(j);
  final r = rideFromJson(ride);
  return r.offer != null ? r : r.copyWith(offer: rideOfferFromJson(j['offer']));
}

LiveRide liveRideFromJson(Map<String, Object?> j) {
  final pos = j['position'] ?? j['driver_position'];
  final age = j['position_age_seconds'] ?? (pos is Map<String, Object?> ? pos['age_seconds'] : null);
  return LiveRide(
    ride: rideFromJson(j['ride'] as Map<String, Object?>),
    position: pos is Map<String, Object?> ? GeoPoint(_num(pos['lat']), _num(pos['lng'])) : null,
    positionAgeSeconds: (age as num?)?.toInt(),
    stale: (j['stale'] as bool?) ?? false,
    pin: j['pin'] as String?,
    etaMinutes: (j['eta_minutes'] as num?)?.toInt(),
    arrivalAt: _time(j['arrival_at']),
  );
}

// ---------------------------------------------------------------- flow R3

SkipReason? skipReasonFrom(Object? s) => switch (s) {
      'rider' => SkipReason.rider,
      'pause' => SkipReason.pause,
      _ => null,
    };

PauseStatus pauseStatusFrom(Object? s) => switch (s) {
      'running' => PauseStatus.running,
      'ended' => PauseStatus.ended,
      'cancelled' => PauseStatus.cancelled,
      _ => PauseStatus.scheduled,
    };

SeriesPause pauseFromJson(Map<String, Object?> j) => SeriesPause(
      id: j['id'] as String,
      seriesId: (j['series_id'] as String?) ?? '',
      from: dateFrom((j['from_date'] ?? j['from']) as String),
      backOn: dateFrom(j['back_on'] as String),
      status: pauseStatusFrom(j['status']),
      createdAt: _time(j['created_at']),
      endedEarlyAt: _time(j['ended_early_at']),
      cancelledAt: _time(j['cancelled_at']),
    );

/// "2026-11" for schedule.month.
String monthKey(DateTime m) => '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';

/// A time body: `pickup_time` or `arrive_by` ("HH:MM"), or `time` alone
/// (the slot's timing decides).
Map<String, Object?> timeToJson(int time, TimingMode? timing) => switch (timing) {
      TimingMode.pickupAt => {'pickup_time': clockKey(time)},
      TimingMode.arriveBy => {'arrive_by': clockKey(time)},
      null => {'time': clockKey(time)},
    };

Driver? _driverOrNull(Object? j) => j is Map<String, Object?> ? driverFromJson(j) : null;

ScheduleRide scheduleRideFromJson(DateTime date, Map<String, Object?> j) {
  final status = j['status'];
  return ScheduleRide(
    id: j['id'] as String?,
    date: date,
    direction: directionFrom(j['direction']),
    pickupAt: _time(j['pickup_at'])!,
    status: status == 'scheduled' || status == null ? null : rideStatusFrom(status),
    stateLabel: j['state_label'] as String?,
    skipReason: skipReasonFrom(j['skip_reason']),
    riderChanged: (j['rider_changed'] as bool?) ?? false,
    driver: _driverOrNull(j['driver']),
    paidMark: j['paid_mark'] as String?,
    paymentStatus: paymentStatusFrom(j['payment_status']),
    fare: (j['fare'] as num?)?.toInt() ?? 0,
    canChange: (j['can_change'] as bool?) ?? false,
    cutoffAt: _time(j['cutoff_at']),
  );
}

ScheduleMonth scheduleFromJson(Map<String, Object?> j) {
  final days = <ScheduleDay>[];
  for (final d in (j['days'] as List? ?? const [])) {
    final m = d as Map<String, Object?>;
    final date = dateFrom(m['date'] as String);
    final rides = [for (final r in (m['rides'] as List? ?? const [])) scheduleRideFromJson(date, r as Map<String, Object?>)]
      ..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    days.add(ScheduleDay(date: date, paused: (m['paused'] as bool?) ?? false, rides: rides));
  }
  final summary = j['summary'] is Map<String, Object?> ? j['summary'] as Map<String, Object?> : const <String, Object?>{};
  int n(String k) => (summary[k] as num?)?.toInt() ?? 0;
  final month = (j['month'] as String?) ?? '';
  final mp = month.split('-');
  return ScheduleMonth(
    seriesId: (j['series_id'] as String?) ?? '',
    month: mp.length == 2 ? DateTime(int.parse(mp[0]), int.parse(mp[1])) : (days.isEmpty ? DateTime(2000) : DateTime(days.first.date.year, days.first.date.month)),
    days: days,
    pauses: [for (final p in (j['pauses'] as List? ?? const [])) pauseFromJson(p as Map<String, Object?>)],
    summary: ScheduleSummary(ridesTaken: n('rides_taken'), ridesTotal: n('rides_total'), ridesSkipped: n('rides_skipped'), paidAmount: n('paid_amount')),
  );
}

ChangePreview changePreviewFromJson(Map<String, Object?> j) {
  final pickup = _time(j['new_pickup_at'] ?? j['pickup_at'])!;
  return ChangePreview(
    rideId: j['ride_id'] as String?,
    date: j['local_date'] is String ? dateFrom(j['local_date'] as String) : DateTime(pickup.year, pickup.month, pickup.day),
    oldPickupAt: _time(j['old_pickup_at']),
    pickupAt: pickup,
    arriveByTime: _clockOrNull(j['arrive_by_time']),
    cutoffAt: _time(j['cutoff_at']),
    fits: (j['fits'] as bool?) ?? false,
    reason: j['reason'] as String?,
    driver: _driverOrNull(j['driver']),
    message: (j['message'] as String?) ?? '',
    needsConfirmation: (j['needs_confirmation'] as bool?) ?? false,
  );
}

SlotChange slotChangeFromJson(Map<String, Object?> j) => SlotChange(
      weekday: (j['weekday'] as num).toInt(),
      direction: directionFrom(j['direction']),
      slotId: j['slot_id'] as String?,
      oldPickupTime: _clockOrNull(j['old_pickup_time']) ?? 0,
      pickupTime: _clockOrNull(j['new_pickup_time'] ?? j['local_pickup_time']) ?? 0,
      arriveByTime: _clockOrNull(j['arrive_by_time']),
      firstDate: j['first_date'] is String ? dateFrom(j['first_date'] as String) : null,
      fits: (j['fits'] as bool?) ?? false,
      reason: j['reason'] as String?,
      driver: _driverOrNull(j['driver']),
      message: (j['message'] as String?) ?? '',
      needsConfirmation: (j['needs_confirmation'] as bool?) ?? false,
      outcome: j['outcome'] as String?,
      ridesMoved: (j['rides_moved'] as num?)?.toInt() ?? 0,
      ridesWaiting: (j['rides_waiting'] as num?)?.toInt() ?? 0,
    );

List<String> _ids(Object? list) => [for (final x in (list as List? ?? const [])) '$x'];

PauseResult pauseResultFromJson(Map<String, Object?> j) => PauseResult(
      pause: pauseFromJson(j['pause'] as Map<String, Object?>),
      ridesSkipped: _ids(j['rides_skipped']),
      ridesRestored: _ids(j['rides_restored']),
      ridesOffered: _ids(j['rides_offered']),
      commuteDays: (j['commute_days'] as num?)?.toInt() ?? 0,
      series: j['series'] is Map<String, Object?> ? seriesFromJson(j['series'] as Map<String, Object?>) : null,
    );

// ---------------------------------------------------------------- flow R5

/// `last_ride` (series) and the last-ride choices of series.end.preview.
LastRide? lastRideFromJson(Object? j) {
  if (j is! Map<String, Object?>) return null;
  final date = dateFrom((j['local_date'] ?? j['date']) as String);
  final time = j['local_pickup_time'] as String? ?? '00:00';
  return LastRide(
    rideId: (j['ride_id'] ?? j['id']) as String,
    date: date,
    direction: directionFrom(j['direction']),
    // As sent (UTC), like ended_at: only compared and shown via the label.
    pickupAt: j['pickup_at'] is String ? DateTime.parse(j['pickup_at'] as String) : date,
    pickupTime: parseClock(time),
    label: (j['label'] as String?) ?? '${formatDateCompact(date)}, $time',
  );
}

/// "2026-11" as the month's first day.
DateTime monthFrom(String s) {
  final p = s.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1]);
}

MonthCounts monthCountsFromJson(Map<String, Object?> j, {DateTime? fallbackMonth}) {
  int n(String k) => (j[k] as num?)?.toInt() ?? 0;
  final m = j['month'];
  return MonthCounts(
    month: m is String && m.isNotEmpty ? monthFrom(m) : (fallbackMonth ?? DateTime(2000)),
    rides: n('rides'),
    completed: n('completed'),
    markedPaid: n('marked_paid'),
    paidAmount: n('paid_amount'),
    notMarked: n('not_marked'),
    notMarkedAmount: n('not_marked_amount'),
    line: j['line'] as String?,
  );
}

SeriesCard seriesCardFromJson(Map<String, Object?> j) {
  final s = seriesFromJson(j);
  final line = j['last_ride_line'] as String?;
  return SeriesCard(
    series: s,
    chip: (j['chip'] as String?) ?? s.statusLabel ?? seriesChipLabel(s),
    route: (j['route'] as String?) ?? '${s.pickup.title} ⇄ ${s.drop.title}',
    days: (j['days'] as String?) ?? daysLabel(s.weekdays),
    fare: (j['fare'] as num?)?.toInt() ?? s.suggestedFare,
    paidTo: (j['paid_to'] as String?) ?? 'your driver',
    fareLine: (j['fare_line'] as String?) ?? 'Per ride, paid to ${(j['paid_to'] as String?) ?? 'your driver'}',
    driver: j['driver'] is Map<String, Object?> ? driverFromJson(j['driver'] as Map<String, Object?>) : null,
    lastRideLine: line == null || line.isEmpty ? null : line,
    canEnd: (j['can_end'] as bool?) ?? false,
    canKeep: (j['can_keep'] as bool?) ?? false,
    isPast: (j['is_past'] as bool?) ?? s.status == SeriesStatus.ended,
  );
}

AccountSummary accountFromJson(Map<String, Object?> j) {
  final name = j['name'] as String?;
  final month = j['month'];
  return AccountSummary(
    name: name == null || name.isEmpty ? null : name,
    phone: (j['phone'] as String?) ?? '',
    usualPayment: paymentFrom(j['usual_payment']),
    series: [for (final c in (j['series'] as List? ?? const [])) seriesCardFromJson(c as Map<String, Object?>)],
    past: [for (final c in (j['past'] as List? ?? const [])) seriesCardFromJson(c as Map<String, Object?>)],
    month: month is Map<String, Object?>
        ? monthCountsFromJson(month)
        : MonthCounts(
            month: DateTime(DateTime.now().year, DateTime.now().month),
            rides: (j['month_rides'] as num?)?.toInt() ?? 0,
            notMarked: (j['month_not_marked'] as num?)?.toInt() ?? 0,
          ),
  );
}

HistoryOutcome historyOutcomeFrom(Object? s) => switch (s) {
      'completed' => HistoryOutcome.completed,
      'skipped' => HistoryOutcome.skipped,
      'missed' => HistoryOutcome.missed,
      _ => HistoryOutcome.noDriver,
    };

HistoryRide historyRideFromJson(Map<String, Object?> j) {
  final date = dateFrom((j['local_date'] ?? j['date']) as String);
  final mark = j['paid_mark'] ?? j['rider_paid_mark'];
  final driver = j['driver'];
  return HistoryRide(
    id: j['id'] as String,
    seriesId: j['series_id'] as String?,
    date: date,
    pickupAt: _time(j['pickup_at']) ?? date,
    pickupTime: parseClock((j['local_pickup_time'] as String?) ?? '00:00'),
    direction: directionFrom(j['direction']),
    from: (j['from'] as String?) ?? '',
    to: (j['to'] as String?) ?? '',
    driverName: (j['driver_name'] as String?) ?? (driver is Map<String, Object?> ? driver['name'] as String? : null),
    outcome: historyOutcomeFrom(j['outcome']),
    fare: (j['fare'] as num?)?.toInt() ?? 0,
    paidMark: mark == 'upi' || mark == 'cash' ? paymentFrom(mark) : null,
    canMarkPaid: (j['can_mark_paid'] as bool?) ?? false,
    markUntil: _time(j['mark_until']),
    isOneTime: j['kind'] == 'one_time',
  );
}

HistoryMonth historyFromJson(Map<String, Object?> j) {
  final month = monthFrom(j['month'] as String);
  final summary = j['summary'];
  return HistoryMonth(
    month: month,
    months: [for (final m in (j['months'] as List? ?? const [])) monthFrom(m as String)],
    summary: summary is Map<String, Object?> ? monthCountsFromJson(summary, fallbackMonth: month) : MonthCounts(month: month),
    rides: [for (final r in (j['rides'] as List? ?? const [])) historyRideFromJson(r as Map<String, Object?>)],
  );
}

EndPreview endPreviewFromJson(Map<String, Object?> j) {
  final now = j['now'];
  final reasons = [
    for (final r in (j['reasons'] as List? ?? const []))
      if (r is Map<String, Object?> && r['code'] is String) (r['code'] as String, (r['label'] as String?) ?? r['code'] as String),
  ];
  final choices = <EndChoice>[];
  for (final c in (j['choices'] as List? ?? const [])) {
    final m = c as Map<String, Object?>;
    final ride = lastRideFromJson(m)!;
    choices.add(EndChoice(
      ride: ride,
      cancels: _ids(m['cancels'] ?? m['rides_cancelled']),
      buttonLabel: (m['button_label'] as String?) ?? 'End after ${formatDateCompact(ride.date)}',
    ));
  }
  return EndPreview(
    series: seriesFromJson(j['series'] as Map<String, Object?>),
    driverName: (j['driver_name'] as String?) ?? 'Your driver',
    line: (j['line'] as String?) ?? 'Choose your last ride.',
    lastRideChoices: choices,
    nowCancels: now is Map<String, Object?> ? _ids(now['cancels'] ?? now['rides_cancelled']) : const [],
    nowButtonLabel: now is Map<String, Object?> ? (now['button_label'] as String?) ?? 'End now' : 'End now',
    reasons: reasons.isEmpty ? endReasons : reasons,
    pauseInstead: j['pause_instead'] is String ? j['pause_instead'] as String : 'Only away for a while? Pause instead',
  );
}

EndResult endResultFromJson(Map<String, Object?> j) => EndResult(
      series: seriesFromJson(j['series'] as Map<String, Object?>),
      endsOn: j['ends_on'] is String ? dateFrom(j['ends_on'] as String) : null,
      ended: (j['ended'] as bool?) ?? false,
      lastRide: lastRideFromJson(j['last_ride']),
      ridesCancelled: _ids(j['rides_cancelled']),
    );

KeepResult keepResultFromJson(Map<String, Object?> j) => KeepResult(
      series: seriesFromJson(j['series'] as Map<String, Object?>),
      ridesRestored: _ids(j['rides_restored']),
      ridesOffered: _ids(j['rides_offered']),
      ridesPaused: _ids(j['rides_paused']),
    );
