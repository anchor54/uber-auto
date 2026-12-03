/// Domain models of the driver app, shared with its fake backend and tests.
library;


enum PaymentMethod { upi, cash }

extension PaymentMethodInfo on PaymentMethod {
  String get label => switch (this) {
        PaymentMethod.upi => 'UPI',
        PaymentMethod.cash => 'Cash',
      };
}

enum RideDirection { outbound, returnLeg }

/// What an offer covers: a whole new series, one weekday of an active
/// series ("Wednesdays only"), or one ride on one date.
enum OfferKind { series, slot, ride }

/// `closing`: the window has passed but the sweep hasn't closed it yet.
enum OfferStatus { open, closing, closed }

/// "auto" -> "auto", "cab_sedan" -> "sedan": the ride type in sentences.
String vehicleNoun(String vehicleType) => switch (vehicleType) {
      'bike' => 'bike',
      'auto' => 'auto',
      'cab_hatchback' => 'hatchback',
      'cab_sedan' => 'sedan',
      'cab_suv' => 'SUV',
      _ => vehicleType.replaceAll('_', ' '),
    };

/// "Auto", "Cab · Sedan": the ride type as a label.
String vehicleLabel(String vehicleType) => switch (vehicleType) {
      'bike' => 'Bike',
      'auto' => 'Auto',
      'cab_hatchback' => 'Cab · Hatchback',
      'cab_sedan' => 'Cab · Sedan',
      'cab_suv' => 'Cab · SUV',
      _ => vehicleType,
    };

/// "ac" -> "AC on".
String preferenceLabel(String key) => switch (key) {
      'ac' || 'ac_on' => 'AC on',
      'quiet' => 'Quiet ride',
      'woman_driver' => 'Woman driver',
      _ => key,
    };

class DriverProfile {
  const DriverProfile({required this.phone, this.name, this.vehicleType, this.driverExists = true});
  final String phone;
  final String? name;

  /// e.g. "auto"; null when the backend didn't say.
  final String? vehicleType;

  /// False after the code for a new number: the driver signs up (D1.1)
  /// before anything else (auth.verify `driver_exists`).
  final bool driverExists;

  String? get firstName {
    final n = name?.trim();
    if (n == null || n.isEmpty) return null;
    return n.split(' ').first;
  }
}

class OfferPlace {
  const OfferPlace({required this.label, required this.lat, required this.lng});
  final String label;
  final double lat;
  final double lng;
}

class OfferRider {
  const OfferRider({required this.firstName, required this.name, required this.rating});

  /// "Priya"
  final String firstName;

  /// "Priya S."
  final String name;
  final double rating;

  String get initials {
    final parts = name.replaceAll('.', '').split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }
}

/// One weekday and direction of the requested rides.
class OfferSlot {
  const OfferSlot({
    required this.weekday,
    required this.direction,
    required this.pickupTime,
    this.estimatedDropTime,
    this.arriveByTime,
  });

  /// ISO weekday, 1 = Monday … 7 = Sunday.
  final int weekday;
  final RideDirection direction;

  /// Minutes after midnight.
  final int pickupTime;
  final int? estimatedDropTime;
  final int? arriveByTime;
}

/// A request offered to this driver (offers.list, offer.get).
class Offer {
  const Offer({
    required this.id,
    required this.kind,
    this.seriesId,
    required this.round,
    required this.status,
    this.outcome,
    required this.openedAt,
    required this.expiresAt,
    required this.secondsLeft,
    required this.fetchedAt,
    required this.canRespond,
    required this.interested,
    this.interestedAt,
    this.dismissed = false,
    this.result,
    required this.rider,
    required this.vehicleType,
    this.preferences = const [],
    required this.pickup,
    required this.drop,
    required this.startDate,
    required this.distanceKm,
    required this.travelMinutes,
    required this.farePerRide,
    required this.ridesPerMonth,
    required this.farePerMonth,
    required this.usualPayment,
    required this.slots,
    this.rideId,
    this.slotId,
    this.pickupAt,
    this.reason,
    this.oneTime = false,
    this.bookedForLater = false,
    this.windowSeconds,
    this.radiusKm,
    this.tripMinutes,
    this.pickupKm,
    this.pickupMinutes,
    this.keepAll = false,
  });

  final String id;
  final OfferKind kind;

  /// D6: a one-time ride's offer (`one_time`), not a cover.
  final bool oneTime;

  /// D6: booked for later (`booked_for = 'later'`): a card on Requests with
  /// a 5-minute window. Now: the 30-second full-screen request.
  final bool bookedForLater;

  /// The round's window: 30 (now) or 300 (later) seconds.
  final int? windowSeconds;
  final double? radiusKm;

  /// D6.1: the trip's minutes; the driver's distance and minutes to the pickup (now).
  final int? tripMinutes;
  final double? pickupKm;
  final int? pickupMinutes;

  /// "You keep all of it": no commission.
  final bool keepAll;

  /// A now one-time request: rings full screen (D6.1).
  bool get ringsNow => oneTime && !bookedForLater;
  final String? seriesId;
  final int round;
  final OfferStatus status;

  /// `assigned`, `no_fit` or `cancelled` once closed.
  final String? outcome;
  final DateTime openedAt;
  final DateTime expiresAt;

  /// Seconds left in the window when this was read, by the server's clock.
  final int secondsLeft;

  /// When this was read, by the app's clock: with [secondsLeft], the
  /// countdown doesn't depend on the phone's clock matching the server's.
  final DateTime fetchedAt;
  final bool canRespond;
  final bool interested;
  final DateTime? interestedAt;
  final bool dismissed;

  /// `picked`, `not_picked`, `clashed`, `withdrew` or `ineligible` once decided.
  final String? result;
  final OfferRider rider;
  final String vehicleType;
  final List<String> preferences;
  final OfferPlace pickup;
  final OfferPlace drop;
  final DateTime startDate;
  final double distanceKm;
  final int travelMinutes;
  final int farePerRide;
  final int ridesPerMonth;
  final int farePerMonth;
  final PaymentMethod usualPayment;
  final List<OfferSlot> slots;

