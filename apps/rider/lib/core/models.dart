/// Domain models shared by the rider app, its fake backend and tests.
library;

enum RideType { bike, auto, cabHatchback, cabSedan, cabSuv }

extension RideTypeInfo on RideType {
  /// Key used by the backend (`vehicle_type`, ride-type config).
  String get configKey => switch (this) {
        RideType.bike => 'bike',
        RideType.auto => 'auto',
        RideType.cabHatchback => 'cab_hatchback',
        RideType.cabSedan => 'cab_sedan',
        RideType.cabSuv => 'cab_suv',
      };

  /// "Cab · Sedan": the type with its group, as on R1.4 and Home.
  String get label => switch (this) {
        RideType.bike => 'Bike',
        RideType.auto => 'Auto',
        RideType.cabHatchback => 'Cab · Hatchback',
        RideType.cabSedan => 'Cab · Sedan',
        RideType.cabSuv => 'Cab · SUV',
      };

  /// "Sedan": the row title on R1.3, and "{ride type} drivers" in sentences.
  String get shortLabel => switch (this) {
        RideType.bike => 'Bike',
        RideType.auto => 'Auto',
        RideType.cabHatchback => 'Hatchback',
        RideType.cabSedan => 'Sedan',
        RideType.cabSuv => 'SUV',
      };

  /// Lower-case noun used in sentences, e.g. "every sedan driver".
  String get noun => switch (this) {
        RideType.bike => 'bike',
        RideType.auto => 'auto',
        RideType.cabHatchback => 'hatchback',
        RideType.cabSedan => 'sedan',
        RideType.cabSuv => 'SUV',
      };

  String get description => switch (this) {
        RideType.bike => '1 rider · helmet provided',
        RideType.auto => 'Up to 3 riders · open sides',
        RideType.cabHatchback => '4 seats · AC',
        RideType.cabSedan => '4 seats · AC · laptop bag fits',
        RideType.cabSuv => '6 seats · AC · big boot',
      };

  bool get isCab => this == RideType.cabHatchback || this == RideType.cabSedan || this == RideType.cabSuv;

  static RideType fromKey(String key) => RideType.values.firstWhere((t) => t.configKey == key);

  /// Null for a type this app version doesn't know.
  static RideType? tryKey(String? key) {
    for (final t in RideType.values) {
      if (t.configKey == key) return t;
    }
    return null;
  }
}

/// The only city until multi-city sign-up exists (the backend's `city`).
const defaultCity = 'blr';

/// "Bengaluru" for the backend's city code.
String cityName(String code) => switch (code) {
      'blr' => 'Bengaluru',
      _ => code,
    };

/// R1.2's two-way choice. Only the app uses it: the backend gets one slot per day.
enum CommuteRepeat { everyWeekday, chosenDays }

enum TimingMode { pickupAt, arriveBy }

enum PaymentMethod { upi, cash }

extension PaymentMethodInfo on PaymentMethod {
  String get label => switch (this) {
        PaymentMethod.upi => 'UPI',
        PaymentMethod.cash => 'Cash',
      };
}

enum RidePreference { acOn, quiet, womanDriver }

extension RidePreferenceInfo on RidePreference {
  String get label => switch (this) {
        RidePreference.acOn => 'AC on',
        RidePreference.quiet => 'Quiet ride',
        RidePreference.womanDriver => 'Woman driver',
      };
}

class Place {
  const Place({
    required this.id,
    required this.title,
    this.detail = '',
    required this.lat,
    required this.lng,
  });

  final String id;

  /// Short name shown in summaries, e.g. "Home" or "Embassy Tech Village".
  /// Sent to the backend as the place's `label`.
  final String title;

  /// Extra detail, e.g. "14th Main, HSR Layout" or "Gate 3".
  final String detail;
  final double lat;
  final double lng;

  String get display {
    if (detail.isEmpty) return title;
    return title == 'Home' || title == 'Office' ? '$title · $detail' : '$title, $detail';
  }

  @override
  bool operator ==(Object other) => other is Place && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

class TripEstimate {
  const TripEstimate({required this.distanceKm, required this.minutes, this.polyline});
  final double distanceKm;
  final int minutes;

  /// The road route (encoded polyline) when the maps provider gives one.
  final String? polyline;
}

/// One row on R1.3: a ride type the config allows for regular rides in the
/// rider's city, with its suggested fare per ride for this route.
class RideTypeOption {
  const RideTypeOption({required this.type, required this.fare});

  final RideType type;

  /// Suggested fare per ride, in whole rupees.
  final int fare;
}

/// One leg of a series on one weekday, as the rider asks for it.
class SlotRequest {
  const SlotRequest({
    required this.weekday,
    this.direction = RideDirection.outbound,
    this.timing = TimingMode.pickupAt,
    required this.time,
  });

  /// ISO weekday, 1 = Monday … 7 = Sunday.
  final int weekday;
  final RideDirection direction;
  final TimingMode timing;

  /// Minutes after midnight: the pickup time, or the arrive-by time.
  final int time;
}

/// Everything the rider chose while setting up a regular ride: the body of
/// series.preview, series.create and series.retry.
class CommuteRequest {
  const CommuteRequest({
    required this.pickup,
    required this.drop,
    required this.slots,
    required this.rideType,
    this.preferences = const {},
    this.usualPayment = PaymentMethod.upi,
    this.startDate,
  });

  final Place pickup;
  final Place drop;

  /// One per weekday and direction ("Same time every day" sends the same
  /// time for every day).
  final List<SlotRequest> slots;
  final RideType rideType;
  final Set<RidePreference> preferences;
  final PaymentMethod usualPayment;

  /// The earliest start wanted, or null: the first chosen weekday from tomorrow.
  final DateTime? startDate;

  /// ISO weekdays with an outbound slot.
  Set<int> get weekdays => {for (final s in slots) if (s.direction == RideDirection.outbound) s.weekday};

  bool get returnTrip => slots.any((s) => s.direction == RideDirection.returnLeg);
}

/// What the backend works out from a request (series.preview); nothing is saved.
class SeriesPreview {
  const SeriesPreview({
    required this.rideType,
    required this.distanceKm,
    required this.travelMinutes,
    required this.startDate,
    required this.suggestedFare,
    required this.ridesPerMonth,
    required this.slots,
  });

  final RideType rideType;
  final double distanceKm;
  final int travelMinutes;
  final DateTime startDate;
  final int suggestedFare;
  final int ridesPerMonth;
  final List<SeriesSlot> slots;
}

/// Where a series is. Only the server moves it.
enum SeriesStatus { findingDriver, active, paused, noDriverFound, ended }

/// A round of offers to drivers: open, closing (the window passed, the pick
/// is running) or closed.
enum OfferStatus { open, closing, closed }

enum OfferOutcome { assigned, noFit, cancelled }

/// The latest round of a series' request. The rider app shows no rounds;
/// they are here for tests and support.
class SeriesOffer {
  const SeriesOffer({
    required this.id,
    required this.round,
    required this.status,
    required this.openedAt,
    required this.expiresAt,
    this.outcome,
  });

