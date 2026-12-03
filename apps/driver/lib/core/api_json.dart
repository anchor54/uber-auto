/// JSON shapes of the backend API (backend/API.md, "Driver (D2)"), mapped to
/// the app's models.
library;

import 'models.dart';
import 'schedule.dart';

double _num(Object? v) => v == null ? 0 : (v as num).toDouble();

int _int(Object? v) => v == null ? 0 : (v as num).toInt();

DateTime? _time(Object? s) => s == null ? null : DateTime.parse(s as String).toLocal();

/// "2026-11-23" as a local date.
DateTime dateFrom(String s) {
  final p = s.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

String dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int? _clockOrNull(Object? s) => s is String && s.isNotEmpty ? parseClock(s) : null;

RideDirection directionFrom(Object? s) => s == 'return' ? RideDirection.returnLeg : RideDirection.outbound;

OfferKind offerKindFrom(Object? s) => switch (s) {
      'slot' => OfferKind.slot,
      'ride' => OfferKind.ride,
      _ => OfferKind.series,
    };

OfferStatus offerStatusFrom(Object? s) => switch (s) {
      'open' => OfferStatus.open,
      'closing' => OfferStatus.closing,
      _ => OfferStatus.closed,
    };

PaymentMethod paymentFrom(Object? s) => s == 'cash' ? PaymentMethod.cash : PaymentMethod.upi;

DriverProfile driverFromJson(Map<String, Object?> j) {
  final name = j['name'] as String?;
  return DriverProfile(
    phone: (j['phone'] as String?) ?? '',
    name: name == null || name.isEmpty ? null : name,
    vehicleType: j['vehicle_type'] as String?,
  );
}

/// auth.verify: the user plus whether a driver profile exists.
DriverProfile signInFromJson(Map<String, Object?> j) {
  final user = driverFromJson(j['user'] as Map<String, Object?>);
  return DriverProfile(
    phone: user.phone,
    name: user.name,
    vehicleType: user.vehicleType,
    driverExists: (j['driver_exists'] as bool?) ?? true,
  );
}

OfferPlace placeFromJson(Map<String, Object?> j) =>
    OfferPlace(label: (j['label'] as String?) ?? (j['title'] as String?) ?? '', lat: _num(j['lat']), lng: _num(j['lng']));

OfferSlot slotFromJson(Map<String, Object?> j) => OfferSlot(
      weekday: _int(j['weekday']),
      direction: directionFrom(j['direction']),
      pickupTime: parseClock(j['local_pickup_time'] as String),
      estimatedDropTime: _clockOrNull(j['estimated_drop_time']),
      arriveByTime: _clockOrNull(j['arrive_by_time']),
    );

/// [fetchedAt] is the app's clock when the response arrived.
Offer offerFromJson(Map<String, Object?> j, {required DateTime fetchedAt}) {
  final rider = (j['rider'] as Map<String, Object?>?) ?? const {};
  final name = (rider['name'] as String?) ?? '';
  return Offer(
    id: j['id'] as String,
    kind: offerKindFrom(j['kind']),
    seriesId: j['series_id'] as String?,
    round: _int(j['round']),
    status: offerStatusFrom(j['status']),
    outcome: j['outcome'] as String?,
    openedAt: _time(j['opened_at'])!,
    expiresAt: _time(j['expires_at'])!,
    secondsLeft: _int(j['seconds_left']),
    fetchedAt: fetchedAt,
    canRespond: (j['can_respond'] as bool?) ?? false,
    interested: (j['interested'] as bool?) ?? false,
    interestedAt: _time(j['interested_at']),
    dismissed: (j['dismissed'] as bool?) ?? false,
    result: j['result'] as String?,
    rider: OfferRider(
      firstName: (rider['first_name'] as String?) ?? name.split(' ').first,
      name: name,
      rating: _num(rider['rating']),
    ),
    vehicleType: (j['vehicle_type'] as String?) ?? '',
    preferences: [for (final p in (j['preferences'] as List? ?? const [])) p as String],
    pickup: placeFromJson(j['pickup'] as Map<String, Object?>),
    drop: placeFromJson(j['drop'] as Map<String, Object?>),
    startDate: dateFrom((j['local_date'] ?? j['start_date']) as String),
    distanceKm: _num(j['distance_km']),
    travelMinutes: _int(j['travel_minutes']),
    farePerRide: _int(j['fare_per_ride']),
    ridesPerMonth: _int(j['rides_per_month']),
    farePerMonth: _int(j['fare_per_month']),
    usualPayment: paymentFrom(j['usual_payment']),
    slots: [for (final s in (j['slots'] as List? ?? const [])) slotFromJson(s as Map<String, Object?>)],
    rideId: j['ride_id'] as String?,
    slotId: j['slot_id'] as String?,
    pickupAt: _time(j['pickup_at']),
    reason: _str(j['reason']),
    oneTime: (j['one_time'] as bool?) ?? false,
    bookedForLater: j['booked_for'] == 'later',
    windowSeconds: (j['window_seconds'] as num?)?.toInt(),
    radiusKm: (j['radius_km'] as num?)?.toDouble(),
    tripMinutes: (j['trip_minutes'] as num?)?.toInt(),
    pickupKm: (j['pickup_km'] as num?)?.toDouble(),
    pickupMinutes: (j['pickup_minutes'] as num?)?.toInt(),
    keepAll: (j['keep_all'] as bool?) ?? false,
  );
}

OfferResult offerResultFromJson(Map<String, Object?> j) => OfferResult(
      offerId: j['offer_id'] as String,
      seriesId: j['series_id'] as String?,
      result: (j['result'] as String?) ?? '',
      message: (j['message'] as String?) ?? '',
      closedAt: _time(j['closed_at']),
    );

OfferList offerListFromJson(Map<String, Object?> j, {required DateTime fetchedAt}) => OfferList(
      offers: [for (final o in (j['offers'] as List? ?? const [])) offerFromJson(o as Map<String, Object?>, fetchedAt: fetchedAt)],
      results: [for (final r in (j['results'] as List? ?? const [])) offerResultFromJson(r as Map<String, Object?>)],
    );

WeekRide weekRideFromJson(Map<String, Object?> j) {
  final drop = _time(j['drop_at']);
  final pickup = j['pickup'] as Map<String, Object?>?;
  final dropPlace = j['drop'] as Map<String, Object?>?;
  return WeekRide(
    id: j['id'] as String,
    seriesId: j['series_id'] as String?,
    date: dateFrom(j['local_date'] as String),
    weekday: _int(j['weekday']),
    direction: directionFrom(j['direction']),
    pickupTime: parseClock(j['local_pickup_time'] as String),
    dropTime: drop == null ? null : drop.hour * 60 + drop.minute,
    riderName: (j['rider_name'] as String?) ?? '',
    fare: _int(j['fare']),
    isNew: (j['new'] as bool?) ?? false,
    status: (j['status'] as String?) ?? 'assigned',
    pickupLabel: pickup == null ? '' : placeFromJson(pickup).label,
    dropLabel: dropPlace == null ? '' : placeFromJson(dropPlace).label,
    isCover: (j['is_cover'] as bool?) ?? false,
  );
}

DriverWeek weekFromJson(Map<String, Object?> j) => DriverWeek(
      weekStart: dateFrom(j['week_start'] as String),
      weekEnd: dateFrom(j['week_end'] as String),
      rides: [for (final r in (j['rides'] as List? ?? const [])) weekRideFromJson(r as Map<String, Object?>)],
    );

// D3 shapes (backend/API.md, "The daily ride").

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

PaymentMark? driverMarkFrom(Object? s) => switch (s) {
      'upi' => PaymentMark.upi,
      'cash' => PaymentMark.cash,
      'not_paid' => PaymentMark.notPaid,
      _ => null,
    };

/// Whether an error's `state` is a ride object.
bool looksLikeRide(Map<String, Object?> j) => j.containsKey('pickup_at') && j.containsKey('local_date') && j.containsKey('status');

DriverRide driverRideFromJson(Map<String, Object?> j) {
  final rider = j['rider'] as Map<String, Object?>?;
  return DriverRide(
    id: j['id'] as String,
    seriesId: j['series_id'] as String?,
    date: dateFrom(j['local_date'] as String),
    direction: directionFrom(j['direction']),
    status: rideStatusFrom(j['status']),
    pickupAt: _time(j['pickup_at'])!,
    dropAt: _time(j['drop_at']),
    fare: _int(j['fare']),
    usualPayment: paymentFrom(j['usual_payment']),
    vehicleType: (j['vehicle_type'] as String?) ?? 'auto',
    travelMinutes: _int(j['travel_minutes']),
    distanceKm: _num(j['distance_km']),
    pickup: placeFromJson(j['pickup'] as Map<String, Object?>),
    drop: placeFromJson(j['drop'] as Map<String, Object?>),
    rider: RideRider(
      id: (rider?['id'] as String?) ?? (j['rider_id'] as String?) ?? '',
      name: (rider?['name'] as String?) ?? (rider?['first_name'] as String?) ?? (j['rider_name'] as String?) ?? '',
      phone: rider?['phone'] as String?,
    ),
    onTheWayAt: _time(j['on_the_way_at']),
    arrivedAt: _time(j['arrived_at']),
    pickedUpAt: _time(j['picked_up_at']),
    completedAt: _time(j['completed_at']),
    noShowAt: _time(j['no_show_at']),
    lateNoticeAt: _time(j['late_notice_at']),
    onMyWayOpensAt: _time(j['on_my_way_opens_at']),
    noShowOpensAt: _time(j['no_show_opens_at']),
    driverPaidMark: driverMarkFrom(j['driver_paid_mark']),
    riderPaidMark: j['rider_paid_mark'] == null ? null : paymentFrom(j['rider_paid_mark']),
    driverFlags: [for (final t in (j['driver_flags'] as List? ?? const [])) t as String],
    giveUpReason: j['give_up_reason'] as String?,
    isNew: (j['new'] as bool?) ?? false,
    isCover: (j['is_cover'] as bool?) ?? false,
    isOneTime: j['kind'] == 'one_time',
    bookedForLater: j['booked_for'] == 'later',
  );
}

// D6 shapes (backend/API.md, "One-time rides").

/// one_time.switch's object (also `GET /v1/driver/run`'s `one_time`).
OneTimeStatus oneTimeStatusFromJson(Map<String, Object?> j) {
  final next = j['next_regular'];
  final today = j['today'];
  return OneTimeStatus(
    enabled: (j['enabled'] as bool?) ?? true,
    open: (j['open'] as bool?) ?? (j['on'] as bool?) ?? false,
    onAt: _time(j['on_at']),
    requestsStopAt: _time(j['requests_stop_at']),
    nextRegular: next is Map<String, Object?> ? nextRegularFromJson(next) : null,
    today: today is Map<String, Object?>
        ? OneTimeToday(count: _int(today['count']), received: _int(today['received']), fares: _int(today['fares']))
        : const OneTimeToday(),
    commission: _int(j['commission']),
    locationAt: _time(j['location_at']),
  );
}

NextRegularRide nextRegularFromJson(Map<String, Object?> j) {
  final rider = j['rider'];
  final name = rider is Map<String, Object?> ? ((rider['first_name'] ?? rider['name']) as String? ?? '') : (rider as String? ?? '');
  String label(Object? v) => v is Map<String, Object?> ? placeFromJson(v).label : (v as String? ?? '');
  return NextRegularRide(
    rideId: j['ride_id'] as String?,
    pickupAt: _time(j['pickup_at'])!,
    rider: name.split(' ').first,
    from: label(j['from']),
    to: label(j['to']),
    distanceKm: (j['distance_km'] as num?)?.toDouble(),
  );
}

DriverRun runFromJson(Map<String, Object?> j) {
  final rides = [for (final r in (j['rides'] as List? ?? const [])) driverRideFromJson(r as Map<String, Object?>)];
  return DriverRun(
    from: dateFrom(j['from'] as String),
    to: dateFrom((j['to'] ?? j['from']) as String),
    days: j['days'] == null ? 1 : _int(j['days']),
    planPaidTill: _date(j['plan_paid_till']),
    rideCount: j['ride_count'] == null ? rides.length : _int(j['ride_count']),
    regularRiders: j['regular_riders'] == null ? {for (final r in rides) r.rider.id}.length : _int(j['regular_riders']),
    rides: rides,
    oneTime: j['one_time'] is Map<String, Object?> ? oneTimeStatusFromJson(j['one_time'] as Map<String, Object?>) : null,
  );
}

// D1 shapes (backend/API.md, "Driver sign-up and verification (D1)").

DateTime? _date(Object? s) => s is String && s.isNotEmpty ? dateFrom(s.substring(0, 10)) : null;

String? _str(Object? s) => s is String && s.isNotEmpty ? s : null;

DriverItem driverItemFromJson(Map<String, Object?> j) => DriverItem(
      kind: j['kind'] as String,
      label: (j['label'] as String?) ?? ItemKind.label(j['kind'] as String),
      state: itemStateFrom(j['state']),
      rejectReason: _str(j['reject_reason']),
      value: _str(j['value']),
      storagePath: _str(j['storage_path']),
      uploadedAt: _time(j['uploaded_at']),
    );

VehicleDetails vehicleFromJson(Map<String, Object?> j) {
  var type = (j['type'] as String?) ?? (j['vehicle_type'] as String?) ?? '';
  var cabClass = _str(j['cab_class']);
  if (type.startsWith('cab_')) {
    cabClass ??= type.substring(4);
    type = 'cab';
  }
  return VehicleDetails(
    type: type,
    cabClass: cabClass,
    makeModel: (j['make_model'] as String?) ?? '',
    year: j['year'] == null ? null : _int(j['year']),
    plate: (j['plate'] as String?) ?? '',
    colour: (j['colour'] as String?) ?? '',
    ac: (j['ac'] as bool?) ?? false,
    cngOrElectric: (j['cng_or_electric'] as bool?) ?? false,
    reviewState: itemStateFrom(j['review_state'] ?? j['state']),
    rejectReason: _str(j['reject_reason']),
  );
}

DriverPlan driverPlanFromJson(Map<String, Object?> j) => DriverPlan(
      vehicleType: (j['vehicle_type'] as String?) ?? '',
      cabClass: _str(j['cab_class']),
      label: (j['label'] as String?) ?? '',
      monthlyPrice: _int(j['monthly_price']),
    );

SubscriptionPayment paymentFromJson(Map<String, Object?> j) => SubscriptionPayment(
      id: j['id'] as String,
      periodStart: _date(j['period_start'])!,
      periodEnd: _date(j['period_end'])!,
      amount: _int(j['amount']),
      reference: (j['reference'] as String?) ?? '',
      status: paymentStatusFrom(j['status']),
      claimedAt: _time(j['claimed_at']),
      reviewedAt: _time(j['reviewed_at']),
      rejectReason: _str(j['reject_reason']),
    );

/// driver.get (also the `state` of most D1 errors).
Driver driverDetailFromJson(Map<String, Object?> j) {
  final vehicle = j['vehicle'];
  final plan = j['plan'];
  final payment = j['latest_payment'];
  final dayOff = j['day_off'];
  return Driver(
    id: (j['id'] as String?) ?? '',
    name: (j['name'] as String?) ?? '',
    phone: (j['phone'] as String?) ?? '',
    city: (j['city'] as String?) ?? 'blr',
    status: driverStatusFrom(j['status']),
    rejectReason: _str(j['reject_reason']),
    reference: (j['reference'] as String?) ?? '',
    upiId: _str(j['upi_id']),
    dayOff: dayOff is num ? dayOff.toInt() : null,
    dayOffSet: (j['day_off_set'] as bool?) ?? dayOff != null,
    subscriptionUntil: _date(j['subscription_until']),
    eligible: (j['eligible'] as bool?) ?? false,
    items: [for (final i in (j['items'] as List? ?? const [])) driverItemFromJson(i as Map<String, Object?>)],
    missing: [for (final m in (j['missing'] as List? ?? const [])) m as String],
    vehicle: vehicle is Map<String, Object?> ? vehicleFromJson(vehicle) : null,
    plan: plan is Map<String, Object?> ? driverPlanFromJson(plan) : null,
    latestPayment: payment is Map<String, Object?> ? paymentFromJson(payment) : null,
  );
}

/// Whether an error's `state` is a driver (driver.get shape).
bool looksLikeDriver(Map<String, Object?> j) => j.containsKey('items') && j.containsKey('status');

/// Whether an error's `state` is a subscription payment.
bool looksLikePayment(Map<String, Object?> j) => j.containsKey('period_start') && j.containsKey('amount');

PlanQuote planQuoteFromJson(Map<String, Object?> j) {
  final payment = j['latest_payment'];
  final plan = driverPlanFromJson((j['plan'] as Map<String, Object?>?) ?? const {});
  return PlanQuote(
    plan: plan.monthlyPrice == 0 && j['monthly_price'] != null
        ? DriverPlan(vehicleType: plan.vehicleType, cabClass: plan.cabClass, label: plan.label, monthlyPrice: _int(j['monthly_price']))
        : plan,
    amountDue: _int(j['amount_due']),
    periodStart: _date(j['period_start'])!,
    periodEnd: _date(j['period_end'])!,
    daysLeft: _int(j['days_left']),
    daysInMonth: _int(j['days_in_month']),
    reference: (j['reference'] as String?) ?? '',
    payeeUpi: (j['payee_upi'] as String?) ?? '',
    status: driverStatusFrom(j['status']),
    latestPayment: payment is Map<String, Object?> ? paymentFromJson(payment) : null,
    // D5 (subscription.get).
    state: j['state'] is String && (j['state'] as String).isNotEmpty ? renewalStateFrom(j['state']) : null,
    price: j['price'] == null || _int(j['price']) == 0 ? null : _int(j['price']),
    subscriptionUntil: _date(j['subscription_until']),
    dueDate: _date(j['due_date']),
    graceEnd: _date(j['grace_end']),
    holdUntil: _date(j['hold_until']),
    latestClaim: j['latest_claim'] is Map<String, Object?> ? paymentFromJson(j['latest_claim'] as Map<String, Object?>) : null,
    renewal: j['renewal'] is Map<String, Object?> ? renewalFromJson(j['renewal'] as Map<String, Object?>) : null,
  );
}

// D5 shapes (backend/API.md, "Subscription renewal (D5)").

PausedRider pausedRiderFromJson(Map<String, Object?> j) => PausedRider(
      riderId: (j['rider_id'] as String?) ?? '',
      name: (j['name'] as String?) ?? '',
      firstName: _str(j['first_name']) ?? ((j['name'] as String?) ?? '').split(' ').first,
      rides: _int(j['rides']),
      covered: _int(j['covered']),
      coverLine: _str(j['cover_line']),
    );

Renewal renewalFromJson(Map<String, Object?> j) {
  final start = _date(j['month_start']) ?? _date(j['due_date']) ?? DateTime(2000);
  final days = j['days_left_to_pay'];
  final claim = j['latest_claim'];
  return Renewal(
    state: renewalStateFrom(j['state']),
    month: (j['month'] as String?) ?? '',
    monthStart: start,
    dueDate: _date(j['due_date']) ?? start,
    graceEnd: _date(j['grace_end']) ?? _date(j['pay_by']) ?? addDays(start, 3),
    payByLabel: (j['pay_by_label'] as String?) ?? '',
    daysLeftToPay: days is num ? days.toInt() : null,
    label: (j['label'] as String?) ?? '',
    chip: _str(j['chip']),
    paidTill: _date(j['paid_till']),
    pausedAt: _time(j['paused_at']),
    pausedSince: _date(j['paused_since']),
    holdUntil: _date(j['hold_until']),
    holdPassed: (j['hold_passed'] as bool?) ?? false,
    riders: [for (final r in _maps(j['riders'])) pausedRiderFromJson(r)],
    latestClaim: claim is Map<String, Object?> ? paymentFromJson(claim) : null,
    claimOpen: (j['claim_open'] as bool?) ?? false,
    canClaim: (j['can_claim'] as bool?) ?? false,
    warning: _str(j['warning']),
  );
}

UnpaidRide unpaidRideFromJson(Map<String, Object?> j) => UnpaidRide(
      rideId: (j['ride_id'] as String?) ?? (j['id'] as String?) ?? '',
      date: _date(j['local_date']) ?? DateTime(2000),
      pickupTime: _clockOrNull(j['local_pickup_time']) ?? 0,
      riderId: (j['rider_id'] as String?) ?? '',
      riderName: (j['rider_name'] as String?) ?? '',
      fare: _int(j['fare']),
      driverPaidMark: driverMarkFrom(j['driver_paid_mark']),
    );

EarningsRider earningsRiderFromJson(Map<String, Object?> j) => EarningsRider(
      riderId: (j['rider_id'] as String?) ?? '',
      name: (j['name'] as String?) ?? '',
      initials: (j['initials'] as String?) ?? '',
      seriesId: _str(j['series_id']),
      days: (j['days'] as String?) ?? '',
      ways: (j['ways'] as String?) ?? 'one way',
      since: (j['since'] as String?) ?? '',
      fare: _int(j['fare']),
      line: _str(j['line']),
    );

Earnings earningsFromJson(Map<String, Object?> j) {
  final m = (j['month'] as String?) ?? '';
  final month = m.length >= 7 ? DateTime(int.parse(m.substring(0, 4)), int.parse(m.substring(5, 7))) : DateTime(2000);
  return Earnings(
    month: month,
    monthName: (j['month_name'] as String?) ?? formatMonth(month).split(' ').first,
    upi: _int(j['upi']),
    cash: _int(j['cash']),
    upiCount: _int(j['upi_count']),
    cashCount: _int(j['cash_count']),
    commission: _int(j['commission']),
    notPaid: _int(j['not_paid']),
    notPaidCount: _int(j['not_paid_count']),
    rides: _int(j['rides']),
    unpaidRides: [for (final r in _maps(j['unpaid_rides'])) unpaidRideFromJson(r)],
    regularRiders: [for (final r in _maps(j['regular_riders'])) earningsRiderFromJson(r)],
  );
}

/// "2026-12" for [month].
String monthKey(DateTime month) => '${month.year.toString().padLeft(4, '0')}-${month.month.toString().padLeft(2, '0')}';

UploadTarget uploadTargetFromJson(Map<String, Object?> j) => UploadTarget(
      kind: (j['kind'] as String?) ?? '',
      uploadUrl: (j['upload_url'] as String?) ?? (j['url'] as String),
      method: (j['method'] as String?) ?? 'PUT',
      storagePath: (j['storage_path'] as String?) ?? (j['path'] as String),
      contentType: (j['content_type'] as String?) ?? 'image/jpeg',
      maxBytes: j['max_bytes'] == null ? maxUploadBytes : _int(j['max_bytes']),
      expiresAt: _time(j['expires_at']) ?? DateTime.now().add(const Duration(minutes: 10)),
    );

// D4 shapes (backend/API.md, "Driver can't make it and time off").

List<Map<String, Object?>> _maps(Object? v) => [for (final x in (v as List? ?? const [])) x as Map<String, Object?>];

LeaveCover leaveCoverFromJson(Map<String, Object?> j) => LeaveCover(
      id: (j['id'] as String?) ?? '',
      name: (j['name'] as String?) ?? (j['first_name'] as String?) ?? '',
      vehicleType: (j['vehicle_type'] as String?) ?? '',
      vehicleNumber: (j['vehicle_number'] as String?) ?? '',
    );

LeaveRide leaveRideFromJson(Map<String, Object?> j) {
  final cover = j['cover'];
  return LeaveRide(
    rideId: (j['ride_id'] ?? j['id']) as String,
    seriesId: j['series_id'] as String?,
    date: dateFrom(j['local_date'] as String),
    direction: directionFrom(j['direction']),
    pickupTime: parseClock(j['local_pickup_time'] as String),
    pickupAt: _time(j['pickup_at']),
    riderId: (j['rider_id'] as String?) ?? '',
    riderName: (j['rider_name'] as String?) ?? (j['rider_first_name'] as String?) ?? '',
    status: rideStatusFrom(j['status']),
    coverStatus: coverStatusFrom(j['cover_status']),
    coverLabel: (j['cover_label'] as String?) ?? '',
    cover: cover is Map<String, Object?> ? leaveCoverFromJson(cover) : null,
    offerId: j['offer_id'] as String?,
  );
}

LeaveRider leaveRiderFromJson(Map<String, Object?> j) {
  final rides = [for (final r in _maps(j['rides'])) leaveRideFromJson(r)];
  return LeaveRider(
    riderId: (j['rider_id'] as String?) ?? '',
    name: (j['name'] as String?) ?? (j['first_name'] as String?) ?? '',
    rideCount: j['ride_count'] == null ? rides.length : _int(j['ride_count']),
    times: [for (final t in (j['times'] as List? ?? const [])) parseClock(t as String)],
    rides: rides,
  );
}

LeavePreview leavePreviewFromJson(Map<String, Object?> j) {
  final rides = [for (final r in _maps(j['rides'])) leaveRideFromJson(r)];
  return LeavePreview(
    from: dateFrom((j['from_date'] ?? j['from']) as String),
    to: dateFrom((j['to_date'] ?? j['to']) as String),
    days: _int(j['days']),
    rideCount: j['ride_count'] == null ? rides.length : _int(j['ride_count']),
    message: (j['message'] as String?) ?? '',
    rides: rides,
    riders: [for (final r in _maps(j['riders'])) leaveRiderFromJson(r)],
  );
}

/// Whether an error's `state` is a leave (409 leave_overlaps, already_ended).
bool looksLikeLeave(Map<String, Object?> j) => j.containsKey('from_date') && j.containsKey('back_on');

DriverLeave leaveFromJson(Map<String, Object?> j) {
  final rides = [for (final r in _maps(j['rides'])) leaveRideFromJson(r)];
  final to = dateFrom((j['to_date'] ?? j['to']) as String);
  return DriverLeave(
    id: j['id'] as String,
    from: dateFrom((j['from_date'] ?? j['from']) as String),
    to: to,
    days: _int(j['days']),
    backOn: _date(j['back_on']) ?? addDays(to, 1),
    status: leaveStatusFrom(j['status']),
    createdAt: _time(j['created_at']),
    changedAt: _time(j['changed_at']),
    cancelledAt: _time(j['cancelled_at']),
    rideCount: j['ride_count'] == null ? rides.length : _int(j['ride_count']),
    rides: rides,
    riders: [for (final r in _maps(j['riders'])) leaveRiderFromJson(r)],
  );
}

List<String> _ids(Object? v) => [for (final x in (v as List? ?? const [])) '$x'];

LeaveChange leaveChangeFromJson(Map<String, Object?> j) => LeaveChange(
      leave: j['leave'] is Map<String, Object?> ? leaveFromJson(j['leave'] as Map<String, Object?>) : null,
      ridesReturned: _ids(j['rides_returned']),
      ridesCovered: _ids(j['rides_covered']),
      ridesStillOpen: _ids(j['rides_still_open']),
    );

RegularSlot regularSlotFromJson(Map<String, Object?> j) => RegularSlot(
      slotId: (j['slot_id'] ?? j['id']) as String,
      seriesId: (j['series_id'] as String?) ?? '',
      weekday: _int(j['weekday']),
      direction: directionFrom(j['direction']),
      pickupTime: parseClock(j['local_pickup_time'] as String),
      riderId: (j['rider_id'] as String?) ?? '',
      riderName: (j['rider_name'] as String?) ?? '',
      pickup: placeFromJson((j['pickup'] as Map<String, Object?>?) ?? const {}),
      drop: placeFromJson((j['drop'] as Map<String, Object?>?) ?? const {}),
    );

int? _weekdayOrNull(Object? v) => switch (v) {
      num n => n.toInt(),
      String s => const {'MON': 1, 'TUE': 2, 'WED': 3, 'THU': 4, 'FRI': 5, 'SAT': 6, 'SUN': 7}[s.toUpperCase()],
      _ => null,
    };

RegularDays regularDaysFromJson(Map<String, Object?> j) => RegularDays(
      dayOff: _weekdayOrNull(j['day_off']),
      riders: [
        for (final r in _maps(j['riders']))
          RegularRider(
            riderId: (r['rider_id'] as String?) ?? '',
            name: (r['name'] as String?) ?? (r['first_name'] as String?) ?? '',
            seriesId: (r['series_id'] as String?) ?? '',
            pickup: placeFromJson((r['pickup'] as Map<String, Object?>?) ?? const {}),
            drop: placeFromJson((r['drop'] as Map<String, Object?>?) ?? const {}),
            slots: [for (final x in _maps(r['slots'])) regularSlotFromJson(x)],
          ),
      ],
    );

SlotReleasePreview slotReleasePreviewFromJson(Map<String, Object?> j) => SlotReleasePreview(
      slotId: j['slot_id'] as String,
      slot: regularSlotFromJson({'slot_id': j['slot_id'], ...(j['slot'] as Map<String, Object?>)}),
      rides: [for (final r in _maps(j['rides'])) driverRideFromJson(r)],
      message: (j['message'] as String?) ?? '',
    );

SlotRelease slotReleaseFromJson(Map<String, Object?> j, String slotId) {
  final offer = j['offer'];
  return SlotRelease(
    slotId: slotId,
    offerId: offer is Map<String, Object?> ? offer['id'] as String? : null,
    rides: [for (final r in _maps(j['rides'])) driverRideFromJson(r)],
  );
}

DayOffPreview dayOffPreviewFromJson(Map<String, Object?> j) => DayOffPreview(
      dayOff: _weekdayOrNull(j['day_off']),
      slots: [for (final x in _maps(j['slots'])) regularSlotFromJson(x)],
      message: (j['message'] as String?) ?? '',
    );

DayOffChange dayOffChangeFromJson(Map<String, Object?> j) => DayOffChange(
      dayOff: _weekdayOrNull(j['day_off']),
      slotsReleased: _ids(j['slots_released']),
      offerIds: [for (final o in _maps(j['offers'])) o['id'] as String],
    );