  /// One-ride offers (D4.4): the ride offered and its pickup.
  final String? rideId;

  /// Slot offers: the weekday's slot.
  final String? slotId;
  final DateTime? pickupAt;

  /// Why a one-ride offer is open (`leave`, `gave_up`, `no_on_my_way`,
  /// `rider_change`, `no_slot_driver`, …), when the backend says.
  final String? reason;

  /// Rounds 2 and 3 of an offer: "Still open".
  bool get stillOpen => round > 1;

  /// D4.4's "Why it's open" line.
  String get whyOpen => switch (reason) {
        'leave' => "${rider.firstName}'s regular driver is off that day.",
        'no_slot_driver' || 'slot_released' || 'day_off_change' => '${rider.firstName} has no regular driver on this day.',
        _ => "${rider.firstName}'s regular driver can't make this ride.",
      };

  /// When the window closes, on the app's clock.
  DateTime get closesAt => fetchedAt.add(Duration(seconds: secondsLeft));

  /// Whether the driver can still say they're interested at [now].
  bool openAt(DateTime now) => canRespond && now.isBefore(closesAt);

  List<OfferSlot> get outbound => [for (final s in slots) if (s.direction == RideDirection.outbound) s]
    ..sort((a, b) => a.weekday.compareTo(b.weekday));

  List<OfferSlot> get returns => [for (final s in slots) if (s.direction == RideDirection.returnLeg) s]
    ..sort((a, b) => a.weekday.compareTo(b.weekday));

  Set<int> get weekdays => {for (final s in outbound) s.weekday};

  Offer copyWith({bool? interested, bool? canRespond, OfferStatus? status, String? result}) => Offer(
        id: id,
        kind: kind,
        seriesId: seriesId,
        round: round,
        status: status ?? this.status,
        outcome: outcome,
        openedAt: openedAt,
        expiresAt: expiresAt,
        secondsLeft: secondsLeft,
        fetchedAt: fetchedAt,
        canRespond: canRespond ?? this.canRespond,
        interested: interested ?? this.interested,
        interestedAt: interestedAt,
        dismissed: dismissed,
        result: result ?? this.result,
        rider: rider,
        vehicleType: vehicleType,
        preferences: preferences,
        pickup: pickup,
        drop: drop,
        startDate: startDate,
        distanceKm: distanceKm,
        travelMinutes: travelMinutes,
        farePerRide: farePerRide,
        ridesPerMonth: ridesPerMonth,
        farePerMonth: farePerMonth,
        usualPayment: usualPayment,
        slots: slots,
        rideId: rideId,
        slotId: slotId,
        pickupAt: pickupAt,
        reason: reason,
        oneTime: oneTime,
        bookedForLater: bookedForLater,
        windowSeconds: windowSeconds,
        radiusKm: radiusKm,
        tripMinutes: tripMinutes,
        pickupKm: pickupKm,
        pickupMinutes: pickupMinutes,
        keepAll: keepAll,
      );
}

/// A result line on D2.1 for a request the driver was interested in, kept 24 hours.
class OfferResult {
  const OfferResult({required this.offerId, this.seriesId, required this.result, required this.message, this.closedAt});
  final String offerId;
  final String? seriesId;

  /// `picked`, `went_to_another_driver` or `rider_withdrew`.
  final String result;
  final String message;
  final DateTime? closedAt;
}

class OfferList {
  const OfferList({required this.offers, required this.results});

  /// Open offers, newest first.
  final List<Offer> offers;
  final List<OfferResult> results;
}

/// One of the driver's rides (rides.week).
class WeekRide {
  const WeekRide({
    required this.id,
    this.seriesId,
    required this.date,
    required this.weekday,
    required this.direction,
    required this.pickupTime,
    this.dropTime,
    required this.riderName,
    required this.fare,
    required this.isNew,
    this.status = 'assigned',
    this.pickupLabel = '',
    this.dropLabel = '',
    this.isCover = false,
  });

  final String id;
  final String? seriesId;
  final DateTime date;
  final int weekday;
  final RideDirection direction;

  /// Minutes after midnight, local.
  final int pickupTime;

  /// Estimated drop-off, minutes after midnight, when known.
  final int? dropTime;
  final String riderName;
  final int fare;

  /// Created in the last 24 hours: a new rider's rides after a win.
  final bool isNew;
  final String status;
  final String pickupLabel;
  final String dropLabel;

  /// D4.5: a ride this driver covers for another (one date only).
  final bool isCover;

  String get riderFirstName => riderName.split(' ').first;
}

class DriverWeek {
  const DriverWeek({required this.weekStart, required this.weekEnd, required this.rides});
  final DateTime weekStart;
  final DateTime weekEnd;
  final List<WeekRide> rides;
}

// ---------------------------------------------------------------------------
// D3: the daily ride (backend/API.md, "The daily ride").
// ---------------------------------------------------------------------------

/// A ride's status as the backend stores it. There is no confirmed state;
/// "I've arrived" and "Start ride" are timestamps on an `on_the_way` ride.
enum RideStatus { assigned, needsDriver, onTheWay, completed, riderNoShow, failed, skipped, cancelled }

/// Where the ride is for the driver, from the status and the timestamps.
enum RunPhase { upcoming, toPickup, atPickup, toDrop, completed, noShow, handedOver, failed, skipped, cancelled }

extension RunPhaseInfo on RunPhase {
  /// On my way tapped and not finished: the ride screens are live.
  bool get isLive => this == RunPhase.toPickup || this == RunPhase.atPickup || this == RunPhase.toDrop;

  bool get isOver => !isLive && this != RunPhase.upcoming;
}

/// How the driver says the fare was paid (D3.6).
enum PaymentMark { upi, cash, notPaid }