  final String id;
  final int round;
  final OfferStatus status;
  final DateTime openedAt;
  final DateTime expiresAt;
  final OfferOutcome? outcome;
}

/// One weekday and direction of a series, with its driver once picked.
class SeriesSlot {
  const SeriesSlot({
    this.id,
    required this.weekday,
    required this.direction,
    required this.timing,
    this.arriveByTime,
    required this.pickupTime,
    this.estimatedDropTime,
    this.driver,
    this.active = true,
    this.findingDriver = false,
  });

  final String? id;

  /// ISO weekday, 1 = Monday … 7 = Sunday.
  final int weekday;
  final RideDirection direction;
  final TimingMode timing;

  /// R3: a slot offer is looking for a new regular driver for this weekday
  /// (the rider moved it to a time its driver can't make).
  final bool findingDriver;

  /// Minutes after midnight, for an arrive-by slot.
  final int? arriveByTime;

  /// Minutes after midnight. For arrive-by, worked out by the server.
  final int pickupTime;
  final int? estimatedDropTime;
  final Driver? driver;
  final bool active;

  /// The time the rider entered: arrive-by time, or the pickup time.
  int get enteredTime => timing == TimingMode.arriveBy ? (arriveByTime ?? pickupTime) : pickupTime;

  SeriesSlot withDriver(Driver? d) => SeriesSlot(
        id: id,
        weekday: weekday,
        direction: direction,
        timing: timing,
        arriveByTime: arriveByTime,
        pickupTime: pickupTime,
        estimatedDropTime: estimatedDropTime,
        driver: d,
        active: active,
        findingDriver: findingDriver,
      );

  /// The slot at a new time (R3 weekday change), with [driver] (null clears it).
  SeriesSlot moved({
    required TimingMode timing,
    int? arriveByTime,
    required int pickupTime,
    required int travelMinutes,
    required Driver? driver,
    required bool findingDriver,
  }) =>
      SeriesSlot(
        id: id,
        weekday: weekday,
        direction: direction,
        timing: timing,
        arriveByTime: arriveByTime,
        pickupTime: pickupTime,
        estimatedDropTime: pickupTime + travelMinutes,
        driver: driver,
        active: active,
        findingDriver: findingDriver,
      );
}

/// A regular ride: the rider's request and, once picked, its drivers.
class Series {
  const Series({
    required this.id,
    required this.status,
    required this.rideType,
    required this.preferences,
    required this.pickup,
    required this.drop,
    required this.startDate,
    required this.distanceKm,
    required this.travelMinutes,
    required this.suggestedFare,
    required this.usualPayment,
    required this.requestedAt,
    required this.slots,
    this.city = 'blr',
    this.version = 1,
    this.offer,
    this.pause,
    this.endsOn,
    this.endReason,
    this.endedAt,
    this.lastRide,
    this.statusLabel,
  });

  final String id;
  final SeriesStatus status;

  /// R5: the date of the chosen last ride once an end is scheduled (and
  /// today for an "End now"), else null.
  final DateTime? endsOn;

  /// R5: why the rider ended it (`changing_job`, …), if they said.
  final String? endReason;

  /// R5: when the series became `ended`.
  final DateTime? endedAt;

  /// R5: the chosen last ride while an end is scheduled.
  final LastRide? lastRide;

  /// The backend's chip ("Active", "Ends Fri 27 Nov", …); null from old data.
  final String? statusLabel;

  /// R5.4: an end is scheduled and hasn't happened yet.
  bool get endScheduled => endsOn != null && status != SeriesStatus.ended;

  /// R3: the running or upcoming pause, or null.
  final SeriesPause? pause;
  final String city;
  final RideType rideType;
  final Set<RidePreference> preferences;
  final Place pickup;
  final Place drop;
  final DateTime startDate;
  final double distanceKm;
  final int travelMinutes;
  final int suggestedFare;
  final PaymentMethod usualPayment;
  final DateTime requestedAt;
  final int version;
  final List<SeriesSlot> slots;

  /// The latest round, whatever its status.
  final SeriesOffer? offer;

  List<SeriesSlot> get outbound => [for (final s in slots) if (s.direction == RideDirection.outbound) s]
    ..sort((a, b) => a.weekday.compareTo(b.weekday));

  List<SeriesSlot> get returns => [for (final s in slots) if (s.direction == RideDirection.returnLeg) s]
    ..sort((a, b) => a.weekday.compareTo(b.weekday));

  /// ISO weekdays with an outbound slot.
  Set<int> get weekdays => {for (final s in outbound) s.weekday};

  bool get returnTrip => slots.any((s) => s.direction == RideDirection.returnLeg);

  SeriesSlot? slotFor(int weekday, RideDirection direction) {
    for (final s in slots) {
      if (s.weekday == weekday && s.direction == direction) return s;
    }
    return null;
  }

  /// The request that made this series, e.g. to change it and try again.
  CommuteRequest toRequest() => CommuteRequest(
        pickup: pickup,
        drop: drop,
        slots: [
          for (final s in slots) SlotRequest(weekday: s.weekday, direction: s.direction, timing: s.timing, time: s.enteredTime),
        ],
        rideType: rideType,
        preferences: {...preferences},
        usualPayment: usualPayment,
      );

  Series copyWith({
    SeriesStatus? status,
    List<SeriesSlot>? slots,
    SeriesOffer? offer,
    bool clearOffer = false,
    DateTime? startDate,
    RideType? rideType,
    Set<RidePreference>? preferences,
    int? suggestedFare,
    int? travelMinutes,
    double? distanceKm,
    DateTime? requestedAt,
    PaymentMethod? usualPayment,
    SeriesPause? pause,
    bool clearPause = false,
    DateTime? endsOn,
    String? endReason,
    DateTime? endedAt,
    LastRide? lastRide,
    bool clearEnd = false,
    String? statusLabel,
  }) =>
      Series(
        id: id,
        status: status ?? this.status,
        city: city,
        rideType: rideType ?? this.rideType,
        preferences: preferences ?? this.preferences,
        pickup: pickup,
        drop: drop,
        startDate: startDate ?? this.startDate,
        distanceKm: distanceKm ?? this.distanceKm,
        travelMinutes: travelMinutes ?? this.travelMinutes,
        suggestedFare: suggestedFare ?? this.suggestedFare,
        usualPayment: usualPayment ?? this.usualPayment,
        requestedAt: requestedAt ?? this.requestedAt,
        version: version + 1,
        slots: slots ?? this.slots,
        offer: clearOffer ? null : (offer ?? this.offer),
        pause: clearPause ? null : (pause ?? this.pause),
        endsOn: clearEnd ? null : (endsOn ?? this.endsOn),
        endReason: clearEnd ? null : (endReason ?? this.endReason),
        endedAt: endedAt ?? this.endedAt,
        lastRide: clearEnd ? null : (lastRide ?? this.lastRide),
        statusLabel: statusLabel ?? this.statusLabel,
      );