extension PaymentMarkWire on PaymentMark {
  String get wire => switch (this) {
        PaymentMark.upi => 'upi',
        PaymentMark.cash => 'cash',
        PaymentMark.notPaid => 'not_paid',
      };

  String get label => switch (this) {
        PaymentMark.upi => 'Received by UPI',
        PaymentMark.cash => 'Received in cash',
        PaymentMark.notPaid => 'Not paid yet',
      };
}

/// D3.6's flags about the rider, with the backend's keys.
const riderFlags = <(String, String)>[
  ('all_good', 'All good'),
  ('kept_me_waiting', 'Kept me waiting'),
  ('pickup_unclear', 'Pickup point unclear'),
];

/// D3.5's reasons, with the backend's keys.
const giveUpReasons = <(String, String)>[
  ('vehicle', 'Vehicle problem'),
  ('personal', 'Personal reason'),
  ('other', 'Something else'),
];

class RideRider {
  const RideRider({required this.id, required this.name, this.phone});
  final String id;
  final String name;
  final String? phone;

  String get firstName => name.split(' ').first;

  String get initials {
    final parts = name.replaceAll('.', '').split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }
}

/// One ride of the driver's run (the backend's ride object).
class DriverRide {
  const DriverRide({
    required this.id,
    this.seriesId,
    required this.date,
    required this.direction,
    required this.status,
    required this.pickupAt,
    this.dropAt,
    required this.fare,
    this.usualPayment = PaymentMethod.upi,
    this.vehicleType = 'auto',
    this.travelMinutes = 0,
    this.distanceKm = 0,
    required this.pickup,
    required this.drop,
    required this.rider,
    this.onTheWayAt,
    this.arrivedAt,
    this.pickedUpAt,
    this.completedAt,
    this.noShowAt,
    this.lateNoticeAt,
    this.onMyWayOpensAt,
    this.noShowOpensAt,
    this.driverPaidMark,
    this.riderPaidMark,
    this.driverFlags = const [],
    this.giveUpReason,
    this.isNew = false,
    this.isCover = false,
    this.isOneTime = false,
    this.bookedForLater = false,
  });

  final String id;
  final String? seriesId;

  /// D6: a one-time ride (`kind = 'one_time'`): no series; the rider pays
  /// the driver directly, no commission.
  final bool isOneTime;
  final bool bookedForLater;

  /// The local date of the pickup.
  final DateTime date;
  final RideDirection direction;
  final RideStatus status;
  final DateTime pickupAt;
  final DateTime? dropAt;
  final int fare;
  final PaymentMethod usualPayment;
  final String vehicleType;
  final int travelMinutes;
  final double distanceKm;
  final OfferPlace pickup;
  final OfferPlace drop;
  final RideRider rider;
  final DateTime? onTheWayAt;
  final DateTime? arrivedAt;
  final DateTime? pickedUpAt;
  final DateTime? completedAt;
  final DateTime? noShowAt;

  /// The rider said "I'm running late".
  final DateTime? lateNoticeAt;

  /// On my way opens 60 minutes before pickup.
  final DateTime? onMyWayOpensAt;

  /// "Rider not here?" opens 10 minutes after the later of arrival and pickup.
  final DateTime? noShowOpensAt;
  final PaymentMark? driverPaidMark;
  final PaymentMethod? riderPaidMark;
  final List<String> driverFlags;
  final String? giveUpReason;
  final bool isNew;

  /// D4.5: this driver covers the ride for the rider's regular driver.
  final bool isCover;

  bool get riderRunningLate => lateNoticeAt != null;

  String get riderFirstName => rider.firstName;
  String get pickupLabel => pickup.label;
  String get dropLabel => drop.label;

  /// When On my way can be tapped (60 minutes before pickup).
  DateTime get opensAt => onMyWayOpensAt ?? pickupAt.subtract(const Duration(minutes: 60));

  /// When "Rider not here?" and Mark no-show open.
  DateTime get waitEndsAt {
    final given = noShowOpensAt;
    if (given != null) return given;
    final arrived = arrivedAt;
    final from = arrived != null && arrived.isAfter(pickupAt) ? arrived : pickupAt;
    return from.add(const Duration(minutes: 10));
  }

  /// The later of arrival and pickup: where the 10-minute wait starts.
  DateTime get waitFrom => waitEndsAt.subtract(const Duration(minutes: 10));

  DateTime get estimatedDropAt => dropAt ?? pickupAt.add(Duration(minutes: travelMinutes));

  RunPhase get phase => switch (status) {
        RideStatus.assigned => RunPhase.upcoming,
        RideStatus.onTheWay => pickedUpAt != null
            ? RunPhase.toDrop
            : (arrivedAt != null ? RunPhase.atPickup : RunPhase.toPickup),
        RideStatus.completed => RunPhase.completed,
        RideStatus.riderNoShow => RunPhase.noShow,
        RideStatus.needsDriver => RunPhase.handedOver,
        RideStatus.failed => RunPhase.failed,
        RideStatus.skipped => RunPhase.skipped,
        RideStatus.cancelled => RunPhase.cancelled,
      };

  DriverRide copyWith({
    RideStatus? status,
    DateTime? pickupAt,
    DateTime? dropAt,
    DateTime? date,
    DateTime? onTheWayAt,
    DateTime? arrivedAt,
    DateTime? pickedUpAt,
    DateTime? completedAt,
    DateTime? noShowAt,
    DateTime? lateNoticeAt,
    DateTime? onMyWayOpensAt,
    DateTime? noShowOpensAt,
    PaymentMark? driverPaidMark,
    PaymentMethod? riderPaidMark,
    List<String>? driverFlags,
    String? giveUpReason,
    bool clearNoShowOpensAt = false,
  }) =>
      DriverRide(
        id: id,
        seriesId: seriesId,
        date: date ?? this.date,
        direction: direction,
        status: status ?? this.status,
        pickupAt: pickupAt ?? this.pickupAt,
        dropAt: dropAt ?? this.dropAt,
        fare: fare,
        usualPayment: usualPayment,
        vehicleType: vehicleType,
        travelMinutes: travelMinutes,
        distanceKm: distanceKm,
        pickup: pickup,
        drop: drop,
        rider: rider,
        onTheWayAt: onTheWayAt ?? this.onTheWayAt,
        arrivedAt: arrivedAt ?? this.arrivedAt,
        pickedUpAt: pickedUpAt ?? this.pickedUpAt,
        completedAt: completedAt ?? this.completedAt,
        noShowAt: noShowAt ?? this.noShowAt,
        lateNoticeAt: lateNoticeAt ?? this.lateNoticeAt,
        onMyWayOpensAt: onMyWayOpensAt ?? this.onMyWayOpensAt,
        noShowOpensAt: clearNoShowOpensAt ? null : (noShowOpensAt ?? this.noShowOpensAt),
        driverPaidMark: driverPaidMark ?? this.driverPaidMark,
        riderPaidMark: riderPaidMark ?? this.riderPaidMark,
        driverFlags: driverFlags ?? this.driverFlags,
        giveUpReason: giveUpReason ?? this.giveUpReason,
        isNew: isNew,
        isCover: isCover,
        isOneTime: isOneTime,
        bookedForLater: bookedForLater,
      );
}

/// rides.schedule (D3.1 Today): the driver's rides from [from] for [days].
class DriverRun {
  const DriverRun({
    required this.from,
    required this.to,
    required this.days,
    this.planPaidTill,
    required this.rideCount,
    required this.regularRiders,
    required this.rides,
    this.oneTime,
  });

  /// D6.0: the one-time switch (`one_time`), when the backend sends it.
  final OneTimeStatus? oneTime;

  final DateTime from;
  final DateTime to;
  final int days;
  final DateTime? planPaidTill;
  final int rideCount;
  final int regularRiders;

  /// In pickup order. A ride handed to another driver isn't here.
  final List<DriverRide> rides;
}

/// A position from the phone's location (D3: sent every 10 s on the way).
class LocationFix {
  const LocationFix({required this.lat, required this.lng, this.accuracy});
  final double lat;
  final double lng;

  /// Metres.
  final double? accuracy;
}

class ApiException implements Exception {
  const ApiException(this.code, this.message, {this.state});
  final String code;
  final String message;

  /// The object as it is now (e.g. the [Offer] after a 409 offer_closed).
  final Object? state;

  @override
  String toString() => 'ApiException($code): $message';
}

// ---------------------------------------------------------------------------
// D1: driver registration, verification and subscription (backend/API.md,
// "Driver sign-up and verification (D1)").
// ---------------------------------------------------------------------------

/// drivers.status.
enum DriverStatus { signingUp, submitted, changesNeeded, approved, live, paused, rejected }

extension DriverStatusWire on DriverStatus {
  /// "signing_up", "changes_needed", …
  String get wire => switch (this) {
        DriverStatus.signingUp => 'signing_up',
        DriverStatus.changesNeeded => 'changes_needed',
        _ => name,
      };
}

DriverStatus driverStatusFrom(Object? s) => switch (s) {
        'submitted' => DriverStatus.submitted,
        'changes_needed' => DriverStatus.changesNeeded,
        'approved' => DriverStatus.approved,
        'live' => DriverStatus.live,
        'paused' => DriverStatus.paused,
        'rejected' => DriverStatus.rejected,
        _ => DriverStatus.signingUp,
      };

/// An item's review state. `missing`: not added yet.
enum ItemState { missing, uploaded, verified, rejected }

ItemState itemStateFrom(Object? s) => switch (s) {
      'uploaded' => ItemState.uploaded,
      'verified' => ItemState.verified,
      'rejected' => ItemState.rejected,
      _ => ItemState.missing,
    };

/// The eleven item kinds: seven documents (UPI included), the vehicle and
/// its three photos.
abstract final class ItemKind {
  static const profilePhoto = 'profile_photo';
  static const idProof = 'id_proof';
  static const licence = 'licence';
  static const rc = 'rc';
  static const insurance = 'insurance';
  static const permit = 'permit';
  static const upi = 'upi';
  static const vehicle = 'vehicle';
  static const vehicleFront = 'vehicle_front';
  static const vehicleBack = 'vehicle_back';
  static const vehicleInterior = 'vehicle_interior';

  /// Not an item, but submit lists it as missing until it is chosen.
  static const dayOff = 'day_off';

  /// The seven rows of D1.2, in order.
  static const documents = [profilePhoto, idProof, licence, rc, insurance, permit, upi];

  /// The three photo tiles of D1.3.
  static const vehiclePhotos = [vehicleFront, vehicleBack, vehicleInterior];

  /// Everything D1.3 covers.
  static const vehicleItems = [vehicle, vehicleFront, vehicleBack, vehicleInterior];

  static const all = [...documents, ...vehicleItems];

  /// Items that are a file (everything but the UPI ID and vehicle details).
  static bool isFile(String kind) => kind != upi && kind != vehicle;

  static String label(String kind) => switch (kind) {
        profilePhoto => 'Profile photo',
        idProof => 'ID proof',
        licence => 'Driving licence',
        rc => 'Vehicle RC',
        insurance => 'Insurance',
        permit => 'Permit',
        upi => 'UPI ID',
        vehicle => 'Vehicle details',
        vehicleFront => 'Vehicle front photo',
        vehicleBack => 'Vehicle back photo',
        vehicleInterior => 'Vehicle interior photo',
        dayOff => 'Day off',
        _ => kind,
      };
}

/// One of the driver's items (driver.get `items`).
class DriverItem {
  const DriverItem({
    required this.kind,
    String? label,
    this.state = ItemState.missing,
    this.rejectReason,
    this.value,
    this.storagePath,
    this.uploadedAt,
  }) : label = label ?? '';