  /// The first slot's driver: "{driver} keeps your days".
  Driver? get mainDriver => slots.map((x) => x.driver).whereType<Driver>().firstOrNull;

  /// Weekdays (outbound) whose slot offer is looking for a new regular driver.
  List<SeriesSlot> get findingSlots => [for (final x in slots) if (x.findingDriver) x]
    ..sort((a, b) => a.weekday != b.weekday ? a.weekday.compareTo(b.weekday) : a.direction.index.compareTo(b.direction.index));
}

class Driver {
  const Driver({
    required this.id,
    required this.name,
    required this.vehicle,
    required this.plate,
    required this.rating,
    this.upiId = '',
    this.phone,
    this.rideType,
  });

  final String id;
  final String name;

  /// For the rider's Call button once a ride is under way. Null when the
  /// backend doesn't share it.
  final String? phone;

  /// e.g. "Green auto · 3 seats" (the backend's `vehicle_desc`).
  final String vehicle;

  /// e.g. "KA 05 AB 1234" (the backend's `vehicle_number`).
  final String plate;
  final double rating;
  final String upiId;
  final RideType? rideType;

  String get firstName => name.split(' ').first;

  String get initials {
    final parts = name.split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }

  /// "Green auto" from "Green auto · 3 seats".
  String get car => vehicle.split(' · ').first;

  Driver withPhone(String? value) =>
      Driver(id: id, name: name, vehicle: vehicle, plate: plate, rating: rating, upiId: upiId, phone: value, rideType: rideType);
}

class RiderProfile {
  const RiderProfile({required this.phone, this.name, this.oneTimeRidesEnabled = false});
  final String phone;
  final String? name;

  /// R6: the one-time rides feature switch (`GET /v1/me`
  /// `one_time_rides_enabled`). Off: every one-time entry point is hidden.
  final bool oneTimeRidesEnabled;

  /// "Priya" from "Priya Sharma"; null when the name isn't known.
  String? get firstName {
    final n = name?.trim();
    if (n == null || n.isEmpty) return null;
    return n.split(' ').first;
  }
}

class HomeData {
  const HomeData({required this.profile, required this.series});
  final RiderProfile profile;

  /// The rider's series that aren't ended, newest first.
  final List<Series> series;
}

class ApiException implements Exception {
  const ApiException(this.code, this.message, {this.state, this.extra = const {}});
  final String code;
  final String message;

  /// The object as it is now (e.g. the series after a 409), when the server sent it.
  final Object? state;

  /// Other top-level fields of the error (R3: `ride_ids` and `cutoff_at` of
  /// too_close_to_pickup, `preview` of needs_confirmation, `pause` of
  /// pause_exists), as sent.
  final Map<String, Object?> extra;

  /// too_close_to_pickup: the rides past the cutoff.
  List<String> get rideIds => [for (final x in (extra['ride_ids'] as List? ?? const [])) '$x'];

  @override
  String toString() => 'ApiException($code): $message';
}

// ---------------------------------------------------------------- flow R2

/// A ride's status as the backend stores it (backend/API.md, "The daily ride").
/// There is no confirmed state: "I've arrived" and "Start ride" are
/// timestamps on an `on_the_way` ride.
enum RideStatus { assigned, needsDriver, onTheWay, completed, riderNoShow, failed, skipped, cancelled }

/// What the rider sees, worked out from the status and the timestamps.
enum RidePhase { confirmed, onTheWay, arrived, inRide, completed, noShow, findingDriver, noDriver, skipped, cancelled }

extension RidePhaseInfo on RidePhase {
  /// The driver is on the way, waiting, or driving: the ride screens are live.
  bool get isLive => this == RidePhase.onTheWay || this == RidePhase.arrived || this == RidePhase.inRide;

  /// Nothing more will happen to this ride.
  bool get isOver =>
      this == RidePhase.completed ||
      this == RidePhase.noShow ||
      this == RidePhase.noDriver ||
      this == RidePhase.skipped ||
      this == RidePhase.cancelled;
}

enum RideDirection { outbound, returnLeg }

/// How the driver says the fare was paid.
enum DriverPaymentMark { upi, cash, notPaid }

/// Worked out by the server from both marks.
enum PaymentStatus { paid, paidByRider, unpaid, disputed, unmarked }

/// R2.4's tags, with the backend's keys.
const rideTags = <(String, String)>[
  ('on_time', 'On time'),
  ('smooth_driving', 'Smooth driving'),
  ('clean_vehicle', 'Clean vehicle'),
  ('good_route', 'Good route'),
];

class RideRating {
  const RideRating({required this.stars, this.tags = const [], this.note});
  final int stars;

  /// Backend keys: `on_time`, `smooth_driving`, `clean_vehicle`, `good_route`.
  final List<String> tags;
  final String? note;
}

/// One leg of a commute on one day (the backend's ride object).
class Ride {
  const Ride({
    required this.id,
    this.seriesId,
    required this.date,
    required this.direction,
    required this.status,
    required this.pickup,
    required this.drop,
    required this.pickupAt,
    this.dropAt,
    required this.travelMinutes,
    this.distanceKm = 0,
    required this.fare,
    required this.rideType,
    this.usualPayment = PaymentMethod.upi,
    this.driver,
    this.stateLabel,
    this.onTheWayAt,
    this.arrivedAt,
    this.pickedUpAt,
    this.completedAt,
    this.noShowAt,
    this.failedAt,
    this.lateNoticeAt,
    this.onMyWayOpensAt,
    this.setsOffBy,
    this.noShowOpensAt,
    this.failReason,
    this.riderPaidMark,
    this.driverPaidMark,
    this.paymentStatus = PaymentStatus.unmarked,
    this.riderStars,
    this.riderTags = const [],
    this.riderNote,
    this.route,
    this.skipReason,
    this.riderChanged = false,
    this.isCover = false,
    this.finding = false,
    this.needsDriverReason,
    this.reasonLine,
    this.regularDriver,
    this.regularDriverNextDate,
    this.isOneTime = false,
    this.bookedForLater = false,
    this.offer,
    this.etaMinutes,
    this.canCancel = false,
    this.cancelNeedsReason = false,
    this.cancelUntil,
    this.cancelReason,
    this.cancelledAt,
    this.retryOf,
    this.makeItWeekly,
    this.bookOneTime = false,
  });

  final String id;
  final String? seriesId;

  /// R6: a one-time ride (`kind = 'one_time'`): no series, its own route.
  final bool isOneTime;

  /// R6: booked for a set time later (`booked_for = 'later'`), not now.
  final bool bookedForLater;