  final String kind;
  final String label;
  final ItemState state;
  final String? rejectReason;

  /// The UPI ID, for the `upi` item.
  final String? value;
  final String? storagePath;
  final DateTime? uploadedAt;

  String get displayLabel => label.isEmpty ? ItemKind.label(kind) : label;
}

/// The driver's vehicle (driver.set_vehicle, driver.get `vehicle`).
class VehicleDetails {
  const VehicleDetails({
    required this.type,
    this.cabClass,
    this.makeModel = '',
    this.year,
    this.plate = '',
    this.colour = '',
    this.ac = false,
    this.cngOrElectric = false,
    this.reviewState = ItemState.missing,
    this.rejectReason,
  });

  /// `bike`, `auto` or `cab`.
  final String type;

  /// `hatchback`, `sedan` or `suv` for cabs, else null.
  final String? cabClass;
  final String makeModel;
  final int? year;
  final String plate;
  final String colour;
  final bool ac;
  final bool cngOrElectric;
  final ItemState reviewState;
  final String? rejectReason;

  /// The ride type the driver gets offers for: "auto", "cab_sedan".
  String get rideType => type == 'cab' && cabClass != null ? 'cab_$cabClass' : type;
}

/// The one plan for a vehicle type.
class DriverPlan {
  const DriverPlan({required this.vehicleType, this.cabClass, required this.label, required this.monthlyPrice});
  final String vehicleType;
  final String? cabClass;

  /// "Auto plan", "Sedan plan".
  final String label;

  /// Rupees a month.
  final int monthlyPrice;

  String get rideType => vehicleType == 'cab' && cabClass != null && cabClass!.isNotEmpty ? 'cab_$cabClass' : vehicleType;
}

enum PaymentStatus { claimed, confirmed, rejected }

PaymentStatus paymentStatusFrom(Object? s) => switch (s) {
      'confirmed' => PaymentStatus.confirmed,
      'rejected' => PaymentStatus.rejected,
      _ => PaymentStatus.claimed,
    };

/// A subscription payment the driver says they made ("I've paid").
class SubscriptionPayment {
  const SubscriptionPayment({
    required this.id,
    required this.periodStart,
    required this.periodEnd,
    required this.amount,
    required this.reference,
    required this.status,
    this.claimedAt,
    this.reviewedAt,
    this.rejectReason,
  });

  final String id;
  final DateTime periodStart;
  final DateTime periodEnd;
  final int amount;
  final String reference;
  final PaymentStatus status;
  final DateTime? claimedAt;
  final DateTime? reviewedAt;
  final String? rejectReason;
}

/// The driver as driver.get returns it.
class Driver {
  const Driver({
    required this.id,
    required this.name,
    required this.phone,
    required this.city,
    required this.status,
    this.rejectReason,
    required this.reference,
    this.upiId,
    this.dayOff,
    this.dayOffSet = false,
    this.subscriptionUntil,
    this.eligible = false,
    required this.items,
    this.missing = const [],
    this.vehicle,
    this.plan,
    this.latestPayment,
  });

  final String id;
  final String name;
  final String phone;

  /// City code, e.g. "blr".
  final String city;
  final DriverStatus status;

  /// Why the application was rejected (status `rejected`).
  final String? rejectReason;

  /// "DRV-20417": the reference to put on payments.
  final String reference;
  final String? upiId;

  /// ISO weekday of the weekly day off; null with [dayOffSet] for "No fixed day off".
  final int? dayOff;
  final bool dayOffSet;
  final DateTime? subscriptionUntil;

  /// Receives offers now (live with an active plan).
  final bool eligible;

  /// All eleven items.
  final List<DriverItem> items;

  /// What submit would refuse on (absent or rejected), as kinds.
  final List<String> missing;
  final VehicleDetails? vehicle;
  final DriverPlan? plan;
  final SubscriptionPayment? latestPayment;

  DriverItem item(String kind) =>
      items.firstWhere((i) => i.kind == kind, orElse: () => DriverItem(kind: kind, label: ItemKind.label(kind)));

  /// The seven rows of D1.2.
  List<DriverItem> get documents => [for (final k in ItemKind.documents) item(k)];

  int get documentsAdded => documents.where((i) => i.state != ItemState.missing).length;

  int get documentsVerified => documents.where((i) => i.state == ItemState.verified).length;

  List<DriverItem> get rejectedItems => [for (final i in items) if (i.state == ItemState.rejected) i];

  /// "auto", "cab_sedan"; null before the vehicle is set.
  String? get rideType => vehicle?.rideType ?? plan?.rideType;

  /// Whether the driver may change [kind] now: anything while signing up;
  /// in changes_needed only the rejected items (and ones replaced since).
  bool canEdit(String kind) => switch (status) {
        DriverStatus.signingUp => true,
        DriverStatus.changesNeeded => item(kind).state != ItemState.verified,
        _ => false,
      };

  /// Confirmed payment in the last 24 hours: the "You're live" banner shows.
  bool wentLiveRecently(DateTime now) {
    final p = latestPayment;
    if (status != DriverStatus.live || p == null || p.status != PaymentStatus.confirmed) return false;
    final at = p.reviewedAt ?? p.claimedAt;
    return at != null && now.difference(at) < const Duration(hours: 24);
  }

  DriverProfile get profile => DriverProfile(phone: phone, name: name.isEmpty ? null : name, vehicleType: rideType);
}

/// plans.get: the plan and what to pay now.
class PlanQuote {
  PlanQuote({
    required this.plan,
    required this.amountDue,
    required this.periodStart,
    required this.periodEnd,
    required this.daysLeft,
    required this.daysInMonth,
    required this.reference,
    required this.payeeUpi,
    required this.status,
    this.latestPayment,
    RenewalState? state,
    int? price,
    this.subscriptionUntil,
    this.dueDate,
    this.graceEnd,
    this.holdUntil,
    this.latestClaim,
    this.renewal,
  })  : state = state ?? renewal?.state ?? (latestPayment?.status == PaymentStatus.claimed ? RenewalState.claimed : RenewalState.due),
        price = price ?? plan.monthlyPrice;

  // D5 (subscription.get): for a live or paused driver the period is the
  // whole month after [subscriptionUntil] and [amountDue] the full price.

  /// paid, due, claimed or paused. Before going live: due or claimed.
  final RenewalState state;

  /// The monthly price (what a renewal costs).
  final int price;

  /// Paid through this day (a month's end); null before going live.
  final DateTime? subscriptionUntil;

  /// The 1st of the month owed next; null before going live.
  final DateTime? dueDate;

  /// The last day to pay (the 4th, 11:59 PM).
  final DateTime? graceEnd;

  /// While paused: the last day riders are held.
  final DateTime? holdUntil;

  /// The newest claim (any status), or null.
  final SubscriptionPayment? latestClaim;

  /// The plan card's details (null before going live).
  final Renewal? renewal;

  bool get isPaused => state == RenewalState.paused;

  final DriverPlan plan;
  int get monthlyPrice => plan.monthlyPrice;

  /// "Auto plan".
  String get label => plan.label;

  /// `bike`, `auto` or `cab`.
  String get vehicleType => plan.vehicleType;

  /// Monthly price × days left (today included) ÷ days in the month, rounded up.
  final int amountDue;
  final DateTime periodStart;
  final DateTime periodEnd;
  final int daysLeft;
  final int daysInMonth;
  final String reference;

  /// Where to pay: "commuteride@icici".
  final String payeeUpi;
  final DriverStatus status;
  final SubscriptionPayment? latestPayment;
}

/// subscription.get's answer (D5): [PlanQuote] with the renewal fields.
typedef Plan = PlanQuote;

// ---------------------------------------------------------------------------
// D5: subscription renewal (backend/API.md, "Subscription renewal (D5)").
// ---------------------------------------------------------------------------

/// The plan card's state: paid, due (from 3 days before the 1st until paid),
/// claimed (a claim waits for the admin) or paused.
enum RenewalState { paid, due, claimed, paused }

typedef PlanState = RenewalState;

RenewalState renewalStateFrom(Object? s) => switch (s) {
      'paid' => RenewalState.paid,
      'claimed' => RenewalState.claimed,
      'paused' => RenewalState.paused,
      _ => RenewalState.due,
    };

/// One row of D5.3's "Your riders": a regular rider of the paused driver and
/// how many of their rides in the hold are covered.
class PausedRider {
  const PausedRider({required this.riderId, required this.name, String? firstName, this.rides = 0, this.covered = 0, String? coverLine})
      : firstName = firstName ?? '',
        coverLine = coverLine ?? '$covered of $rides rides covered';

  final String riderId;
  final String name;
  final String firstName;
  final int rides;
  final int covered;

  /// "2 of 4 rides covered".
  final String coverLine;
}

typedef RenewalRider = PausedRider;

/// subscription.get `renewal`: the month owed next and how things stand.
class Renewal {
  const Renewal({
    required this.state,
    required this.month,
    required this.monthStart,
    required this.dueDate,
    required this.graceEnd,
    required this.payByLabel,
    this.daysLeftToPay,
    required this.label,
    this.chip,
    this.paidTill,
    this.pausedAt,
    this.pausedSince,
    this.holdUntil,
    this.holdPassed = false,
    this.riders = const [],
    this.latestClaim,
    this.claimOpen = false,
    this.canClaim = false,
    this.warning,
  });

  final RenewalState state;

  /// "December": the month paid for next.
  final String month;
  final DateTime monthStart;
  final DateTime dueDate;

  /// The last day to pay (the 4th).
  final DateTime graceEnd;

  /// "Fri 4 Dec, 11:59 PM".
  final String payByLabel;

  /// Whole days to the grace end while due (0: "Due today").
  final int? daysLeftToPay;

  /// "December fee due · 3 days left", "Paid till 30 Nov · next fee due
  /// 1 Dec", "Checking your payment · paid on 2 Dec", "Paused since 5 Dec".
  final String label;

  /// "Due · 3 days left", "Due today", "Paused since 5 Dec"; else null.
  final String? chip;
  final DateTime? paidTill;
  final DateTime? pausedAt;
  final DateTime? pausedSince;
  final DateTime? holdUntil;

  /// The hold is over: the riders have been offered to other drivers.
  final bool holdPassed;
  final List<PausedRider> riders;
  final SubscriptionPayment? latestClaim;

  /// A claim waits for the admin.
  final bool claimOpen;

  /// "I've paid" may be tapped now.
  final bool canClaim;

  /// D5.2's or D5.3's warning line.
  final String? warning;
}

/// A completed ride not marked paid (Earnings, "Not paid yet").
class UnpaidRide {
  const UnpaidRide({
    required this.rideId,
    required this.date,
    required this.pickupTime,
    required this.riderId,
    required this.riderName,
    required this.fare,
    this.driverPaidMark,
  });

  final String rideId;
  final DateTime date;

  /// Minutes after midnight.
  final int pickupTime;
  final String riderId;
  final String riderName;
  final int fare;

  /// `notPaid` when marked so; null when unmarked.
  final PaymentMark? driverPaidMark;

  /// Same as [driverPaidMark].
  PaymentMark? get mark => driverPaidMark;
}

/// One "Regular riders" row on Earnings.
class EarningsRider {
  const EarningsRider({
    required this.riderId,
    required this.name,
    required this.initials,
    this.seriesId,
    required this.days,
    required this.ways,
    required this.since,
    required this.fare,
    String? line,
  }) : line = line ?? '$days · $ways · since $since';

  final String riderId;
  final String name;
  final String initials;
  final String? seriesId;

  /// "Mon, Wed, Fri".
  final String days;

  /// "one way" or "both ways".
  final String ways;

  /// "Nov".
  final String since;