  /// The offer looking for a driver (R4 one-ride, R6 one-time rounds), if any.
  final RideOffer? offer;

  /// R6.4: minutes until the driver reaches the pickup (on the way, not arrived).
  final int? etaMinutes;

  /// R6: whether the rider can cancel now (one-time rides).
  final bool canCancel;

  /// R6: the driver has arrived: cancelling needs a reason and tells them.
  final bool cancelNeedsReason;

  /// R6.7: later rides can be cancelled until this time (1 hour before pickup).
  final DateTime? cancelUntil;
  final String? cancelReason;
  final DateTime? cancelledAt;

  /// R6: the failed one-time ride this one retries.
  final String? retryOf;

  /// R6.6: what "Make it a weekly ride" fills in (completed one-time rides).
  final MakeItWeekly? makeItWeekly;

  /// R4.3 / R6.3: show "Book a one-time ride" (failed, feature on).
  final bool bookOneTime;

  /// R4: another driver covers this one ride for the slot's regular driver.
  final bool isCover;

  /// R4: an offer (one-ride, or the slot's) is looking for a driver now.
  final bool finding;

  /// R4: why the ride needed a driver: `leave`, `gave_up`, `no_on_my_way`,
  /// `rider_change`, `slot_released`, `day_off_change`, `no_slot_driver`.
  final String? needsDriverReason;

  /// R4.1's reason: "Ravi is off on Wednesday", "Ravi can't make this
  /// ride", "Ravi hasn't started yet", "Your new time doesn't fit Ravi's day".
  final String? reasonLine;

  /// R4: the slot's regular driver (name and phone only).
  final Driver? regularDriver;

  /// R4.2: the regular driver's next ride of this series ("{regular} is back
  /// on {date}"), for a cover or a ride that needs a driver.
  final DateTime? regularDriverNextDate;

  /// R3: why a skipped ride is skipped (the rider, or a pause).
  final SkipReason? skipReason;

  /// R3: the rider skipped or moved this date by hand; weekday changes leave it.
  final bool riderChanged;

  /// The local date of the pickup.
  final DateTime date;
  final RideDirection direction;
  final RideStatus status;
  final Place pickup;
  final Place drop;
  final DateTime pickupAt;
  final DateTime? dropAt;
  final int travelMinutes;
  final double distanceKm;
  final int fare;
  final RideType rideType;
  final PaymentMethod usualPayment;

  /// Null while the ride needs a driver.
  final Driver? driver;

  /// The server's R2.1 chip ("Driver confirmed", "Ravi is on the way", …).
  final String? stateLabel;
  final DateTime? onTheWayAt;
  final DateTime? arrivedAt;
  final DateTime? pickedUpAt;
  final DateTime? completedAt;
  final DateTime? noShowAt;
  final DateTime? failedAt;

  /// When the rider said "I'm running late" (once per ride).
  final DateTime? lateNoticeAt;

  /// On my way opens 60 minutes before pickup; so does Track ride.
  final DateTime? onMyWayOpensAt;

  /// Pickup − 15 minutes: "{driver} usually sets off by …".
  final DateTime? setsOffBy;
  final DateTime? noShowOpensAt;

  /// `no_driver` or `missed_by_outage`.
  final String? failReason;
  final PaymentMethod? riderPaidMark;
  final DriverPaymentMark? driverPaidMark;
  final PaymentStatus paymentStatus;
  final int? riderStars;
  final List<String> riderTags;
  final String? riderNote;

  /// The road route of this leg (encoded polyline), or null: draw a straight line.
  final String? route;

  bool get runningLate => lateNoticeAt != null;
  bool get rated => riderStars != null;

  /// "Morning" before noon, else "Evening" (R2.2, R2.3).
  String get partOfDay => pickupAt.hour < 12 ? 'Morning' : 'Evening';

  RidePhase get phase => switch (status) {
        RideStatus.assigned => RidePhase.confirmed,
        RideStatus.onTheWay => pickedUpAt != null
            ? RidePhase.inRide
            : (arrivedAt != null ? RidePhase.arrived : RidePhase.onTheWay),
        RideStatus.completed => RidePhase.completed,
        RideStatus.riderNoShow => RidePhase.noShow,
        RideStatus.needsDriver => RidePhase.findingDriver,
        RideStatus.failed => RidePhase.noDriver,
        RideStatus.skipped => RidePhase.skipped,
        RideStatus.cancelled => RidePhase.cancelled,
      };

  /// Track ride shows from 60 minutes before pickup, and while the ride is live.
  bool canTrack(DateTime now) {
    if (phase.isLive) return true;
    if (phase != RidePhase.confirmed) return false;
    final opens = onMyWayOpensAt ?? pickupAt.subtract(const Duration(minutes: 60));
    return !now.isBefore(opens);
  }

  /// Skip shows until 1 hour before pickup.
  bool canSkip(DateTime now) {
    if (phase != RidePhase.confirmed && phase != RidePhase.findingDriver) return false;
    return now.isBefore(pickupAt.subtract(const Duration(hours: 1)));
  }

  /// R3's one rule: changes until 1 hour before pickup.
  DateTime get cutoffAt => pickupAt.subtract(changeCutoff);

  Ride copyWith({
    RideStatus? status,
    Driver? driver,
    bool clearDriver = false,
    DateTime? pickupAt,
    DateTime? onMyWayOpensAt,
    DateTime? setsOffBy,
    DateTime? onTheWayAt,
    DateTime? arrivedAt,
    DateTime? pickedUpAt,
    DateTime? completedAt,
    DateTime? noShowAt,
    DateTime? failedAt,
    DateTime? lateNoticeAt,
    DateTime? noShowOpensAt,
    String? failReason,
    PaymentMethod? riderPaidMark,
    DriverPaymentMark? driverPaidMark,
    PaymentStatus? paymentStatus,
    int? riderStars,
    List<String>? riderTags,
    String? riderNote,
    String? stateLabel,
    DateTime? dropAt,
    SkipReason? skipReason,
    bool clearSkipReason = false,
    bool? riderChanged,
    bool? isCover,
    bool? finding,
    String? needsDriverReason,
    String? reasonLine,
    bool clearReasonLine = false,
    Driver? regularDriver,
    DateTime? regularDriverNextDate,
    bool clearRegularDriverNextDate = false,
    RideOffer? offer,
    bool clearOffer = false,
    int? etaMinutes,
    bool clearEta = false,
    bool? canCancel,
    bool? cancelNeedsReason,
    DateTime? cancelUntil,
    String? cancelReason,
    DateTime? cancelledAt,
    bool clearCancel = false,
    PaymentMethod? usualPayment,
    MakeItWeekly? makeItWeekly,
    bool? bookOneTime,
  }) =>
      Ride(
        id: id,
        seriesId: seriesId,
        date: date,
        direction: direction,
        status: status ?? this.status,
        pickup: pickup,
        drop: drop,
        pickupAt: pickupAt ?? this.pickupAt,
        dropAt: dropAt ?? this.dropAt,
        travelMinutes: travelMinutes,
        distanceKm: distanceKm,
        fare: fare,
        rideType: rideType,
        usualPayment: usualPayment ?? this.usualPayment,
        driver: clearDriver ? null : (driver ?? this.driver),
        stateLabel: stateLabel ?? this.stateLabel,
        onTheWayAt: onTheWayAt ?? this.onTheWayAt,
        arrivedAt: arrivedAt ?? this.arrivedAt,
        pickedUpAt: pickedUpAt ?? this.pickedUpAt,
        completedAt: completedAt ?? this.completedAt,
        noShowAt: noShowAt ?? this.noShowAt,
        failedAt: failedAt ?? this.failedAt,
        lateNoticeAt: lateNoticeAt ?? this.lateNoticeAt,
        onMyWayOpensAt: onMyWayOpensAt ?? this.onMyWayOpensAt,
        setsOffBy: setsOffBy ?? this.setsOffBy,
        noShowOpensAt: noShowOpensAt ?? this.noShowOpensAt,
        failReason: failReason ?? this.failReason,
        riderPaidMark: riderPaidMark ?? this.riderPaidMark,
        driverPaidMark: driverPaidMark ?? this.driverPaidMark,
        paymentStatus: paymentStatus ?? this.paymentStatus,
        riderStars: riderStars ?? this.riderStars,
        riderTags: riderTags ?? this.riderTags,
        riderNote: riderNote ?? this.riderNote,
        route: route,
        skipReason: clearSkipReason ? null : (skipReason ?? this.skipReason),
        riderChanged: riderChanged ?? this.riderChanged,
        isCover: isCover ?? this.isCover,
        finding: finding ?? this.finding,
        needsDriverReason: needsDriverReason ?? this.needsDriverReason,
        reasonLine: clearReasonLine ? null : (reasonLine ?? this.reasonLine),
        regularDriver: regularDriver ?? this.regularDriver,
        regularDriverNextDate: clearRegularDriverNextDate ? null : (regularDriverNextDate ?? this.regularDriverNextDate),
        isOneTime: isOneTime,
        bookedForLater: bookedForLater,
        offer: clearOffer ? null : (offer ?? this.offer),
        etaMinutes: clearEta ? null : (etaMinutes ?? this.etaMinutes),
        canCancel: canCancel ?? this.canCancel,
        cancelNeedsReason: cancelNeedsReason ?? this.cancelNeedsReason,
        cancelUntil: cancelUntil ?? this.cancelUntil,
        cancelReason: clearCancel ? null : (cancelReason ?? this.cancelReason),
        cancelledAt: clearCancel ? null : (cancelledAt ?? this.cancelledAt),
        retryOf: retryOf,
        makeItWeekly: makeItWeekly ?? this.makeItWeekly,
        bookOneTime: bookOneTime ?? this.bookOneTime,
      );
}

class GeoPoint {
  const GeoPoint(this.lat, this.lng);
  final double lat;
  final double lng;
}

/// ride.live: what Track ride polls every 10 seconds.
class LiveRide {
  const LiveRide({
    required this.ride,
    this.position,
    this.positionAgeSeconds,
    this.stale = false,
    this.etaMinutes,
    this.arrivalAt,
    this.pin,
  });

  /// The ride as it is now (status, timestamps, driver).
  final Ride ride;

  /// The driver's latest position: only while the ride is on the way and the
  /// driver has sent one.
  final GeoPoint? position;
  final int? positionAgeSeconds;

  /// The position is over a minute old: "Last seen {n} min ago".
  final bool stale;

  /// To the pickup, or to the drop-off once picked up. At least 1.
  final int? etaMinutes;
  final DateTime? arrivalAt;

  /// Always null: no PIN step for now (HLD).
  final String? pin;

  String get rideId => ride.id;
  RideStatus get status => ride.status;
  String get stateLabel => ride.stateLabel ?? ride.chipLabel;
  RidePhase get phase => ride.phase;
  GeoPoint? get driverAt => position;
}

extension RideLabels on Ride {
  String get driverFirstName => driver?.firstName ?? 'Your driver';

  /// R4.3: nobody could be found to drive it ("Please make your own way").
  bool get noDriverFound => status == RideStatus.failed && failReason != 'missed_by_outage';

  /// The regular driver's first name, for R4's lines.
  String get regularFirstName => regularDriver?.firstName ?? 'Your driver';

  /// R4.5: how many minutes after pickup the driver will arrive, from the
  /// live ETA; null unless on the way, not yet arrived, and more than 10
  /// minutes late.
  int? minutesLate(DateTime now, {int? etaMinutes, DateTime? arrivalAt}) {
    if (phase != RidePhase.onTheWay) return null;
    final at = arrivalAt ?? (etaMinutes == null ? null : now.add(Duration(minutes: etaMinutes)));
    if (at == null) return null;
    final late = at.difference(pickupAt);
    if (late <= const Duration(minutes: 10)) return null;
    return (late.inSeconds / 60).ceil();
  }

  /// R2.1's state chip: "Driver confirmed", "Ravi is on the way", …
  String get chipLabel => switch (phase) {
        RidePhase.confirmed when isOneTime => '$driverFirstName will pick you up',
        RidePhase.findingDriver when isOneTime => 'Finding a driver',
        RidePhase.confirmed => 'Driver confirmed',
        RidePhase.onTheWay => '$driverFirstName is on the way',
        RidePhase.arrived => '$driverFirstName has arrived',
        RidePhase.inRide => 'In the ride',
        RidePhase.completed => 'Completed',
        RidePhase.noShow => 'Missed',
        RidePhase.findingDriver => 'Finding another driver',
        RidePhase.noDriver => 'No driver found',
        RidePhase.skipped => 'Skipped',
        RidePhase.cancelled => 'Cancelled',
      };
}

// ---------------------------------------------------------------- flow R3

/// The one rule riders see: any change is allowed until 1 hour before the
/// earlier of the old and the new pickup (the server's clock decides).
const changeCutoff = Duration(hours: 1);

/// Whether a change from [oldPickup] to [newPickup] (null: no new time) is
/// still allowed at [now].
bool beforeCutoff(DateTime now, DateTime oldPickup, [DateTime? newPickup]) {
  final earlier = newPickup != null && newPickup.isBefore(oldPickup) ? newPickup : oldPickup;
  return now.isBefore(earlier.subtract(changeCutoff));
}

/// Why a ride is skipped: the rider skipped that date, or a pause covers it.
enum SkipReason { rider, pause }

enum PauseStatus { scheduled, running, ended, cancelled }

/// A pause of a series: rides from [from] to the day before [backOn] are
/// skipped; the drivers keep their days.
class SeriesPause {
  const SeriesPause({
    required this.id,
    required this.seriesId,
    required this.from,
    required this.backOn,
    required this.status,
    this.createdAt,
    this.endedEarlyAt,
    this.cancelledAt,
  });