  /// Per ride.
  final int fare;

  /// "Mon, Wed, Fri · one way · since Nov".
  final String line;
}

/// earnings.month (D5.1): the month's completed rides by the driver's own
/// payment marks (unmarked counts as not paid), and the regular riders.
class Earnings {
  const Earnings({
    required this.month,
    required this.monthName,
    required this.upi,
    required this.cash,
    this.upiCount = 0,
    this.cashCount = 0,
    this.commission = 0,
    required this.notPaid,
    required this.notPaidCount,
    this.rides = 0,
    this.unpaidRides = const [],
    this.regularRiders = const [],
  });

  /// The first day of the month.
  final DateTime month;

  /// "December".
  final String monthName;
  int get total => upi + cash;
  final int upi;
  final int cash;
  final int upiCount;
  final int cashCount;

  /// Always 0.
  final int commission;
  final int notPaid;
  final int notPaidCount;

  /// Completed rides in the month.
  final int rides;
  final List<UnpaidRide> unpaidRides;
  final List<EarningsRider> regularRiders;
}

/// driver.upload_url: where to PUT a file.
class UploadTarget {
  const UploadTarget({
    required this.kind,
    required this.uploadUrl,
    this.method = 'PUT',
    required this.storagePath,
    required this.contentType,
    this.maxBytes = maxUploadBytes,
    required this.expiresAt,
  });

  final String kind;
  final String uploadUrl;
  final String method;
  final String storagePath;
  final String contentType;
  final int maxBytes;
  final DateTime expiresAt;
}

/// Files are JPEG or PNG, at most 5 MB.
const maxUploadBytes = 5 * 1024 * 1024;

/// City codes and names drivers can sign up in (app_config `driver_cities`).
const driverCities = [('blr', 'Bengaluru')];

String cityName(String code) {
  for (final (c, n) in driverCities) {
    if (c == code) return n;
  }
  return code;
}

// ---------------------------------------------------------------------------
// D4: time off, regular days and covers (backend/API.md, "Driver can't make
// it and time off").
// ---------------------------------------------------------------------------

/// "Suresh Murthy" -> "Suresh M." (a single name stays as it is).
String nameAndInitial(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.length < 2) return parts.isEmpty ? '' : parts.first;
  final last = parts.last.replaceAll('.', '');
  return last.isEmpty ? parts.first : '${parts.first} ${last.substring(0, 1).toUpperCase()}.';
}

/// Where a ride handed to covers stands (leave.list `cover_status`).
enum CoverStatus { finding, covered, noCover, skipped }

CoverStatus coverStatusFrom(Object? s) => switch (s) {
      'covered' => CoverStatus.covered,
      'no_cover' => CoverStatus.noCover,
      'skipped' => CoverStatus.skipped,
      _ => CoverStatus.finding,
    };

/// The driver covering one of this driver's rides.
class LeaveCover {
  const LeaveCover({required this.id, required this.name, this.vehicleType = '', this.vehicleNumber = ''});
  final String id;
  final String name;
  final String vehicleType;
  final String vehicleNumber;

  String get firstName => name.split(' ').first;
}

/// One ride of a leave (leave.preview and leave.list): who it is for and
/// who covers it.
class LeaveRide {
  const LeaveRide({
    required this.rideId,
    this.seriesId,
    required this.date,
    required this.direction,
    required this.pickupTime,
    this.pickupAt,
    required this.riderId,
    required this.riderName,
    this.status = RideStatus.assigned,
    this.coverStatus = CoverStatus.finding,
    this.coverLabel = '',
    this.cover,
    this.offerId,
  });

  final String rideId;
  final String? seriesId;
  final DateTime date;
  final RideDirection direction;

  /// Minutes after midnight, local.
  final int pickupTime;
  final DateTime? pickupAt;
  final String riderId;
  final String riderName;
  final RideStatus status;
  final CoverStatus coverStatus;

  /// The backend's words for the status: "Finding cover", "Suresh M. · auto",
  /// "No cover found".
  final String coverLabel;
  final LeaveCover? cover;
  final String? offerId;

  String get riderFirstName => riderName.split(' ').first;

  /// D4.2's status: "Finding cover", "{cover} · {vehicle}", "No cover found".
  String get statusLabel {
    switch (coverStatus) {
      case CoverStatus.finding:
        return 'Finding cover';
      case CoverStatus.noCover:
        return 'No cover found';
      case CoverStatus.skipped:
        return 'Skipped by the rider';
      case CoverStatus.covered:
        final c = cover;
        if (c == null) return coverLabel.isEmpty ? 'Covered' : coverLabel;
        final vehicle = c.vehicleType.isEmpty ? '' : ' · ${vehicleNoun(c.vehicleType)}';
        return '${nameAndInitial(c.name)}$vehicle';
    }
  }
}

/// A leave's rides for one rider: "Priya · 2 rides · 8:30 AM".
class LeaveRider {
  const LeaveRider({
    required this.riderId,
    required this.name,
    required this.rideCount,
    required this.times,
    required this.rides,
  });

  final String riderId;
  final String name;
  final int rideCount;

  /// Pickup times, minutes after midnight, in order.
  final List<int> times;
  final List<LeaveRide> rides;

  String get firstName => name.split(' ').first;
}

/// leave.preview (D4.1): the rides that would go to covers, by rider.
class LeavePreview {
  const LeavePreview({
    required this.from,
    required this.to,
    required this.days,
    required this.rideCount,
    this.message = '',
    required this.rides,
    required this.riders,
  });

  final DateTime from;
  final DateTime to;
  final int days;
  final int rideCount;

  /// "2 rides need a cover".
  final String message;
  final List<LeaveRide> rides;
  final List<LeaveRider> riders;
}

enum LeaveStatus { scheduled, running, ended, cancelled }

LeaveStatus leaveStatusFrom(Object? s) => switch (s) {
      'running' => LeaveStatus.running,
      'ended' => LeaveStatus.ended,
      'cancelled' => LeaveStatus.cancelled,
      _ => LeaveStatus.scheduled,
    };

/// A leave (leave.add, leave.list): its dates and each ride's cover status.
class DriverLeave {
  const DriverLeave({
    required this.id,
    required this.from,
    required this.to,
    required this.days,
    required this.backOn,
    this.status = LeaveStatus.scheduled,
    this.createdAt,
    this.changedAt,
    this.cancelledAt,
    required this.rideCount,
    required this.rides,
    required this.riders,
  });

  final String id;
  final DateTime from;

  /// The last day off.
  final DateTime to;
  final int days;

  /// The day after [to]: the riders come back to the driver.
  final DateTime backOn;
  final LeaveStatus status;
  final DateTime? createdAt;
  final DateTime? changedAt;
  final DateTime? cancelledAt;
  final int rideCount;
  final List<LeaveRide> rides;
  final List<LeaveRider> riders;

  /// Some ride still waits for a cover.
  bool get finding => rides.any((r) => r.coverStatus == CoverStatus.finding);
}

/// leave.change: the leave, and what happened to the rides given back.
class LeaveChange {
  const LeaveChange({
    this.leave,
    this.ridesReturned = const [],
    this.ridesCovered = const [],
    this.ridesStillOpen = const [],
  });

  /// The leave as it is now (null if the backend didn't send it).
  final DriverLeave? leave;

  /// Back with this driver.
  final List<String> ridesReturned;

  /// Already covered: they stay with the cover.
  final List<String> ridesCovered;

  /// Still waiting for a cover (they didn't fit this driver's day).
  final List<String> ridesStillOpen;
}

/// One weekday and direction this driver drives a rider (regular_days.get).
class RegularSlot {
  const RegularSlot({
    required this.slotId,
    required this.seriesId,
    required this.weekday,
    required this.direction,
    required this.pickupTime,
    required this.riderId,
    required this.riderName,
    required this.pickup,
    required this.drop,
  });

  final String slotId;
  final String seriesId;

  /// ISO weekday.
  final int weekday;
  final RideDirection direction;

  /// Minutes after midnight, local.
  final int pickupTime;
  final String riderId;
  final String riderName;
  final OfferPlace pickup;
  final OfferPlace drop;

  String get riderFirstName => riderName.split(' ').first;
}

/// A rider this driver drives regularly, with their weekdays.
class RegularRider {
  const RegularRider({
    required this.riderId,
    required this.name,
    required this.seriesId,
    required this.pickup,
    required this.drop,
    required this.slots,
  });

  final String riderId;
  final String name;
  final String seriesId;
  final OfferPlace pickup;
  final OfferPlace drop;

  /// In weekday order, outbound before return.
  final List<RegularSlot> slots;

  String get firstName => name.split(' ').first;
}

/// regular_days.get (D4.3): the weekly day off and the riders by weekday.
class RegularDays {
  const RegularDays({this.dayOff, required this.riders});

  /// ISO weekday; null: no fixed day off.
  final int? dayOff;
  final List<RegularRider> riders;

  List<RegularSlot> get slots => [for (final r in riders) ...r.slots];
}

/// slot.release.preview: the slot and the rides that go to other drivers.
class SlotReleasePreview {
  const SlotReleasePreview({required this.slotId, required this.slot, required this.rides, this.message = ''});
  final String slotId;
  final RegularSlot slot;
  final List<DriverRide> rides;
  final String message;
}

/// slot.release: the slot is without a driver and a slot offer runs.
class SlotRelease {
  const SlotRelease({required this.slotId, this.offerId, this.rides = const []});
  final String slotId;
  final String? offerId;

  /// The rides handed over (now `needs_driver`).
  final List<DriverRide> rides;
}

/// day_off.preview: the slots a new day off would release.
class DayOffPreview {
  const DayOffPreview({this.dayOff, required this.slots, this.message = ''});
  final int? dayOff;
  final List<RegularSlot> slots;
  final String message;
}

/// day_off.change: the new day off and the slots released.
class DayOffChange {
  const DayOffChange({this.dayOff, this.slotsReleased = const [], this.offerIds = const []});
  final int? dayOff;
  final List<String> slotsReleased;
  final List<String> offerIds;
}

// ---------------------------------------------------------------------------
// D6: one-time rides (backend/API.md, "One-time rides").
// ---------------------------------------------------------------------------

/// The next regular ride today, as the one-time switch sees it.
class NextRegularRide {
  const NextRegularRide({
    this.rideId,
    required this.pickupAt,
    required this.rider,
    this.from = '',
    this.to = '',
    this.distanceKm,
  });

  final String? rideId;
  final DateTime pickupAt;

  /// The rider's first name.
  final String rider;
  final String from;
  final String to;

  /// The driver's distance to its pickup, when the backend knows it.
  final double? distanceKm;
}

/// Today's one-time rides: how many completed, and what was received.
class OneTimeToday {
  const OneTimeToday({this.count = 0, this.received = 0, this.fares = 0});
  final int count;

  /// Rupees marked received (UPI or cash).
  final int received;

  /// Rupees of every completed one-time ride's fare.
  final int fares;
}

/// one_time.switch: "Take one-time rides" and when requests stop.
class OneTimeStatus {
  const OneTimeStatus({
    this.enabled = true,
    required this.open,
    this.onAt,
    this.requestsStopAt,
    this.nextRegular,
    this.today = const OneTimeToday(),
    this.commission = 0,
    this.locationAt,
  });

  /// The feature is on for this driver.
  final bool enabled;

  /// The switch is on.
  final bool open;
  final DateTime? onAt;

  /// No request is sent that wouldn't finish before this (next regular
  /// pickup − travel − 10 − 10 minutes); null with no regular ride left today.
  final DateTime? requestsStopAt;
  final NextRegularRide? nextRegular;
  final OneTimeToday today;
  final int commission;
  final DateTime? locationAt;
}