  final String id;
  final String seriesId;

  /// The first paused day (local date).
  final DateTime from;

  /// The first day the rides start again (local date).
  final DateTime backOn;
  final PauseStatus status;
  final DateTime? createdAt;
  final DateTime? endedEarlyAt;
  final DateTime? cancelledAt;

  /// The last paused day: the day before [backOn].
  DateTime get lastDay => DateTime(backOn.year, backOn.month, backOn.day - 1);

  bool get isScheduled => status == PauseStatus.scheduled;
  bool get isRunning => status == PauseStatus.running;

  /// Scheduled or running.
  bool get isLive => isScheduled || isRunning;

  /// Whether [date] is a paused day.
  bool covers(DateTime date) {
    final d = DateTime(date.year, date.month, date.day);
    return !d.isBefore(from) && d.isBefore(backOn);
  }

  SeriesPause copyWith({DateTime? backOn, PauseStatus? status, DateTime? endedEarlyAt, DateTime? cancelledAt}) => SeriesPause(
        id: id,
        seriesId: seriesId,
        from: from,
        backOn: backOn ?? this.backOn,
        status: status ?? this.status,
        createdAt: createdAt,
        endedEarlyAt: endedEarlyAt ?? this.endedEarlyAt,
        cancelledAt: cancelledAt ?? this.cancelledAt,
      );
}

/// One ride on R3.2's Schedule (schedule.month): a generated ride, or one
/// that will be generated ([id] null, status `scheduled`, shown as Booked).
class ScheduleRide {
  const ScheduleRide({
    this.id,
    required this.date,
    required this.direction,
    required this.pickupAt,
    required this.status,
    this.stateLabel,
    this.skipReason,
    this.riderChanged = false,
    this.driver,
    this.paidMark,
    this.paymentStatus = PaymentStatus.unmarked,
    this.fare = 0,
    this.canChange = false,
    this.cutoffAt,
  });

  /// Null: not generated yet (more than 14 days away).
  final String? id;
  final DateTime date;
  final RideDirection direction;
  final DateTime pickupAt;

  /// The ride's status; null for a date not generated yet (`scheduled`).
  final RideStatus? status;
  final String? stateLabel;
  final SkipReason? skipReason;
  final bool riderChanged;
  final Driver? driver;

  /// The payment mark (`upi`, `cash`, `not_paid`), as sent.
  final String? paidMark;
  final PaymentStatus paymentStatus;
  final int fare;

  /// The server's view: the 1-hour cutoff hasn't passed and the ride can be changed.
  final bool canChange;
  final DateTime? cutoffAt;

  bool get generated => id != null;
  bool get isScheduled => status == null;

  /// Minutes after midnight of the pickup (local).
  int get pickupTime => pickupAt.hour * 60 + pickupAt.minute;

  /// Booked, with or without a driver: can be skipped or moved.
  bool get isOpen => status == null || status == RideStatus.assigned || status == RideStatus.needsDriver;

  bool get isSkipped => status == RideStatus.skipped;
  bool get riderSkipped => isSkipped && skipReason != SkipReason.pause;

  /// Before the 1-hour cutoff, by the server's mark and the app's clock.
  bool beforeCutoff(DateTime now) => canChange && now.isBefore(cutoffAt ?? pickupAt.subtract(changeCutoff));

  /// "Morning" for the outbound ride, "Return" for the way back (R3.1).
  String get legLabel => direction == RideDirection.outbound ? 'Morning' : 'Return';

  String get label => stateLabel ?? (status == null ? 'Booked' : _statusLabel(status!));

  static String _statusLabel(RideStatus s) => switch (s) {
        RideStatus.assigned => 'Driver confirmed',
        RideStatus.needsDriver => 'Finding another driver',
        RideStatus.onTheWay => 'On the way',
        RideStatus.completed => 'Completed',
        RideStatus.riderNoShow => 'Missed',
        RideStatus.failed => 'No driver found',
        RideStatus.skipped => 'Skipped',
        RideStatus.cancelled => 'Cancelled',
      };
}

/// One date on the Schedule with its rides (only dates that have rides).
class ScheduleDay {
  const ScheduleDay({required this.date, this.paused = false, this.rides = const []});
  final DateTime date;
  final bool paused;

  /// Outbound first.
  final List<ScheduleRide> rides;
}

/// R3.2's "This month" card.
class ScheduleSummary {
  const ScheduleSummary({this.ridesTaken = 0, this.ridesTotal = 0, this.ridesSkipped = 0, this.paidAmount = 0});
  final int ridesTaken;
  final int ridesTotal;
  final int ridesSkipped;

  /// Rupees the rider marked as paid.
  final int paidAmount;
}

/// schedule.month: a series' rides in one month, its pauses, the summary.
class ScheduleMonth {
  const ScheduleMonth({
    required this.seriesId,
    required this.month,
    required this.days,
    this.pauses = const [],
    this.summary = const ScheduleSummary(),
  });

  final String seriesId;

  /// The first of the month.
  final DateTime month;
  final List<ScheduleDay> days;
  final List<SeriesPause> pauses;
  final ScheduleSummary summary;

  ScheduleDay? day(DateTime date) {
    for (final d in days) {
      if (d.date.year == date.year && d.date.month == date.month && d.date.day == date.day) return d;
    }
    return null;
  }
}

/// The server's answer to "can the driver still do this?" for one ride
/// (rides.unskip.preview, ride.change_time.preview and the by-date form).
class ChangePreview {
  const ChangePreview({
    this.rideId,
    required this.date,
    this.oldPickupAt,
    required this.pickupAt,
    this.arriveByTime,
    this.cutoffAt,
    required this.fits,
    this.reason,
    this.driver,
    this.message = '',
    this.needsConfirmation = false,
  });

  final String? rideId;
  final DateTime date;
  final DateTime? oldPickupAt;

  /// The (new) pickup.
  final DateTime pickupAt;

  /// Minutes after midnight, when the rider gave an arrival time.
  final int? arriveByTime;
  final DateTime? cutoffAt;
  final bool fits;

  /// `day_off` | `leave` | `previous_ride` | `next_ride` | `no_driver`.
  final String? reason;

  /// The driver asked (only id and name are sent).
  final Driver? driver;

  /// The server's sentence (its own time format); the app writes its own.
  final String message;

  /// The ride would go to another driver: the rider must confirm.
  final bool needsConfirmation;

  int get pickupTime => pickupAt.hour * 60 + pickupAt.minute;
}

/// One weekday of slots.change_time (preview or result).
class SlotChange {
  const SlotChange({
    required this.weekday,
    required this.direction,
    this.slotId,
    required this.oldPickupTime,
    required this.pickupTime,
    this.arriveByTime,
    this.firstDate,
    required this.fits,
    this.reason,
    this.driver,
    this.message = '',
    this.needsConfirmation = false,
    this.outcome,
    this.ridesMoved = 0,
    this.ridesWaiting = 0,
  });

  final int weekday;
  final RideDirection direction;
  final String? slotId;

  /// Minutes after midnight.
  final int oldPickupTime;
  final int pickupTime;
  final int? arriveByTime;

  /// The first date the change applies to (the 1-hour cutoff decides).
  final DateTime? firstDate;
  final bool fits;
  final String? reason;
  final Driver? driver;
  final String message;
  final bool needsConfirmation;

  /// After the change: `moved` (same driver) or `offered` (a slot offer looks
  /// for a new regular driver).
  final String? outcome;
  final int ridesMoved;
  final int ridesWaiting;
}

/// slots.change_time's result: each weekday, and the series as it is now.
class SlotChangeResult {
  const SlotChangeResult({required this.weekdays, this.series});
  final List<SlotChange> weekdays;
  final Series? series;
}

/// series.pause / series.end_pause.
class PauseResult {
  const PauseResult({
    required this.pause,
    this.ridesSkipped = const [],
    this.ridesRestored = const [],
    this.ridesOffered = const [],
    this.commuteDays = 0,
    this.series,
  });

  final SeriesPause pause;
  final List<String> ridesSkipped;
  final List<String> ridesRestored;
  final List<String> ridesOffered;
  final int commuteDays;
  final Series? series;
}

// ---------------------------------------------------------------- flow R6

/// An offer looking for a driver for one ride (the ride object's `offer`).
class RideOffer {
  const RideOffer({required this.id, this.round = 1, this.status = OfferStatus.open, this.expiresAt});
  final String id;
  final int round;
  final OfferStatus status;
  final DateTime? expiresAt;
}

/// R6.6's "Make it a weekly ride": what regular-ride setup is filled in with.
class MakeItWeekly {
  const MakeItWeekly({required this.pickup, required this.drop, required this.rideType, required this.weekday, required this.pickupTime});
  final Place pickup;
  final Place drop;
  final RideType rideType;

  /// ISO weekday of the ride.
  final int weekday;

  /// Minutes after midnight.
  final int pickupTime;
}

/// R6.1's "Saved and recent places": "Office · {address}", "{place} ·
/// Recent, {day}".
class SavedPlace {
  const SavedPlace({required this.label, required this.place, this.recentAt});

  /// "Home", "Office", "Airport", or the place's own name for a recent one.
  final String label;
  final Place place;

  /// When it was last used, for a recent place; null for a saved one.
  final DateTime? recentAt;

  bool get recent => recentAt != null;
}

/// One row of R6.2 "Choose a ride" (one_time.quote's `ride_types`).
class OneTimeOption {
  const OneTimeOption({
    required this.type,
    required this.fare,
    this.seats = 0,
    this.tripMinutes = 0,
    this.distanceKm = 0,
    this.available = true,
    this.noneNearby = false,
    this.minAway,
  });

  final RideType type;
  final int fare;
  final int seats;
  final int tripMinutes;
  final double distanceKm;

  /// Can be booked: always for later; now, only with a driver nearby.
  final bool available;

  /// Now: no available driver of this type ("None nearby").
  final bool noneNearby;

  /// Now: the nearest available driver's minutes; null later.
  final int? minAway;

  /// "1 rider", "up to 3", "4 seats", "6 seats".
  String get seatsLine => switch (type) {
        RideType.bike => '1 rider',
        RideType.auto => 'up to 3',
        RideType.cabSuv => '6 seats',
        _ => '4 seats',
      };
}

/// one_time.quote: the route and a fare per ride type.
class OneTimeQuote {
  const OneTimeQuote({
    required this.pickup,
    required this.drop,
    this.pickupAt,
    required this.distanceKm,
    required this.tripMinutes,
    required this.rideTypes,
  });

  final Place pickup;
  final Place drop;

  /// Null: now.
  final DateTime? pickupAt;
  final double distanceKm;
  final int tripMinutes;
  /// One row per ride type, in config order.
  final List<OneTimeOption> rideTypes;

  bool get later => pickupAt != null;

  OneTimeOption? option(RideType t) => rideTypes.where((o) => o.type == t).firstOrNull;
}

/// Later one-time rides: 1 hour to 7 days ahead, in 5-minute steps.
const oneTimeMinAhead = Duration(hours: 1);
const oneTimeMaxAhead = Duration(days: 7);

/// Why [pickupAt] can't be booked at [now] (the backend's 422 `bad_time`), or null.
String? oneTimeTimeProblem(DateTime pickupAt, DateTime now) {
  if (pickupAt.isBefore(now.add(oneTimeMinAhead))) return 'Book at least 1 hour ahead.';
  if (pickupAt.isAfter(now.add(oneTimeMaxAhead))) return 'Book up to 7 days ahead.';
  if (pickupAt.minute % 5 != 0 || pickupAt.second != 0) return 'Choose a time in 5-minute steps.';
  return null;
}

// ---------------------------------------------------------------- flow R5

/// The ride a rider chose as their last (R5.3), or one they can choose.
class LastRide {
  const LastRide({
    required this.rideId,
    required this.date,
    required this.direction,
    required this.pickupAt,
    required this.pickupTime,
    required this.label,
  });

  final String rideId;

  /// The local date of the ride.
  final DateTime date;
  final RideDirection direction;
  final DateTime pickupAt;

  /// Minutes after midnight, local.
  final int pickupTime;

  /// "Fri 27 Nov, 18:30", as the backend writes it.
  final String label;
}

/// R5.3's "Why are you leaving?" codes and labels, in the backend's order.
const endReasons = <(String, String)>[
  ('changing_job', 'Changing job or office'),
  ('working_from_home', 'Working from home more'),
  ('too_expensive', 'Too expensive'),
  ('unhappy_with_rides', 'Unhappy with the rides'),
  ('something_else', 'Something else'),
];

/// One series on Account (R5.1): the series plus the backend's lines.
class SeriesCard {
  const SeriesCard({
    required this.series,
    required this.chip,
    required this.route,
    required this.days,
    required this.fare,
    required this.paidTo,
    required this.fareLine,
    this.driver,
    this.lastRideLine,
    this.canEnd = false,
    this.canKeep = false,
    this.isPast = false,
  });

  final Series series;

  /// "Active", "Paused until Mon 7 Dec", "Finding your driver", "No driver
  /// yet", "Ends Fri 27 Nov"; past: "Ended 23 Nov".
  final String chip;

  /// "Koramangala ⇄ Whitefield"
  final String route;

  /// "Mon, Wed and Fri"
  final String days;
  final int fare;

  /// A first name, or "your drivers" when weekdays have different drivers.
  final String paidTo;

  /// "Per ride, paid to Ravi"
  final String fareLine;

  /// The driver when every weekday has the same one.
  final Driver? driver;

  /// "Your last ride is Fri 27 Nov, 18:30." while an end is scheduled.
  final String? lastRideLine;
  final bool canEnd;
  final bool canKeep;
  final bool isPast;

  String get id => series.id;
}

/// "{n} rides · ₹{amount} marked paid · {m} not marked" for one month.
class MonthCounts {
  const MonthCounts({
    required this.month,
    this.rides = 0,
    this.completed = 0,
    this.markedPaid = 0,
    this.paidAmount = 0,
    this.notMarked = 0,
    this.notMarkedAmount = 0,
    this.line,
  });

  /// The month's first day.
  final DateTime month;
  final int rides;
  final int completed;
  final int markedPaid;
  final int paidAmount;
  final int notMarked;
  final int notMarkedAmount;

  /// The backend's summary line, if it sent one.
  final String? line;

  String get summaryLine => line ?? '$rides rides · ₹$paidAmount marked paid · $notMarked not marked';
}

/// account.get (R5.1).
class AccountSummary {
  const AccountSummary({
    required this.name,
    required this.phone,
    required this.usualPayment,
    required this.series,
    required this.past,
    required this.month,
  });

  final String? name;
  final String phone;

  /// The newest live series' method (UPI when there is none).
  final PaymentMethod usualPayment;

  /// Every series not ended, newest first.
  final List<SeriesCard> series;

  /// Ended series of the last 30 days, newest first.
  final List<SeriesCard> past;

  /// This month's ride history counts.
  final MonthCounts month;
}

enum HistoryOutcome { completed, skipped, missed, noDriver }

extension HistoryOutcomeInfo on HistoryOutcome {
  String get label => switch (this) {
        HistoryOutcome.completed => 'Completed',
        HistoryOutcome.skipped => 'Skipped',
        HistoryOutcome.missed => 'Missed',
        HistoryOutcome.noDriver => 'No driver',
      };
}

/// One row of ride history (R5.2).
class HistoryRide {
  const HistoryRide({
    required this.id,
    this.seriesId,
    required this.date,
    required this.pickupAt,
    required this.pickupTime,
    required this.direction,
    required this.from,
    required this.to,
    this.driverName,
    required this.outcome,
    required this.fare,
    this.paidMark,
    this.canMarkPaid = false,
    this.markUntil,
    this.isOneTime = false,
  });

  final String id;
  final String? seriesId;
  final DateTime date;
  final DateTime pickupAt;

  /// Minutes after midnight, local.
  final int pickupTime;
  final RideDirection direction;
  final String from;
  final String to;
  final String? driverName;
  final HistoryOutcome outcome;
  final int fare;

  /// The rider's own mark, or null ("Not marked").
  final PaymentMethod? paidMark;

  /// Completed and within 7 days of the ride: the mark can be set or changed.
  final bool canMarkPaid;
  final DateTime? markUntil;
  final bool isOneTime;

  /// "UPI", "Cash", "Not marked", or null for rides with nothing to pay.
  String? get paidLabel => paidMark?.label ?? (outcome == HistoryOutcome.completed ? 'Not marked' : null);
}

/// rides.history: one month of the rider's past rides, newest first.
class HistoryMonth {
  const HistoryMonth({required this.month, required this.months, required this.summary, required this.rides});

  /// The month's first day.
  final DateTime month;

  /// The months history can show: this month and the 5 before, newest first.
  final List<DateTime> months;
  final MonthCounts summary;
  final List<HistoryRide> rides;
}

/// One choice of R5.3's last-ride picker and what it cancels.
class EndChoice {
  const EndChoice({required this.ride, required this.cancels, required this.buttonLabel});

  final LastRide ride;

  /// The rides this choice cancels.
  final List<String> cancels;

  /// "End after Fri 27 Nov"
  final String buttonLabel;

  String get rideId => ride.rideId;
  DateTime get pickupAt => ride.pickupAt;

  /// "Fri 27 Nov, 18:30"
  String get label => ride.label;
  int get cancelCount => cancels.length;
}

/// series.end.preview (R5.3).
class EndPreview {
  const EndPreview({
    required this.series,
    required this.driverName,
    required this.line,
    required this.lastRideChoices,
    required this.nowCancels,
    this.nowButtonLabel = 'End now',
    this.reasons = endReasons,
    this.pauseInstead = 'Only away for a while? Pause instead',
  });

  final Series series;

  /// "Ravi", "Your drivers" or "Your driver".
  final String driverName;

  /// "Choose your last ride. Ravi is told right away."
  final String line;

  /// Every ride that can still be the last one, in pickup order.
  final List<EndChoice> lastRideChoices;

  /// What "End now" cancels.
  final List<String> nowCancels;
  final String nowButtonLabel;
  final List<(String, String)> reasons;
  final String pauseInstead;
}

/// series.end's answer.
class EndResult {
  const EndResult({required this.series, this.endsOn, required this.ended, this.lastRide, this.ridesCancelled = const []});
  final Series series;
  final DateTime? endsOn;

  /// "End now": the series ended at once.
  final bool ended;
  final LastRide? lastRide;
  final List<String> ridesCancelled;
}

/// series.keep's answer ("Keep my commute").
class KeepResult {
  const KeepResult({required this.series, this.ridesRestored = const [], this.ridesOffered = const [], this.ridesPaused = const []});
  final Series series;
  final List<String> ridesRestored;

  /// Rides that no longer fit their driver: looking for another one.
  final List<String> ridesOffered;
  final List<String> ridesPaused;
}

/// How long after a ride its paid mark can be set or changed.
const paidMarkWindow = Duration(days: 7);

/// How long an ended series shows under "Past".
const pastWindow = Duration(days: 30);

/// "{d} {Mon}" without the weekday: "23 Nov".
String _dayMonth(DateTime d) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${months[d.month - 1]}';
}

/// The R5.1 status chip for [s] as the backend words it.
String seriesChipLabel(Series s) {
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  String dayDate(DateTime d) => '${weekdays[d.weekday - 1]} ${_dayMonth(d)}';
  final endedAt = s.endedAt?.toLocal();
  final endsOn = s.endsOn;
  if (s.status == SeriesStatus.ended) return endedAt == null ? 'Ended' : 'Ended ${_dayMonth(endedAt)}';
  if (endsOn != null) return 'Ends ${dayDate(endsOn)}';
  final pause = s.pause;
  return switch (s.status) {
    SeriesStatus.findingDriver => 'Finding your driver',
    SeriesStatus.noDriverFound => 'No driver yet',
    SeriesStatus.paused => pause == null ? 'Paused' : 'Paused until ${dayDate(pause.backOn)}',
    _ => 'Active',
  };
}
