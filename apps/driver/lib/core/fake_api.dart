import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'api.dart';
import 'models.dart';
import 'renewal_rules.dart';
import 'schedule.dart';

/// In-memory backend used in demo mode and in every test, on the injected
/// clock (tests move the clock instead of waiting).
///
/// The demo story, for Ravi Kumar (auto), as in the backend's spec seed:
/// * The OTP is always [demoOtp]; any 10-digit number signs in as Ravi.
/// * With [seed], two offers are open from the clock's now: Priya's regular
///   ride (Koramangala → Whitefield, Mon/Wed/Fri 08:30 from next Monday, no
///   return, a [seriesWindow] window) and a one-ride offer (Kavya, tomorrow
///   09:00, a [rideWindow] window).
/// * When a window passes, the demo pick runs: if Ravi was interested he is
///   picked, the offer's rides join his week (14 days ahead, flagged new),
///   and a "picked" result shows. An offer he wasn't interested in just
///   leaves the list.
/// * Marking or withdrawing after the window: 409 `offer_closed`.
/// * Test hooks: [goesToAnotherDriver], [riderWithdraws], [closeWindows].
///
/// D3 (the daily ride):
/// * With `seedRun`, Ravi already drives Ankit Rao on weekdays at 09:50
///   (HSR Layout → Embassy Tech Village): rides from today for 14 days;
///   today's, if its pickup has passed, is already completed. Winning an
///   offer adds its rides to the run too. [addRunRide] adds any ride.
/// * The ride actions follow the backend's rules and error codes (On my way
///   from 60 minutes before pickup, no-show 10 minutes after the later of
///   arrival and pickup, End ride only after Start ride, payment marks until
///   midnight, Can't do this ride while assigned and before pickup). There
///   is no PIN step. Every 409 carries the ride in its state.
/// * Hooks play the rider and the sweeper: [riderRunningLate],
///   [riderPaid], [rideReassigned]. A ride still `assigned` at pickup − 15
///   minutes is handed over by the fake's own On my way check. [locations]
///   records every position sent; [gaveUp] every Can't do this ride.
///
/// D1 (sign-up and verification):
/// * [demoPhone] is Ravi, already live. Any other 10-digit number is a new
///   driver: the code signs in with `driverExists` false, and
///   [driverSignup] creates the driver (`signing_up`, reference DRV-20417
///   for the first one). [riderPhone] belongs to a rider: 409
///   `phone_in_use_as_rider`.
/// * Uploads, UPI, vehicle, day off and submit follow the backend's rules
///   (locking, `incomplete`, `plate_in_use` against Ravi's KA 05 AB 1234…).
/// * The admin is played by hooks on the signed-in driver: [adminApprove],
///   [adminRequestChanges], [adminReject], [adminConfirmPayment],
///   [adminRejectPayment]. Each sends a push on [pushes], as the backend
///   would. [failNextUploads] makes uploads fail.
/// * With [autoReviewAfter] (demo mode), a submitted driver is approved
///   and a claimed payment confirmed that long after, by a timer and also
///   whenever the driver is read after that time. Null in tests: nothing
///   happens unless a test calls a hook.
class FakeDriverApi implements DriverApi {
  FakeDriverApi({
    this.latency = Duration.zero,
    DateTime Function()? now,
    bool seed = true,
    this.seriesWindow = const Duration(minutes: 15),
    this.rideWindow = const Duration(minutes: 5),
    this.autoReviewAfter,
    bool seedRun = false,
    this.demoFirstRideIn,
    this.autoCoverAfter,
    this.demoOneTimeRequestAfter,
  }) : _now = now ?? DateTime.now {
    _seedRavi();
    if (seed) _seed();
    if (seedRun || demoFirstRideIn != null) _seedRun(withPriya: seedRun);
  }

  /// Demo mode: today's first ride (Ankit's) is this long from now, so On my
  /// way can be tapped at once. Null: no such ride.
  final Duration? demoFirstRideIn;

  /// Demo mode (D4): a ride handed to covers is covered by [demoCoverName]
  /// this long after its offer opened. Null (tests): only [coverTaken] and
  /// [noCoverFound] decide.
  final Duration? autoCoverAfter;

  static const demoOtp = '123456';
  static const demoPhone = '9000000201';
  static const demoName = 'Ravi Kumar';
  static const demoVehicleType = 'auto';

  /// A rider's number (Priya): signing up with it is 409 phone_in_use_as_rider.
  static const riderPhone = '9000000101';

  /// Where drivers pay the subscription.
  static const payeeUpi = 'commuteride@icici';

  /// Demo mode: how long the pretend admin takes to approve and to confirm a
  /// payment. Null: only the admin hooks change anything.
  final Duration? autoReviewAfter;

  final Duration latency;
  final Duration seriesWindow;
  final Duration rideWindow;
  final DateTime Function() _now;

  DriverProfile? _profile;
  final List<_FakeOffer> _offers = [];
  final List<WeekRide> _rides = [];
  final List<String> pushTokens = [];

  /// Shared by every instance, so offer ids never repeat across fresh
  /// backends (a test that remembers ids it used would otherwise loop).
  static int _ids = 0;

  Future<void> _wait() => latency == Duration.zero ? Future<void>.value() : Future<void>.delayed(latency);

  void _seed() {
    final now = _now();
    final today = dateOnly(now);
    // Next week's Monday, as in the spec seed (Thu 19 Nov → Mon 23 Nov).
    final start = weekStart(addDays(today, 7));
    addSeriesOffer(
      rider: const OfferRider(firstName: 'Priya', name: 'Priya S.', rating: 4.8),
      pickup: const OfferPlace(label: 'Koramangala', lat: 12.9352, lng: 77.6245),
      drop: const OfferPlace(label: 'Whitefield', lat: 12.9698, lng: 77.7178),
      weekdays: const {1, 3, 5},
      pickupTime: 8 * 60 + 30,
      travelMinutes: 51,
      distanceKm: 15.1,
      fare: 197,
      startDate: start,
    );
    final tomorrow = addDays(today, 1);
    _offers.add(_FakeOffer(
      id: 'of_ride_${++_ids}',
      kind: OfferKind.ride,
      seriesId: 'sr_kavya',
      openedAt: now,
      expiresAt: now.add(rideWindow),
      rider: const OfferRider(firstName: 'Kavya', name: 'Kavya N.', rating: 4.7),
      pickup: const OfferPlace(label: 'Indiranagar', lat: 12.9784, lng: 77.6408),
      drop: const OfferPlace(label: 'Manyata Tech Park', lat: 13.0475, lng: 77.6203),
      startDate: tomorrow,
      distanceKm: 11.2,
      travelMinutes: 38,
      fare: 155,
      ridesPerMonth: 1,
      payment: PaymentMethod.cash,
      slots: [OfferSlot(weekday: tomorrow.weekday, direction: RideDirection.outbound, pickupTime: 9 * 60, estimatedDropTime: 9 * 60 + 38)],
      rideId: 'ride_kavya_${dateKeyOf(tomorrow)}',
      reason: 'leave',
    ));
  }

  /// Opens a one-ride offer (D4.4) to this driver now: [rider]'s ride on
  /// [date] at [pickupTime] (minutes after midnight), for [reason] (`leave`,
  /// `gave_up`, `no_slot_driver`, …).
  Offer addRideOffer({
    OfferRider rider = const OfferRider(firstName: 'Kavya', name: 'Kavya N.', rating: 4.7),
    OfferPlace pickup = const OfferPlace(label: 'Indiranagar', lat: 12.9784, lng: 77.6408),
    OfferPlace drop = const OfferPlace(label: 'Manyata Tech Park', lat: 13.0475, lng: 77.6203),
    DateTime? date,
    int pickupTime = 9 * 60,
    int round = 1,
    int travelMinutes = 38,
    double distanceKm = 11.2,
    int fare = 155,
    PaymentMethod payment = PaymentMethod.cash,
    String reason = 'leave',
  }) {
    final now = _now();
    final day = dateOnly(date ?? addDays(now, 1));
    final id = ++_ids;
    final o = _FakeOffer(
      id: 'of_ride_$id',
      kind: OfferKind.ride,
      seriesId: 'sr_${rider.firstName.toLowerCase()}_$id',
      openedAt: now,
      expiresAt: now.add(rideWindow),
      rider: rider,
      pickup: pickup,
      drop: drop,
      startDate: day,
      distanceKm: distanceKm,
      travelMinutes: travelMinutes,
      fare: fare,
      ridesPerMonth: 1,
      payment: payment,
      slots: [OfferSlot(weekday: day.weekday, direction: RideDirection.outbound, pickupTime: pickupTime, estimatedDropTime: pickupTime + travelMinutes)],
      rideId: 'ride_cover_${id}_${dateKeyOf(day)}',
      reason: reason,
    )..round = round;
    _offers.add(o);
    return _view(o, now);
  }

  /// Nobody fitted: the next round of [offerId] opens now ("Still open"),
  /// for another window.
  void openNextRound(String offerId) {
    final o = _find(offerId);
    if (o.closedAt != null) return;
    o.round++;
    o.expiresAt = _now().add(o.kind == OfferKind.ride ? rideWindow : seriesWindow);
  }

  /// Opens a new series offer to this driver now (demo and tests).
  Offer addSeriesOffer({
    required OfferRider rider,
    required OfferPlace pickup,
    required OfferPlace drop,
    required Set<int> weekdays,
    required int pickupTime,
    int? returnTime,
    required int travelMinutes,
    required double distanceKm,
    required int fare,
    required DateTime startDate,
    PaymentMethod payment = PaymentMethod.upi,
  }) {
    final now = _now();
    final days = weekdays.toList()..sort();
    final slots = [
      for (final d in days) OfferSlot(weekday: d, direction: RideDirection.outbound, pickupTime: pickupTime, estimatedDropTime: pickupTime + travelMinutes),
      if (returnTime != null)
        for (final d in days)
          OfferSlot(weekday: d, direction: RideDirection.returnLeg, pickupTime: returnTime, estimatedDropTime: returnTime + travelMinutes),
    ];
    final o = _FakeOffer(
      id: 'of_${++_ids}',
      kind: OfferKind.series,
      seriesId: 'sr_$_ids',
      openedAt: now,
      expiresAt: now.add(seriesWindow),
      rider: rider,
      pickup: pickup,
      drop: drop,
      startDate: startDate,
      distanceKm: distanceKm,
      travelMinutes: travelMinutes,
      fare: fare,
      ridesPerMonth: (slots.length * 30 / 7).round(),
      payment: payment,
      slots: slots,
    );
    _offers.add(o);
    return _view(o, now);
  }

  @override
  Future<DriverProfile?> restoreSession() async => _profile;

  @override
  Future<void> sendOtp(String phone) async {
    await _wait();
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(phone)) {
      throw const ApiException('invalid_phone', 'Enter a 10-digit mobile number starting with 6, 7, 8 or 9');
    }
  }

  @override
  Future<DriverProfile> verifyOtp(String phone, String code) async {
    await _wait();
    if (code != demoOtp) {
      throw const ApiException('invalid_code', "That code isn't right. Check the SMS and try again.");
    }
    _phone = phone;
    final d = _drivers[phone];
    return _profile = DriverProfile(
      phone: phone,
      name: d?.name,
      vehicleType: d?.vehicle?.rideType,
      driverExists: d != null,
    );
  }

  /// Demo mode (D6): a one-time request rings this long after the switch is
  /// turned on. Null (tests): only [addOneTimeRequest] sends one.
  final Duration? demoOneTimeRequestAfter;

  /// Runs the sweep: closes windows that have passed and makes the demo pick.
  void _catchUp() {
    final now = _now();
    for (final o in _offers) {
      if (o.closedAt != null || o.expiresAt.isAfter(now)) continue;
      _close(o, o.expiresAt, o.interested ? 'picked' : null);
    }
  }

  void _close(_FakeOffer o, DateTime at, String? result, {String outcome = 'assigned'}) {
    o.closedAt = at;
    o.outcome = outcome;
    o.result = result;
    if (result == 'picked') _win(o);
  }

  /// The won offer's rides, 14 days ahead from now, flagged new.
  void _win(_FakeOffer o) {
    if (o.oneTime) {
      _winOneTime(o);
      return;
    }
    final now = _now();
    final last = addDays(dateOnly(now), 14);
    var day = o.startDate.isAfter(dateOnly(now)) ? o.startDate : addDays(dateOnly(now), 1);
    while (!day.isAfter(last)) {
      for (final s in o.slots) {
        if (s.weekday != day.weekday) continue;
        _rides.add(WeekRide(
          id: 'ride_${o.id}_${dateKeyOf(day)}_${s.direction.name}',
          seriesId: o.seriesId,
          date: day,
          weekday: day.weekday,
          direction: s.direction,
          pickupTime: s.pickupTime,
          dropTime: s.estimatedDropTime,
          riderName: o.riderFullName,
          fare: o.fare,
          isNew: true,
          pickupLabel: s.direction == RideDirection.outbound ? o.pickup.label : o.drop.label,
          dropLabel: s.direction == RideDirection.outbound ? o.drop.label : o.pickup.label,
          isCover: o.kind == OfferKind.ride,
        ));
      }
      if (o.kind == OfferKind.ride) break;
      day = addDays(day, 1);
    }
    o.wonAt = now;
    _runFromOffer(o);
    if (o.kind != OfferKind.ride) _slotsFromOffer(o);
  }

  static String dateKeyOf(DateTime d) =>
      '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';

  /// The pick gives [offerId] to another driver now.
  void goesToAnotherDriver(String offerId) {
    final o = _find(offerId);
    if (o.closedAt != null) return;
    _close(o, _now(), o.interested ? 'not_picked' : null);
  }

  /// The rider cancels the request now.
  void riderWithdraws(String offerId) {
    final o = _find(offerId);
    if (o.closedAt != null) return;
    _close(o, _now(), null, outcome: 'cancelled');
  }

  /// Closes every open window now, as if it had passed: the demo pick runs.
  void closeWindows() {
    final now = _now();
    for (final o in _offers) {
      if (o.closedAt == null) _close(o, now, o.interested ? 'picked' : null);
    }
  }

  _FakeOffer _find(String id) {
    for (final o in _offers) {
      if (o.id == id) return o;
    }
    throw const ApiException('not_found', 'No such offer');
  }

  Offer _view(_FakeOffer o, DateTime now) {
    final open = o.closedAt == null && now.isBefore(o.expiresAt);
    final left = open ? o.expiresAt.difference(now).inSeconds : 0;
    return Offer(
      id: o.id,
      kind: o.kind,
      seriesId: o.oneTime ? null : o.seriesId,
      round: o.round,
      status: o.closedAt != null ? OfferStatus.closed : (open ? OfferStatus.open : OfferStatus.closing),
      outcome: o.outcome,
      openedAt: o.openedAt,
      expiresAt: o.expiresAt,
      secondsLeft: left,
      fetchedAt: now,
      canRespond: open,
      interested: o.interested,
      interestedAt: o.interestedAt,
      dismissed: o.dismissed,
      result: o.result,
      rider: o.rider,
      vehicleType: _current?.vehicle?.rideType ?? demoVehicleType,
      pickup: o.pickup,
      drop: o.drop,
      startDate: o.startDate,
      distanceKm: o.distanceKm,
      travelMinutes: o.travelMinutes,
      farePerRide: o.fare,
      ridesPerMonth: o.ridesPerMonth,
      farePerMonth: o.ridesPerMonth * o.fare,
      usualPayment: o.payment,
      slots: o.slots,
      rideId: o.rideId,
      pickupAt: o.kind == OfferKind.ride && o.slots.isNotEmpty
          ? DateTime(o.startDate.year, o.startDate.month, o.startDate.day, o.slots.first.pickupTime ~/ 60, o.slots.first.pickupTime % 60)
          : null,
      reason: o.reason,
      oneTime: o.oneTime,
      bookedForLater: o.later,
      windowSeconds: o.oneTime ? o.expiresAt.difference(o.openedAt).inSeconds : null,
      radiusKm: o.oneTime && !o.later ? 5 : null,
      tripMinutes: o.oneTime ? o.travelMinutes : null,
      pickupKm: o.pickupKm,
      pickupMinutes: o.pickupMinutes,
      keepAll: o.oneTime,
    );
  }

  @override
  Future<OfferList> offers() async {
    await _wait();
    _catchUpReview();
    _catchUpRenewal();
    final d = _current;
    if (d != null && !_eligible(d)) {
      throw ApiException(
        'not_eligible',
        d.status == DriverStatus.live ? "Requests show while you're live with an active plan." : 'Requests show once you are live.',
        state: _driverView(d),
      );
    }
    _catchUp();
    final now = _now();
    final open = [for (final o in _offers) if (o.closedAt == null && !o.dismissed) o]
      ..sort((a, b) => b.openedAt.compareTo(a.openedAt));
    final results = <OfferResult>[];
    for (final o in _offers.reversed) {
      final closed = o.closedAt;
      if (closed == null || !o.interested || now.difference(closed) >= const Duration(hours: 24)) continue;
      final (result, message) = switch ((o.outcome, o.result)) {
        ('cancelled', _) => ('rider_withdrew', 'The rider withdrew this request'),
        (_, 'picked') => ('picked', 'You got it.'),
        _ when o.oneTime => ('went_to_another_driver', 'This one went to another driver.'),
        _ => ('went_to_another_driver', 'Went to another driver'),
      };
      results.add(OfferResult(offerId: o.id, seriesId: o.seriesId, result: result, message: message, closedAt: closed));
    }
    return OfferList(offers: [for (final o in open) _view(o, now)], results: results);
  }

  @override
  Future<Offer> offer(String id) async {
    await _wait();
    _catchUp();
    return _view(_find(id), _now());
  }

  void _respond(String id, void Function(_FakeOffer o) change) {
    _catchUp();
    final o = _find(id);
    final now = _now();
    if (o.closedAt != null || !now.isBefore(o.expiresAt)) {
      throw ApiException('offer_closed', 'This request has closed.', state: _view(o, now));
    }
    change(o);
  }

  @override
  Future<void> markInterested(String id) async {
    await _wait();
    _respond(id, (o) {
      if (o.interested) return;
      o.interested = true;
      o.interestedAt = _now();
    });
  }

  @override
  Future<void> withdrawInterest(String id) async {
    await _wait();
    _respond(id, (o) {
      o.interested = false;
      o.interestedAt = null;
    });
  }

  @override
  Future<void> dismissOffer(String id) async {
    await _wait();
    _catchUp();
    final o = _find(id);
    o.dismissed = true;
    if (o.closedAt == null) {
      o.interested = false;
      o.interestedAt = null;
    }
  }

  @override
  Future<DriverWeek> week({DateTime? start}) async {
    await _wait();
    _catchUp();
    final now = _now();
    final from = dateOnly(start ?? weekStart(now));
    final to = addDays(from, 6);
    final rides = [
      for (final r in _rides)
        if (!r.date.isBefore(from) && !r.date.isAfter(to) && !_handedOver.contains(r.id))
          WeekRide(
            id: r.id,
            seriesId: r.seriesId,
            date: r.date,
            weekday: r.weekday,
            direction: r.direction,
            pickupTime: r.pickupTime,
            dropTime: r.dropTime,
            riderName: r.riderName,
            fare: r.fare,
            isNew: _isNew(r, now),
            pickupLabel: r.pickupLabel,
            dropLabel: r.dropLabel,
            isCover: r.isCover,
          ),
    ]..sort((a, b) => a.date != b.date ? a.date.compareTo(b.date) : a.pickupTime.compareTo(b.pickupTime));
    return DriverWeek(weekStart: from, weekEnd: to, rides: rides);
  }

  bool _isNew(WeekRide r, DateTime now) {
    if (r.isCover) return false;
    for (final o in _offers) {
      if (o.seriesId == r.seriesId && o.wonAt != null) return now.difference(o.wonAt!) < const Duration(hours: 24);
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // D1: sign-up, documents, vehicle, day off, review, plan, payment.
  // ---------------------------------------------------------------------------

  /// Drivers by phone.
  final Map<String, _FakeDriver> _drivers = {};

  /// The signed-in number.
  String? _phone;
  _FakeDriver? _lastCreated;
  int _references = 20417;
  final _pushes = StreamController<String>.broadcast();

  /// How many of the next uploads fail ("Upload failed. Try again.").
  int failNextUploads = 0;

  /// Kinds uploaded, in order (tests).
  final List<String> uploadedKinds = [];

  _FakeDriver? get _current => _phone == null ? null : _drivers[_phone];

  /// The driver the admin hooks act on: the signed-in one, else the newest.
  _FakeDriver get _target {
    final d = _current ?? _lastCreated;
    if (d == null) throw StateError('No driver to review: sign in or sign up first');
    return d;
  }

  void _seedRavi() {
    final now = _now();
    final ravi = _FakeDriver(id: 'drv_ravi', phone: demoPhone, name: demoName, city: 'blr', reference: 'DRV-10003')
      ..status = DriverStatus.live
      ..upiId = 'ravi@okaxis'
      ..dayOff = 7
      ..dayOffSet = true
      ..subscriptionUntil = DateTime(now.year, now.month + 2, 0)
      ..vehicle = const VehicleDetails(
        type: demoVehicleType,
        makeModel: 'Bajaj RE',
        year: 2021,
        plate: 'KA 05 AB 1234',
        colour: 'Green',
        cngOrElectric: true,
        reviewState: ItemState.verified,
      );
    for (final k in ItemKind.all) {
      ravi.items[k] = _FakeItem()..state = ItemState.verified;
    }
    _drivers[demoPhone] = ravi;
  }

  static const _plans = {
    'bike': ('Bike plan', 799),
    'auto': ('Auto plan', 1199),
    'cab_hatchback': ('Hatchback plan', 1999),
    'cab_sedan': ('Sedan plan', 2299),
    'cab_suv': ('SUV plan', 2799),
  };

  DriverPlan? _planFor(VehicleDetails? v) {
    if (v == null) return null;
    final p = _plans[v.rideType];
    if (p == null) return null;
    return DriverPlan(vehicleType: v.type, cabClass: v.cabClass, label: p.$1, monthlyPrice: p.$2);
  }

  _FakeDriver _signedInDriver() {
    if (_phone == null) throw const ApiException('unauthorized', 'Sign in first');
    final d = _drivers[_phone];
    if (d == null) throw const ApiException('not_registered', 'Sign up as a driver first.');
    return d;
  }

  Driver _driverView(_FakeDriver d) {
    final today = dateOnly(_now());
    final items = <DriverItem>[];
    final missing = <String>[];
    for (final k in ItemKind.all) {
      final i = d.items[k] ?? _FakeItem();
      items.add(DriverItem(
        kind: k,
        label: ItemKind.label(k),
        state: i.state,
        rejectReason: i.reason,
        value: k == ItemKind.upi ? d.upiId : null,
        storagePath: i.path,
        uploadedAt: i.uploadedAt,
      ));
      if (i.state == ItemState.missing || i.state == ItemState.rejected) missing.add(k);
    }
    if (!d.dayOffSet) missing.add(ItemKind.dayOff);
    final v = d.vehicle;
    final vi = d.items[ItemKind.vehicle];
    final until = d.subscriptionUntil;
    return Driver(
      id: d.id,
      name: d.name,
      phone: d.phone,
      city: d.city,
      status: d.status,
      rejectReason: d.rejectReason,
      reference: d.reference,
      upiId: d.upiId,
      dayOff: d.dayOff,
      dayOffSet: d.dayOffSet,
      subscriptionUntil: until,
      eligible: d.status == DriverStatus.live && until != null && !until.isBefore(today),
      items: items,
      missing: missing,
      vehicle: v == null
          ? null
          : VehicleDetails(
              type: v.type,
              cabClass: v.cabClass,
              makeModel: v.makeModel,
              year: v.year,
              plate: v.plate,
              colour: v.colour,
              ac: v.ac,
              cngOrElectric: v.cngOrElectric,
              reviewState: vi?.state ?? ItemState.uploaded,
              rejectReason: vi?.reason,
            ),
      plan: _planFor(v),
      latestPayment: d.payments.isEmpty ? null : d.payments.last,
    );
  }

  DriverItem _itemView(_FakeDriver d, String kind) => _driverView(d).item(kind);

  void _checkEditable(_FakeDriver d, String kind) {
    final editable = switch (d.status) {
      DriverStatus.signingUp => true,
      DriverStatus.changesNeeded => (d.items[kind]?.state ?? ItemState.missing) != ItemState.verified,
      _ => false,
    };
    if (!editable) throw ApiException('locked', "This can't be changed now.", state: _driverView(d));
  }

  void _push(String kind) => _pushes.add(kind);

  @override
  Stream<String> get pushes => _pushes.stream;

  @override
  Future<Driver> driverSignup({required String name, required String city, required bool termsAccepted}) async {
    await _wait();
    final phone = _phone;
    if (phone == null) throw const ApiException('unauthorized', 'Sign in first');
    if (phone == riderPhone) {
      throw const ApiException('phone_in_use_as_rider', 'This number has a rider account. Use another number to drive.');
    }
    if (_drivers.containsKey(phone)) throw const ApiException('already_registered', "You're already registered. Log in instead.");
    final n = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (n.length < 2) throw const ApiException('invalid_name', 'Enter your full name as on your licence.');
    final c = city.trim().toLowerCase();
    if (c != 'blr' && c != 'bengaluru') throw const ApiException('city_not_served', "We don't drive in that city yet.");
    if (!termsAccepted) throw const ApiException('terms_not_accepted', 'Agree to the driver terms to continue.');
    final d = _FakeDriver(id: 'drv_${++_ids}', phone: phone, name: n, city: 'blr', reference: 'DRV-${_references++}');
    _drivers[phone] = d;
    _lastCreated = d;
    _profile = DriverProfile(phone: phone, name: n);
    return _driverView(d);
  }

  @override
  Future<Driver> me() async {
    await _wait();
    _catchUpReview();
    _catchUpRenewal();
    return _driverView(_signedInDriver());
  }

  UploadTarget _uploadTarget(_FakeDriver d, String kind, String contentType) {
    if (!ItemKind.all.contains(kind) || !ItemKind.isFile(kind)) {
      throw ApiException('bad_kind', 'Unknown item: $kind', state: _driverView(d));
    }
    if (contentType != 'image/jpeg' && contentType != 'image/png') {
      throw ApiException('bad_content_type', 'Use a JPEG or PNG photo.', state: _driverView(d));
    }
    _checkEditable(d, kind);
    final path = 'driver-docs/${d.id}/$kind';
    return UploadTarget(
      kind: kind,
      uploadUrl: 'https://storage.demo/$path?op=put',
      storagePath: path,
      contentType: contentType,
      expiresAt: _now().add(const Duration(minutes: 10)),
    );
  }

  @override
  Future<UploadTarget> uploadUrl(String kind, String contentType) async {
    await _wait();
    return _uploadTarget(_signedInDriver(), kind, contentType);
  }

  @override
  Future<DriverItem> uploadDocument(String kind, Uint8List bytes, String contentType) async {
    await _wait();
    final d = _signedInDriver();
    final target = _uploadTarget(d, kind, contentType);
    if (bytes.length > target.maxBytes) {
      throw const ApiException('file_too_large', 'That photo is over 5 MB. Try a smaller one.');
    }
    if (failNextUploads > 0) {
      failNextUploads--;
      throw const ApiException('upload_failed', 'Upload failed. Try again.');
    }
    d.items[kind] = _FakeItem()
      ..state = ItemState.uploaded
      ..path = target.storagePath
      ..uploadedAt = _now()
      ..bytes = bytes;
    uploadedKinds.add(kind);
    return _itemView(d, kind);
  }

  static final _upiPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{1,255}@[a-zA-Z][a-zA-Z0-9]{1,63}$');

  @override
  Future<DriverItem> setUpi(String upiId) async {
    await _wait();
    final d = _signedInDriver();
    _checkEditable(d, ItemKind.upi);
    final v = upiId.trim();
    if (!_upiPattern.hasMatch(v)) throw ApiException('bad_upi', 'Enter a UPI ID like name@bank.', state: _driverView(d));
    d.upiId = v;
    d.items[ItemKind.upi] = _FakeItem()
      ..state = ItemState.uploaded
      ..uploadedAt = _now();
    return _itemView(d, ItemKind.upi);
  }

  static String _plateKey(String plate) => plate.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');

  @override
  Future<VehicleDetails> setVehicle({
    required String type,
    String? cabClass,
    required String makeModel,
    required int year,
    required String plate,
    required String colour,
    required bool ac,
    required bool cngOrElectric,
  }) async {
    await _wait();
    final d = _signedInDriver();
    _checkEditable(d, ItemKind.vehicle);
    final kind = type.startsWith('cab_') ? 'cab' : type;
    final cls = type.startsWith('cab_') ? (cabClass ?? type.substring(4)) : cabClass;
    if (!const {'bike', 'auto', 'cab'}.contains(kind)) {
      throw ApiException('bad_vehicle_type', 'Choose bike, auto or cab.', state: _driverView(d));
    }
    if (kind == 'cab' && !const {'hatchback', 'sedan', 'suv'}.contains(cls)) {
      throw ApiException('bad_cab_class', 'Choose hatchback, sedan or SUV.', state: _driverView(d));
    }
    final normal = plate.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    if (!RegExp(r'^[A-Z0-9][A-Z0-9 -]{3,14}$').hasMatch(normal)) {
      throw ApiException('bad_plate', 'Enter the number plate as on your RC.', state: _driverView(d));
    }
    if (year < 1990 || year > _now().year + 1) {
      throw ApiException('bad_year', 'Enter the year your vehicle was made.', state: _driverView(d));
    }
    for (final other in _drivers.values) {
      final p = other.vehicle?.plate;
      if (other != d && p != null && _plateKey(p) == _plateKey(normal)) {
        throw ApiException('plate_in_use', 'This number plate is already registered. Call support if it is yours.',
            state: _driverView(d));
      }
    }
    d.vehicle = VehicleDetails(
      type: kind,
      cabClass: kind == 'cab' ? cls : null,
      makeModel: makeModel.trim(),
      year: year,
      plate: normal,
      colour: colour.trim(),
      ac: kind == 'cab' && ac,
      cngOrElectric: cngOrElectric,
    );
    d.items[ItemKind.vehicle] = _FakeItem()
      ..state = ItemState.uploaded
      ..uploadedAt = _now();
    return _driverView(d).vehicle!;
  }

  @override
  Future<Driver> setDayOff(int? weekday) async {
    await _wait();
    final d = _signedInDriver();
    if (d.status != DriverStatus.signingUp) throw ApiException('locked', "This can't be changed now.", state: _driverView(d));
    if (weekday != null && (weekday < 1 || weekday > 7)) {
      throw ApiException('bad_weekday', 'Pick a day.', state: _driverView(d));
    }
    d.dayOff = weekday;
    d.dayOffSet = true;
    return _driverView(d);
  }

  @override
  Future<Driver> submitForReview() async {
    await _wait();
    final d = _signedInDriver();
    if (d.status != DriverStatus.signingUp && d.status != DriverStatus.changesNeeded) {
      throw ApiException('wrong_status', "You've already submitted.", state: _driverView(d));
    }
    final view = _driverView(d);
    if (view.missing.isNotEmpty) {
      throw ApiException('incomplete', 'Add these first: ${view.missing.map(ItemKind.label).join(', ')}.', state: view);
    }
    d.status = DriverStatus.submitted;
    d.submittedAt = _now();
    final after = autoReviewAfter;
    if (after != null) {
      Timer(after, () {
        if (d.status == DriverStatus.submitted) _approve(d);
      });
    }
    return _driverView(d);
  }

  /// The period a claim now would pay for: today to the month's end (the
  /// next month for a live driver).
  (DateTime, DateTime) _period(_FakeDriver d) {
    final today = dateOnly(_now());
    if (d.status == DriverStatus.live || d.status == DriverStatus.paused) return renewalPeriod(d.subscriptionUntil, today);
    return (today, DateTime(today.year, today.month + 1, 0));
  }

  PlanQuote _quote(_FakeDriver d) {
    const shown = {DriverStatus.approved, DriverStatus.live, DriverStatus.paused};
    final plan = _planFor(d.vehicle);
    if (!shown.contains(d.status) || plan == null) {
      throw ApiException('not_approved', "Your plan shows once you're approved.", state: _driverView(d));
    }
    final (start, end) = _period(d);
    final daysInMonth = DateTime(start.year, start.month + 1, 0).day;
    final daysLeft = end.day - start.day + 1;
    final renewal = d.status == DriverStatus.live || d.status == DriverStatus.paused ? _renewal(d, plan) : null;
    return PlanQuote(
      plan: plan,
      amountDue: (plan.monthlyPrice * daysLeft + daysInMonth - 1) ~/ daysInMonth,
      periodStart: start,
      periodEnd: end,
      daysLeft: daysLeft,
      daysInMonth: daysInMonth,
      reference: d.reference,
      payeeUpi: payeeUpi,
      status: d.status,
      latestPayment: d.payments.isEmpty ? null : d.payments.last,
      state: renewal?.state,
      price: plan.monthlyPrice,
      subscriptionUntil: renewal == null ? null : d.subscriptionUntil,
      dueDate: renewal?.dueDate,
      graceEnd: renewal?.graceEnd,
      holdUntil: renewal?.holdUntil,
      latestClaim: d.payments.isEmpty ? null : d.payments.last,
      renewal: renewal,
    );
  }

  @override
  Future<Plan> plan() async {
    await _wait();
    _catchUpReview();
    _catchUpRenewal();
    return _quote(_signedInDriver());
  }

  @override
  Future<SubscriptionPayment> claimPayment({DateTime? periodStart}) async {
    await _wait();
    _catchUpReview();
    _catchUpRenewal();
    final d = _signedInDriver();
    if (d.status == DriverStatus.live || d.status == DriverStatus.paused) return _claimRenewal(d, periodStart);
    if (d.status != DriverStatus.approved) {
      throw ApiException('not_approved', 'Claims open once you are approved.', state: _driverView(d));
    }
    final quote = _quote(d);
    final start = periodStart == null ? quote.periodStart : dateOnly(periodStart);
    for (final p in d.payments) {
      if (p.status == PaymentStatus.claimed || (p.status == PaymentStatus.confirmed && sameDay(p.periodStart, start))) {
        throw ApiException('already_claimed', "You've already told us about this payment.", state: p);
      }
    }
    final p = SubscriptionPayment(
      id: 'pay_${++_ids}',
      periodStart: start,
      periodEnd: quote.periodEnd,
      amount: quote.amountDue,
      reference: d.reference,
      status: PaymentStatus.claimed,
      claimedAt: _now(),
    );
    d.payments.add(p);
    final after = autoReviewAfter;
    if (after != null) {
      Timer(after, () {
        if (identical(d.payments.last, p)) _confirm(d);
      });
    }
    return p;
  }

  /// Demo mode: what the pretend admin has done by now.
  void _catchUpReview() {
    final after = autoReviewAfter;
    final d = _current;
    if (after == null || d == null) return;
    final now = _now();
    final submitted = d.submittedAt;
    if (d.status == DriverStatus.submitted && submitted != null && !now.isBefore(submitted.add(after))) _approve(d);
    final last = d.payments.isEmpty ? null : d.payments.last;
    final claimed = last?.claimedAt;
    if (last != null && last.status == PaymentStatus.claimed && claimed != null && !now.isBefore(claimed.add(after))) {
      _confirm(d);
    }
  }

  void _approve(_FakeDriver d) {
    for (final k in ItemKind.all) {
      (d.items[k] ??= _FakeItem())
        ..state = ItemState.verified
        ..reason = null;
    }
    d.status = DriverStatus.approved;
    _push('driver_approved');
  }

  bool _confirm(_FakeDriver d) {
    final i = d.payments.lastIndexWhere((p) => p.status == PaymentStatus.claimed);
    if (i < 0) return false;
    final p = d.payments[i];
    d.payments[i] = SubscriptionPayment(
      id: p.id,
      periodStart: p.periodStart,
      periodEnd: p.periodEnd,
      amount: p.amount,
      reference: p.reference,
      status: PaymentStatus.confirmed,
      claimedAt: p.claimedAt,
      reviewedAt: _now(),
    );
    d.subscriptionUntil = p.periodEnd;
    switch (d.status) {
      case DriverStatus.paused:
        _reactivate(d);
        _push('driver_reactivated');
      case DriverStatus.live:
        // D5: an on-time renewal ("Payment received. You're paid till 31 Dec.").
        _push('driver_payment_confirmed');
      default:
        d.status = DriverStatus.live;
        _push('driver_live');
    }
    return true;
  }

  /// Admin: verifies every item and approves the driver ("You're approved").
  void adminApprove() => _approve(_target);

  /// Admin: rejects [item] (a kind, e.g. `licence`) with [reason] and
  /// verifies everything else that was uploaded: the driver moves to
  /// `changes_needed`. Call again to reject more items.
  void adminRequestChanges(String item, String reason) {
    final d = _target;
    for (final i in d.items.values) {
      if (i.state == ItemState.uploaded) i.state = ItemState.verified;
    }
    (d.items[item] ??= _FakeItem())
      ..state = ItemState.rejected
      ..reason = reason;
    d.status = DriverStatus.changesNeeded;
    _push('driver_changes_needed');
  }

  /// Admin: turns the application down for good.
  void adminReject(String reason) {
    final d = _target;
    d.status = DriverStatus.rejected;
    d.rejectReason = reason;
    _push('driver_rejected');
  }

  /// Admin: confirms the open payment claim; the driver goes live.
  void adminConfirmPayment() {
    if (!_confirm(_target)) throw StateError('No claimed payment to confirm');
  }

  /// Admin: rejects the open payment claim ("We couldn't find your payment").
  void adminRejectPayment(String reason) {
    final d = _target;
    final i = d.payments.lastIndexWhere((p) => p.status == PaymentStatus.claimed);
    if (i < 0) throw StateError('No claimed payment to reject');
    final p = d.payments[i];
    d.payments[i] = SubscriptionPayment(
      id: p.id,
      periodStart: p.periodStart,
      periodEnd: p.periodEnd,
      amount: p.amount,
      reference: p.reference,
      status: PaymentStatus.rejected,
      claimedAt: p.claimedAt,
      reviewedAt: _now(),
      rejectReason: reason,
    );
    _push('driver_payment_rejected');
  }

  // ---------------------------------------------------------------------------
  // D3: the daily ride.
  // ---------------------------------------------------------------------------

  /// Every ride Ravi holds or held, by id.
  final Map<String, DriverRide> _run = {};

  /// Rides that went to another driver (gave up, or the On my way check).
  final Set<String> _handedOver = {};

  /// Every position sent, with its ride id (tests).
  final List<(String, LocationFix)> locations = [];

  /// Reasons given in Can't do this ride, by ride id (tests).
  final Map<String, String?> gaveUp = {};

  static const _ankit = RideRider(id: 'r_ankit', name: 'Ankit Rao', phone: '9000000102');
  static const _hsr = OfferPlace(label: 'HSR Layout', lat: 12.9121, lng: 77.6446);
  static const _etv = OfferPlace(label: 'Embassy Tech Village', lat: 12.9406, lng: 77.6964);

  static const _priya = RideRider(id: 'r_priya', name: 'Priya Sharma', phone: riderPhone);

  void _seedRun({required bool withPriya}) {
    final now = _now();
    final today = dateOnly(now);
    final demo = demoFirstRideIn;
    // Ravi's regular days (D4.3): Priya Mon/Wed/Fri 08:30, Ankit Mon–Fri 09:50.
    if (withPriya) {
      for (final d in const [1, 3, 5]) {
        _slots.add(_FakeSlot(
          id: 'slot_priya_$d',
          seriesId: 'sr_priya',
          weekday: d,
          direction: RideDirection.outbound,
          pickupTime: 8 * 60 + 30,
          rider: _priya,
          pickup: const OfferPlace(label: 'Koramangala', lat: 12.9352, lng: 77.6245),
          drop: const OfferPlace(label: 'Whitefield', lat: 12.9698, lng: 77.7178),
        ));
      }
    }
    for (var d = 1; d <= 5; d++) {
      _slots.add(_FakeSlot(
        id: 'slot_ankit_$d',
        seriesId: 'sr_ankit',
        weekday: d,
        direction: RideDirection.outbound,
        pickupTime: 9 * 60 + 50,
        rider: _ankit,
        pickup: _hsr,
        drop: _etv,
      ));
    }
    for (var i = 0; i <= 14; i++) {
      final day = addDays(today, i);
      if (day.weekday > 5) continue;
      final priyaAt = DateTime(day.year, day.month, day.day, 8, 30);
      if (withPriya && const {1, 3, 5}.contains(day.weekday) && priyaAt.isAfter(now)) {
        addRunRide(
          pickupAt: priyaAt,
          rider: _priya,
          seriesId: 'sr_priya',
          id: 'ride_priya_${dateKeyOf(day)}',
          addToWeek: true,
        );
      }
      if (demo != null && i == 0) continue;
      final pickupAt = DateTime(day.year, day.month, day.day, 9, 50);
      final r = addRunRide(
        pickupAt: pickupAt,
        rider: _ankit,
        pickup: _hsr,
        drop: _etv,
        travelMinutes: 38,
        distanceKm: 11.4,
        fare: 156,
        seriesId: 'sr_ankit',
        id: 'ride_ankit_${dateKeyOf(day)}',
        addToWeek: true,
      );
      if (pickupAt.isBefore(now)) {
        // Already driven this morning.
        final picked = pickupAt.add(const Duration(minutes: 2));
        _run[r.id] = r.copyWith(
          status: RideStatus.completed,
          onTheWayAt: pickupAt.subtract(const Duration(minutes: 20)),
          arrivedAt: pickupAt.subtract(const Duration(minutes: 1)),
          pickedUpAt: picked,
          completedAt: picked.add(const Duration(minutes: 38)),
          driverPaidMark: PaymentMark.upi,
        );
      }
    }
    if (demo != null) {
      final at = now.add(demo);
      // On the next 5 minutes, like a real slot.
      final m = ((at.minute + 4) ~/ 5) * 5;
      final pickupAt = DateTime(at.year, at.month, at.day, at.hour, m);
      addRunRide(
        pickupAt: pickupAt,
        rider: _ankit,
        pickup: _hsr,
        drop: _etv,
        travelMinutes: 38,
        distanceKm: 11.4,
        fare: 156,
        seriesId: 'sr_ankit',
        id: 'ride_ankit_demo',
        addToWeek: true,
      );
    }
  }

  /// A won offer's rides join the run (as on the backend: they're one table).
  void _runFromOffer(_FakeOffer o) {
    final rider = RideRider(
      id: 'r_${o.rider.firstName.toLowerCase()}',
      name: o.riderFullName,
      phone: o.rider.firstName == 'Priya' ? riderPhone : null,
    );
    for (final w in _rides.where((w) => w.seriesId == o.seriesId && !_run.containsKey(w.id))) {
      final out = w.direction == RideDirection.outbound;
      addRunRide(
        id: w.id,
        pickupAt: DateTime(w.date.year, w.date.month, w.date.day, w.pickupTime ~/ 60, w.pickupTime % 60),
        rider: rider,
        pickup: out ? o.pickup : o.drop,
        drop: out ? o.drop : o.pickup,
        travelMinutes: o.travelMinutes,
        distanceKm: o.distanceKm,
        fare: o.fare,
        usualPayment: o.payment,
        direction: w.direction,
        seriesId: o.seriesId,
        isCover: o.kind == OfferKind.ride,
      );
    }
  }

  /// A won series (or slot) offer's weekdays become Ravi's regular slots.
  void _slotsFromOffer(_FakeOffer o) {
    final rider = RideRider(
      id: 'r_${o.rider.firstName.toLowerCase()}',
      name: o.riderFullName,
      phone: o.rider.firstName == 'Priya' ? riderPhone : null,
    );
    for (final x in o.slots) {
      final id = 'slot_${o.id}_${x.weekday}_${x.direction.name}';
      if (_slots.any((s) => s.id == id)) continue;
      _slots.add(_FakeSlot(
        id: id,
        seriesId: o.seriesId,
        weekday: x.weekday,
        direction: x.direction,
        pickupTime: x.pickupTime,
        rider: rider,
        pickup: o.pickup,
        drop: o.drop,
      ));
    }
  }

  /// Adds a ride Ravi holds, `assigned` (tests and the demo). With
  /// [addToWeek] it shows in Your week too.
  DriverRide addRunRide({
    required DateTime pickupAt,
    RideRider rider = const RideRider(id: 'r_priya', name: 'Priya Sharma', phone: riderPhone),
    OfferPlace pickup = const OfferPlace(label: 'Koramangala', lat: 12.9352, lng: 77.6245),
    OfferPlace drop = const OfferPlace(label: 'Whitefield', lat: 12.9698, lng: 77.7178),
    int travelMinutes = 51,
    double distanceKm = 15.1,
    int fare = 197,
    PaymentMethod usualPayment = PaymentMethod.upi,
    RideDirection direction = RideDirection.outbound,
    String? seriesId,
    String? id,
    bool addToWeek = false,
    bool isCover = false,
    bool isOneTime = false,
    bool bookedForLater = false,
  }) {
    final rideId = id ?? 'ride_${++_ids}';
    final day = dateOnly(pickupAt);
    final r = DriverRide(
      id: rideId,
      seriesId: seriesId,
      date: day,
      direction: direction,
      status: RideStatus.assigned,
      pickupAt: pickupAt,
      dropAt: pickupAt.add(Duration(minutes: travelMinutes)),
      fare: fare,
      usualPayment: usualPayment,
      vehicleType: _drivers[demoPhone]?.vehicle?.rideType ?? demoVehicleType,
      travelMinutes: travelMinutes,
      distanceKm: distanceKm,
      pickup: pickup,
      drop: drop,
      rider: rider,
      onMyWayOpensAt: pickupAt.subtract(const Duration(minutes: 60)),
      isCover: isCover,
      isOneTime: isOneTime,
      bookedForLater: bookedForLater,
    );
    _run[rideId] = r;
    if (addToWeek) {
      final p = pickupAt.hour * 60 + pickupAt.minute;
      _rides.add(WeekRide(
        id: rideId,
        seriesId: seriesId,
        date: day,
        weekday: day.weekday,
        direction: direction,
        pickupTime: p,
        dropTime: p + travelMinutes,
        riderName: rider.name,
        fare: fare,
        isNew: false,
        pickupLabel: pickup.label,
        dropLabel: drop.label,
        isCover: isCover,
      ));
    }
    return _rideView(r);
  }

  /// The sweeper's On my way check: a ride still `assigned` at pickup − 15
  /// minutes goes to another driver (it leaves the run; On my way is then
  /// 409 ride_reassigned).
  void _onMyWayCheck() {
    final now = _now();
    for (final r in _run.values.toList()) {
      if (r.status != RideStatus.assigned || _handedOver.contains(r.id)) continue;
      if (now.isBefore(r.pickupAt.subtract(const Duration(minutes: 15)))) continue;
      _handedOver.add(r.id);
      _run[r.id] = r.copyWith(status: RideStatus.needsDriver);
    }
  }

  /// The ride as the backend would send it: worked-out fields filled in.
  DriverRide _rideView(DriverRide r) {
    if (r.status == RideStatus.onTheWay && r.pickedUpAt == null) {
      final arrived = r.arrivedAt;
      final from = arrived != null && arrived.isAfter(r.pickupAt) ? arrived : r.pickupAt;
      return r.copyWith(noShowOpensAt: from.add(const Duration(minutes: 10)));
    }
    return r.copyWith(clearNoShowOpensAt: true);
  }

  DriverRide _rideOf(String id) {
    _onMyWayCheck();
    final r = _run[id];
    if (r == null) throw const ApiException('not_found', 'No such ride.');
    return r;
  }

  ApiException _rideError(String code, String message, DriverRide r) => ApiException(code, message, state: _rideView(r));

  DriverRide _save(DriverRide r) {
    _run[r.id] = r;
    return _rideView(r);
  }

  @override
  Future<DriverRun> run({DateTime? from, int days = 1}) async {
    await _wait();
    _catchUp();
    if (days < 1 || days > 14) throw const ApiException('bad_request', 'days must be 1 to 14.');
    _catchUpRenewal();
    _onMyWayCheck();
    final start = dateOnly(from ?? _now());
    final end = addDays(start, days - 1);
    final rides = [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) && r.status != RideStatus.cancelled && !r.date.isBefore(start) && !r.date.isAfter(end)) _rideView(r),
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    return DriverRun(
      from: start,
      to: end,
      days: days,
      planPaidTill: _drivers[_phone ?? demoPhone]?.subscriptionUntil,
      rideCount: rides.length,
      regularRiders: {for (final r in rides) if (!r.isOneTime) r.rider.id}.length,
      rides: rides,
      oneTime: _oneTimeStatus(),
    );
  }

  @override
  Future<DriverRide> ride(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (_handedOver.contains(id)) throw const ApiException('forbidden', 'This ride has gone to another driver.');
    return _rideView(r);
  }

  @override
  Future<DriverRide> onMyWay(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (_handedOver.contains(id)) throw _rideError('ride_reassigned', 'This ride has gone to another driver.', r);
    if (r.status != RideStatus.assigned) throw _rideError('wrong_status', 'This ride has already moved on.', r);
    if (_now().isBefore(r.opensAt)) {
      throw _rideError('too_early', 'On my way opens at ${formatClock(r.opensAt)}.', r);
    }
    // D6: On my way for a regular ride turns one-time requests off.
    if (!r.isOneTime) _setSwitch(false);
    return _save(r.copyWith(status: RideStatus.onTheWay, onTheWayAt: _now()));
  }

  @override
  Future<void> sendLocation(String id, double lat, double lng, double accuracy) async {
    final fix = LocationFix(lat: lat, lng: lng, accuracy: accuracy);
    await _wait();
    final r = _rideOf(id);
    if (_handedOver.contains(id) || r.status != RideStatus.onTheWay) {
      throw _rideError('not_on_the_way', "This ride isn't on the way.", r);
    }
    locations.add((id, fix));
  }

  @override
  Future<DriverRide> arrived(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.onTheWay || r.arrivedAt != null || r.pickedUpAt != null) {
      throw _rideError('wrong_status', 'This ride has already moved on.', r);
    }
    return _save(r.copyWith(arrivedAt: _now()));
  }

  @override
  Future<DriverRide> start(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.onTheWay || r.pickedUpAt != null) {
      throw _rideError('wrong_status', 'This ride has already moved on.', r);
    }
    return _save(r.copyWith(pickedUpAt: _now(), arrivedAt: r.arrivedAt ?? _now()));
  }

  @override
  Future<DriverRide> end(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.onTheWay) throw _rideError('wrong_status', 'This ride has already moved on.', r);
    if (r.pickedUpAt == null) throw _rideError('not_started', 'Start the ride first.', r);
    return _save(r.copyWith(status: RideStatus.completed, completedAt: _now()));
  }

  @override
  Future<DriverRide> noShow(String id) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.onTheWay || r.pickedUpAt != null) {
      throw _rideError('wrong_status', 'This ride has already moved on.', r);
    }
    final opens = _rideView(r).waitEndsAt;
    if (_now().isBefore(opens)) {
      throw _rideError('too_soon', 'You can mark a no-show from ${formatClock(opens)}.', r);
    }
    return _save(r.copyWith(status: RideStatus.riderNoShow, noShowAt: _now()));
  }

  @override
  Future<DriverRide> markPayment(String id, PaymentMark mark) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.completed) throw _rideError('not_completed', 'End the ride first.', r);
    final midnight = addDays(r.date, 1);
    if (!_now().isBefore(midnight)) {
      throw _rideError('too_late', "Payment marks can't be changed after midnight.", r);
    }
    return _save(r.copyWith(driverPaidMark: mark));
  }

  @override
  Future<DriverRide> flag(String id, List<String> tags) async {
    await _wait();
    final r = _rideOf(id);
    if (r.status != RideStatus.completed) throw _rideError('not_completed', 'End the ride first.', r);
    return _save(r.copyWith(driverFlags: List.unmodifiable(tags)));
  }

  @override
  Future<DriverRide> cantMakeIt(String id, {String? reason}) async {
    await _wait();
    final r = _rideOf(id);
    if (_handedOver.contains(id) || r.status != RideStatus.assigned) {
      throw _rideError('wrong_status', 'This ride has already moved on.', r);
    }
    if (!_now().isBefore(r.pickupAt)) throw _rideError('too_late', 'The pickup time has passed.', r);
    gaveUp[id] = reason;
    _handedOver.add(id);
    return _save(r.copyWith(status: RideStatus.needsDriver, giveUpReason: reason));
  }

  // ---- hooks that play the rider and the sweeper (tests and demos) ----

  /// The ride hooks act on by default: the earliest still to finish.
  String? get nextRunRideId {
    final open = [for (final r in _run.values) if (!_handedOver.contains(r.id) && (r.status == RideStatus.assigned || r.status == RideStatus.onTheWay)) r]
      ..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    return open.firstOrNull?.id;
  }

  /// Every ride Ravi holds or held, in pickup order (tests).
  List<DriverRide> get runRides => [for (final r in _run.values) _rideView(r)]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));

  /// The rider taps "I'm running late": the ride is marked and the push
  /// `ride_rider_late` arrives on [pushes].
  DriverRide riderRunningLate(String rideId) {
    final r = _save(_rideOf(rideId).copyWith(lateNoticeAt: _now()));
    _push('ride_rider_late');
    return r;
  }

  /// The rider marks how they paid.
  DriverRide riderPaid(PaymentMethod mark, [String? rideId]) {
    final r = _rideOf(rideId ?? runRides.lastWhere((x) => x.status == RideStatus.completed).id);
    return _save(r.copyWith(riderPaidMark: mark));
  }

  /// The 15-minute check (or anything else) got there first: the ride is
  /// `needs_driver` and no longer Ravi's; On my way is 409 ride_reassigned.
  void rideReassigned(String rideId) {
    final r = _rideOf(rideId);
    _handedOver.add(rideId);
    _run[rideId] = r.copyWith(status: RideStatus.needsDriver);
  }

  @override
  Future<void> registerDevice(String pushToken, String platform) async {
    await _wait();
    pushTokens.add(pushToken);
  }

  // ---------------------------------------------------------------------------
  // D4: time off, regular days and covers.
  // ---------------------------------------------------------------------------

  /// The demo cover driver's name (as the backend seed's Suresh).
  static const demoCoverName = 'Suresh Murthy';

  /// Ravi's regular slots (D4.3).
  final List<_FakeSlot> _slots = [];
  final List<_FakeLeave> _leaves = [];

  /// Rides Ravi handed to covers through leave, by ride id.
  final Map<String, _FakeCover> _covers = {};

  /// Slots released ("Stop driving") and day-off changes, in order (tests).
  final List<String> releasedSlots = [];

  _FakeDriver get _ravi => _drivers[_phone ?? demoPhone] ?? _drivers[demoPhone]!;

  ApiException _badRange(String message) => ApiException('bad_range', message);

  /// leave's date rules: From today on, To not before From, 30 days at most.
  (DateTime, DateTime) _range(DateTime from, DateTime to) {
    final f = dateOnly(from);
    final t = dateOnly(to);
    final today = dateOnly(_now());
    if (f.isBefore(today)) throw _badRange('Pick a From date from today on.');
    if (t.isBefore(f)) throw _badRange("To can't be before From.");
    if (_days(f, t) > 30) throw _badRange('Time off is at most 30 days at a time.');
    return (f, t);
  }

  static int _days(DateTime from, DateTime to) => DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays + 1;

  bool _inRange(DateTime d, DateTime from, DateTime to) => !d.isBefore(from) && !d.isAfter(to);

  /// Leave that is neither cancelled nor over.
  Iterable<_FakeLeave> get _activeLeaves {
    final today = dateOnly(_now());
    return _leaves.where((l) => l.cancelledAt == null && !l.to.isBefore(today));
  }

  /// The rides a leave over [from]..[to] hands to covers: assigned, Ravi's,
  /// more than 15 minutes away.
  List<DriverRide> _leaveRides(DateTime from, DateTime to) {
    final soon = _now().add(const Duration(minutes: 15));
    return [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) &&
            r.status == RideStatus.assigned &&
            _inRange(r.date, from, to) &&
            r.pickupAt.isAfter(soon))
          r,
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
  }

  void _checkOverlap(DateTime from, DateTime to, {String? except}) {
    for (final l in _activeLeaves) {
      if (l.id == except) continue;
      if (!l.from.isAfter(to) && !from.isAfter(l.to)) {
        final first = from.isAfter(l.from) ? from : l.from;
        throw ApiException('leave_overlaps', 'You already have time off on ${formatDate(first)}', state: _leaveView(l));
      }
    }
  }

  void _catchUpCovers() {
    final after = autoCoverAfter;
    if (after == null) return;
    final now = _now();
    for (final c in _covers.values) {
      if (c.status == CoverStatus.finding && !now.isBefore(c.openedAt.add(after))) _cover(c, demoCoverName);
    }
  }

  void _cover(_FakeCover c, String name) {
    c.status = CoverStatus.covered;
    c.coverName = name;
    final r = _run[c.rideId];
    if (r != null) _run[c.rideId] = r.copyWith(status: RideStatus.assigned);
    _push('ride_covered');
  }

  LeaveRide _leaveRide(DriverRide r) {
    final c = _covers[r.id];
    final status = c?.status ?? CoverStatus.finding;
    final coverName = status == CoverStatus.covered ? c?.coverName : null;
    final cover = coverName == null
        ? null
        : LeaveCover(id: 'drv_${coverName.split(' ').first.toLowerCase()}', name: coverName, vehicleType: r.vehicleType, vehicleNumber: 'KA 03 MN 5678');
    final label = switch (status) {
      CoverStatus.finding => 'Finding cover',
      CoverStatus.noCover => 'No cover found',
      CoverStatus.skipped => 'Skipped',
      CoverStatus.covered => cover == null ? 'Covered' : '${nameAndInitial(cover.name)} · ${r.vehicleType}',
    };
    return LeaveRide(
      rideId: r.id,
      seriesId: r.seriesId,
      date: r.date,
      direction: r.direction,
      pickupTime: r.pickupAt.hour * 60 + r.pickupAt.minute,
      pickupAt: r.pickupAt,
      riderId: r.rider.id,
      riderName: r.rider.name,
      status: switch (status) {
        CoverStatus.finding => RideStatus.needsDriver,
        CoverStatus.noCover => RideStatus.failed,
        CoverStatus.skipped => RideStatus.skipped,
        CoverStatus.covered => RideStatus.assigned,
      },
      coverStatus: status,
      coverLabel: label,
      cover: cover,
      offerId: c?.offerId,
    );
  }

  static List<LeaveRider> _byRider(List<LeaveRide> rides) {
    final out = <String, List<LeaveRide>>{};
    for (final r in rides) {
      out.putIfAbsent(r.riderId, () => []).add(r);
    }
    return [
      for (final rs in out.values)
        LeaveRider(
          riderId: rs.first.riderId,
          name: rs.first.riderName,
          rideCount: rs.length,
          times: ({for (final r in rs) r.pickupTime}.toList()..sort()),
          rides: rs,
        ),
    ];
  }

  DriverLeave _leaveView(_FakeLeave l) {
    final today = dateOnly(_now());
    final rides = [
      for (final c in _covers.values)
        if (c.leaveId == l.id && _run[c.rideId] != null && _inRange(_run[c.rideId]!.date, l.from, l.to)) _leaveRide(_run[c.rideId]!),
    ]..sort((a, b) => (a.pickupAt ?? a.date).compareTo(b.pickupAt ?? b.date));
    return DriverLeave(
      id: l.id,
      from: l.from,
      to: l.to,
      days: _days(l.from, l.to),
      backOn: addDays(l.to, 1),
      status: l.cancelledAt != null
          ? LeaveStatus.cancelled
          : (today.isBefore(l.from) ? LeaveStatus.scheduled : (today.isAfter(l.to) ? LeaveStatus.ended : LeaveStatus.running)),
      createdAt: l.createdAt,
      changedAt: l.changedAt,
      cancelledAt: l.cancelledAt,
      rideCount: rides.length,
      rides: rides,
      riders: _byRider(rides),
    );
  }

  /// Hands [r] to covers for leave [leaveId]: `needs_driver`, out of the
  /// run, a one-ride offer to other drivers.
  void _handToCovers(DriverRide r, String leaveId) {
    _handedOver.add(r.id);
    _run[r.id] = r.copyWith(status: RideStatus.needsDriver);
    _covers[r.id] = _FakeCover(rideId: r.id, leaveId: leaveId, openedAt: _now(), offerId: 'of_cover_${++_ids}');
  }

  @override
  Future<LeavePreview> leavePreview({required DateTime from, required DateTime to}) async {
    await _wait();
    _onMyWayCheck();
    final (f, t) = _range(from, to);
    final rides = [for (final r in _leaveRides(f, t)) _leaveRide(r)];
    final n = rides.length;
    return LeavePreview(
      from: f,
      to: t,
      days: _days(f, t),
      rideCount: n,
      message: n == 0 ? 'No rides need a cover' : '$n ${n == 1 ? 'ride needs' : 'rides need'} a cover',
      rides: rides,
      riders: _byRider(rides),
    );
  }

  @override
  Future<DriverLeave> addLeave({required DateTime from, required DateTime to}) async {
    await _wait();
    _onMyWayCheck();
    final (f, t) = _range(from, to);
    _checkOverlap(f, t);
    final l = _FakeLeave(id: 'lv_${++_ids}', from: f, to: t, createdAt: _now());
    _leaves.add(l);
    for (final r in _leaveRides(f, t)) {
      _handToCovers(r, l.id);
    }
    _push('leave_added');
    return _leaveView(l);
  }

  @override
  Future<List<DriverLeave>> leaves() async {
    await _wait();
    _catchUpCovers();
    final list = _activeLeaves.toList()..sort((a, b) => a.from.compareTo(b.from));
    return [for (final l in list) _leaveView(l)];
  }

  @override
  Future<LeaveChange> changeLeave(String id, {DateTime? toDate, bool cancel = false}) async {
    await _wait();
    _catchUpCovers();
    final l = _leaves.where((x) => x.id == id).firstOrNull;
    if (l == null) throw const ApiException('not_found', 'No such time off.');
    final today = dateOnly(_now());
    if (l.cancelledAt != null || l.to.isBefore(today)) {
      throw ApiException('already_ended', 'This time off has already ended.', state: _leaveView(l));
    }
    DateTime? backFrom;
    DateTime? backTo;
    if (cancel) {
      backFrom = l.from.isBefore(today) ? today : l.from;
      backTo = l.to;
      l.cancelledAt = _now();
    } else {
      if (toDate == null) throw _badRange('Pick the new last day.');
      final nt = dateOnly(toDate);
      if (nt.isBefore(l.from) || nt.isBefore(today)) throw _badRange('Pick a last day from ${formatDate(l.from.isBefore(today) ? today : l.from)} on.');
      if (_days(l.from, nt) > 30) throw _badRange('Time off is at most 30 days at a time.');
      if (nt.isBefore(l.to)) {
        backFrom = addDays(nt, 1);
        backTo = l.to;
      } else if (nt.isAfter(l.to)) {
        final first = addDays(l.to, 1);
        _checkOverlap(first, nt, except: l.id);
        for (final r in _leaveRides(first, nt)) {
          _handToCovers(r, l.id);
        }
      }
      l.to = nt;
      l.changedAt = _now();
    }
    final returned = <String>[];
    final covered = <String>[];
    final open = <String>[];
    if (backFrom != null && backTo != null) {
      for (final c in _covers.values.toList()) {
        final r = _run[c.rideId];
        if (c.leaveId != l.id || r == null || !_inRange(r.date, backFrom, backTo)) continue;
        switch (c.status) {
          case CoverStatus.finding:
            if (_now().isBefore(r.pickupAt)) {
              _covers.remove(c.rideId);
              _handedOver.remove(r.id);
              _run[r.id] = r.copyWith(status: RideStatus.assigned);
              returned.add(r.id);
            } else {
              open.add(r.id);
            }
          case CoverStatus.covered:
            covered.add(r.id);
          case CoverStatus.noCover || CoverStatus.skipped:
            break;
        }
      }
    }
    _push('leave_changed');
    return LeaveChange(leave: _leaveView(l), ridesReturned: returned, ridesCovered: covered, ridesStillOpen: open);
  }

  RegularSlot _slotView(_FakeSlot s) => RegularSlot(
        slotId: s.id,
        seriesId: s.seriesId,
        weekday: s.weekday,
        direction: s.direction,
        pickupTime: s.pickupTime,
        riderId: s.rider.id,
        riderName: s.rider.name,
        pickup: s.pickup,
        drop: s.drop,
      );

  List<_FakeSlot> get _mySlots => [for (final s in _slots) if (!s.released) s]
    ..sort((a, b) => a.weekday != b.weekday ? a.weekday.compareTo(b.weekday) : a.direction.index.compareTo(b.direction.index));

  @override
  Future<RegularDays> regularDays() async {
    await _wait();
    _catchUp();
    final bySeries = <String, List<_FakeSlot>>{};
    for (final s in _mySlots) {
      bySeries.putIfAbsent(s.seriesId, () => []).add(s);
    }
    final groups = bySeries.values.toList()
      ..sort((a, b) => a.map((x) => x.pickupTime).reduce((x, y) => x < y ? x : y).compareTo(b.map((x) => x.pickupTime).reduce((x, y) => x < y ? x : y)));
    return RegularDays(
      dayOff: _ravi.dayOff,
      riders: [
        for (final g in groups)
          RegularRider(
            riderId: g.first.rider.id,
            name: g.first.rider.name,
            seriesId: g.first.seriesId,
            pickup: g.first.direction == RideDirection.outbound ? g.first.pickup : g.first.drop,
            drop: g.first.direction == RideDirection.outbound ? g.first.drop : g.first.pickup,
            slots: [for (final s in g) _slotView(s)],
          ),
      ],
    );
  }

  _FakeSlot _ownSlot(String slotId) {
    final s = _slots.where((x) => x.id == slotId && !x.released).firstOrNull;
    if (s == null) throw const ApiException('not_your_slot', "You don't drive this weekday.");
    return s;
  }

  /// The slot's future rides Ravi still holds.
  List<DriverRide> _slotRides(_FakeSlot s) {
    final now = _now();
    return [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) &&
            r.seriesId == s.seriesId &&
            r.date.weekday == s.weekday &&
            r.direction == s.direction &&
            r.status == RideStatus.assigned &&
            r.pickupAt.isAfter(now))
          r,
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
  }

  static const _weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  Future<SlotReleasePreview> releaseSlotPreview(String slotId) async {
    await _wait();
    _onMyWayCheck();
    final s = _ownSlot(slotId);
    final rider = s.rider.firstName;
    return SlotReleasePreview(
      slotId: s.id,
      slot: _slotView(s),
      rides: [for (final r in _slotRides(s)) _rideView(r)],
      message: "From now on $rider's ${_weekdayNames[s.weekday - 1]} rides go to another driver. Your other days with $rider stay.",
    );
  }

  /// Releases [s]: no driver, its rides to the slot offer.
  List<DriverRide> _release(_FakeSlot s) {
    final rides = _slotRides(s);
    s.released = true;
    for (final r in rides) {
      _handedOver.add(r.id);
      _run[r.id] = r.copyWith(status: RideStatus.needsDriver);
    }
    // Your week drops the slot's rides too.
    releasedSlots.add(s.id);
    return [for (final r in rides) _rideView(_run[r.id]!)];
  }

  @override
  Future<SlotRelease> releaseSlot(String slotId) async {
    await _wait();
    _onMyWayCheck();
    final s = _ownSlot(slotId);
    final rides = _release(s);
    _push('slot_released');
    return SlotRelease(slotId: s.id, offerId: 'of_slot_${++_ids}', rides: rides);
  }

  void _checkWeekday(int? weekday) {
    if (weekday != null && (weekday < 1 || weekday > 7)) throw const ApiException('bad_weekday', 'Pick a day.');
  }

  @override
  Future<DayOffPreview> dayOffPreview(int? weekday) async {
    await _wait();
    _checkWeekday(weekday);
    final slots = weekday == null ? <_FakeSlot>[] : [for (final s in _mySlots) if (s.weekday == weekday) s];
    final parts = [for (final s in slots) '${s.rider.firstName} ${_weekdayNames[s.weekday - 1]} ${formatTime(s.pickupTime)}'];
    return DayOffPreview(
      dayOff: weekday,
      slots: [for (final s in slots) _slotView(s)],
      message: parts.isEmpty ? '' : "You'll stop driving: ${parts.join(', ')}. We'll find them new drivers.",
    );
  }

  @override
  Future<DayOffChange> changeDayOff(int? weekday) async {
    await _wait();
    _onMyWayCheck();
    _checkWeekday(weekday);
    final d = _ravi;
    d.dayOff = weekday;
    d.dayOffSet = true;
    final released = <String>[];
    final offers = <String>[];
    if (weekday != null) {
      for (final s in _mySlots.where((x) => x.weekday == weekday).toList()) {
        _release(s);
        released.add(s.id);
        offers.add('of_slot_${++_ids}');
      }
    }
    _push('day_off_changed');
    return DayOffChange(dayOff: weekday, slotsReleased: released, offerIds: offers);
  }

  // ---- hooks that play the other drivers and the sweeper (tests and demos) ----

  /// The one-ride offer for [rideId] (one of Ravi's rides on leave) picked
  /// [name]: "Finding cover" becomes "{name} · auto"; push `ride_covered`.
  void coverTaken(String rideId, String name) {
    final c = _covers[rideId];
    if (c == null) throw StateError('Ride $rideId is not waiting for a cover');
    _cover(c, name);
  }

  /// Three rounds and nobody fitted: "No cover found"; the ride is `failed`.
  void noCoverFound(String rideId) {
    final c = _covers[rideId];
    if (c == null) throw StateError('Ride $rideId is not waiting for a cover');
    c.status = CoverStatus.noCover;
    final r = _run[rideId];
    if (r != null) _run[rideId] = r.copyWith(status: RideStatus.failed);
    _push('ride_no_cover');
  }

  /// The leaves Ravi has taken, newest last (tests).
  List<DriverLeave> get allLeaves => [for (final l in _leaves) _leaveView(l)];

  /// Ravi's regular slots still his (tests).
  List<RegularSlot> get regularSlots => [for (final s in _mySlots) _slotView(s)];

  // ---------------------------------------------------------------------------
  // D5: subscription renewal (backend/API.md, "Subscription renewal (D5)").
  // ---------------------------------------------------------------------------
  //
  // Ravi's renewal follows the backend's rules on the injected clock
  // (renewal_rules.dart): the plan card's state, labels and chip; claims for
  // the month due (full price, from 4 days before it; 409 not_due,
  // already_claimed; 422 bad_period); no offers during the grace or while
  // paused. Whenever the backend is read, what the sweeper would have done by
  // now is done ([_catchUpRenewal]): the first read after the grace pauses
  // an unpaid driver (unless a claim under 3 days old waits), handing his
  // rides from today to hold_until to covers (D4's [coverTaken] and the demo's
  // [autoCoverAfter] work on them); the first read after hold_until
  // releases his slots. The admin's confirm reactivates: rides still finding
  // a cover come back if their slot is still his; covered rides stay.

  /// Sets Ravi's `subscription_until` (tests: "paid through 30 Nov").
  void setSubscriptionUntil(DateTime until) {
    final d = _drivers[demoPhone];
    if (d == null) return;
    d.subscriptionUntil = dateOnly(until);
  }

  /// The sweeper's subscription_lapse, now: pauses the signed-in driver (else
  /// Ravi) if live, past the grace, unpaid and with no claim under 72 hours
  /// old. Idempotent; does nothing otherwise.
  void lapseNow() {
    final d = _current ?? _drivers[demoPhone];
    if (d != null && d.status == DriverStatus.live && _lapses(d)) _pause(d);
  }

  /// Receives offers now: live and paid through today.
  bool _eligible(_FakeDriver d) {
    final until = d.subscriptionUntil;
    return d.status == DriverStatus.live && until != null && !until.isBefore(dateOnly(_now()));
  }

  bool _lapses(_FakeDriver d) {
    final now = _now();
    final paid = d.subscriptionUntil;
    if (paid == null) return false;
    final due = addDays(paid, 1);
    final confirmed = d.payments.any((p) => p.status == PaymentStatus.confirmed && !p.periodStart.isAfter(due) && !p.periodEnd.isBefore(due));
    DateTime? claim;
    for (final p in d.payments) {
      final at = p.claimedAt;
      if (p.status == PaymentStatus.claimed && at != null && (claim == null || at.isAfter(claim))) claim = at;
    }
    return renewalLapses(paid, dateOnly(now), now, confirmed: confirmed, latestClaim: claim);
  }

  /// What the sweeper would have done by now: subscription_lapse and
  /// release_held_slots for the driver whose run this is.
  void _catchUpRenewal() {
    final d = _drivers[_phone ?? demoPhone];
    if (d == null) return;
    if (d.status == DriverStatus.live && _lapses(d)) _pause(d);
    final hold = d.holdUntil;
    if (d.status == DriverStatus.paused && hold != null && dateOnly(_now()).isAfter(hold) && _mySlots.isNotEmpty) _releaseHeld();
  }

  /// subscription_lapse: paused, held for 7 days, the one-time switch off;
  /// each assigned ride from today to hold_until with pickup ahead goes to
  /// covers (on_the_way rides are left alone).
  void _pause(_FakeDriver d) {
    final now = _now();
    final today = dateOnly(now);
    final hold = addDays(today, renewalHoldDays);
    d.status = DriverStatus.paused;
    d.pausedAt = now;
    d.holdUntil = hold;
    if (_oneTimeOn) _setSwitch(false);
    final rides = [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) &&
            r.status == RideStatus.assigned &&
            !r.isOneTime &&
            !r.date.isBefore(today) &&
            !r.date.isAfter(hold) &&
            r.pickupAt.isAfter(now))
          r,
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    for (final r in rides) {
      _handToCovers(r, _pauseHold);
    }
    _push('driver_paused');
  }

  static const _pauseHold = 'pause';
  static const _pauseRelease = 'pause_release';

  /// release_held_slots: each slot still his is released (a slot offer for
  /// a new regular driver); his rides of those slots go to covers.
  void _releaseHeld() {
    final now = _now();
    final slots = _mySlots;
    for (final s in slots) {
      s.released = true;
    }
    final rides = [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) &&
            r.status == RideStatus.assigned &&
            r.pickupAt.isAfter(now) &&
            slots.any((s) => s.seriesId == r.seriesId && s.weekday == r.date.weekday))
          r,
    ];
    for (final r in rides) {
      _handToCovers(r, _pauseRelease);
    }
    _push('driver_riders_released');
  }

  /// admin.confirm_payment for a paused driver: live again; rides of his
  /// (still held) slots that are still finding a cover come back.
  void _reactivate(_FakeDriver d) {
    d.status = DriverStatus.live;
    d.pausedAt = null;
    d.holdUntil = null;
    final now = _now();
    final mine = _mySlots;
    for (final c in [for (final c in _covers.values) if (c.leaveId == _pauseHold && c.status == CoverStatus.finding) c]) {
      final r = _run[c.rideId];
      if (r == null || !r.pickupAt.isAfter(now)) continue;
      if (!mine.any((s) => s.seriesId == r.seriesId && s.weekday == r.date.weekday)) continue;
      _covers.remove(c.rideId);
      _handedOver.remove(r.id);
      _run[r.id] = r.copyWith(status: RideStatus.assigned);
    }
  }

  /// D5.3's "Your riders": riders of slots still his and of rides set aside
  /// on [from]..[to], with how many of those rides are covered.
  List<PausedRider> _pausedRiders(DateTime from, DateTime to) {
    final names = <String, String>{};
    final rides = <String, int>{};
    final covered = <String, int>{};
    for (final s in _mySlots) {
      names[s.rider.id] = s.rider.name;
    }
    for (final c in _covers.values) {
      final r = _run[c.rideId];
      if (r == null || r.date.isBefore(from) || r.date.isAfter(to)) continue;
      if (c.status == CoverStatus.skipped) continue;
      names[r.rider.id] = r.rider.name;
      rides[r.rider.id] = (rides[r.rider.id] ?? 0) + 1;
      if (c.status == CoverStatus.covered) covered[r.rider.id] = (covered[r.rider.id] ?? 0) + 1;
    }
    final ids = names.keys.toList()..sort((a, b) => names[a]!.compareTo(names[b]!));
    return [
      for (final id in ids)
        PausedRider(
          riderId: id,
          name: names[id]!,
          firstName: names[id]!.split(' ').first,
          rides: rides[id] ?? 0,
          covered: covered[id] ?? 0,
        ),
    ];
  }

  String _days1(int n) => n == 1 ? 'day' : 'days';

  /// subscription.get's `renewal` for a live or paused driver.
  Renewal _renewal(_FakeDriver d, DriverPlan plan) {
    final now = _now();
    final today = dateOnly(now);
    final (start, _) = renewalPeriod(d.subscriptionUntil, today);
    final grace = renewalGraceEnd(start);
    final latest = d.payments.isEmpty ? null : d.payments.last;
    final claimOpen = d.payments.any((p) => p.status == PaymentStatus.claimed);
    final confirmed = d.payments.any((p) => p.status == PaymentStatus.confirmed && sameDay(p.periodStart, start));
    final state = renewalStateOf(d.status, d.subscriptionUntil, today, claimWaiting: claimOpen);
    final month = monthName(start);
    final paidTill = d.subscriptionUntil;
    var label = '';
    String? chip;
    String? warning;
    int? daysLeft;
    DateTime? since;
    DateTime? hold;
    var holdPassed = false;
    var riders = const <PausedRider>[];
    switch (state) {
      case RenewalState.due:
        final n = renewalDaysLeft(start, today);
        daysLeft = n;
        label = n == 0 ? '$month fee due today' : '$month fee due · $n ${_days1(n)} left';
        chip = n == 0 ? 'Due today' : 'Due · $n ${_days1(n)} left';
        warning = "If we haven't received it by ${formatDayMonth(grace)}, your account pauses and your riders' rides go to other "
            'drivers until you pay.';
      case RenewalState.claimed:
        final open = d.payments.lastWhere((p) => p.status == PaymentStatus.claimed);
        label = 'Checking your payment · paid on ${formatDayMonth(open.claimedAt ?? now)}';
      case RenewalState.paid:
        label = 'Paid till ${paidTill == null ? '' : formatDayMonth(paidTill)} · next fee due ${formatDayMonth(start)}';
      case RenewalState.paused:
        since = dateOnly(d.pausedAt ?? now);
        label = 'Paused since ${formatDayMonth(since)}';
        chip = label;
        hold = d.holdUntil;
        if (hold != null) {
          holdPassed = today.isAfter(hold);
          warning = holdPassed
              ? 'Your riders have been offered to other drivers.'
              : 'After ${formatDayMonth(hold)}, your riders are offered other regular drivers and may not come back.';
          riders = _pausedRiders(since, hold);
        }
    }
    return Renewal(
      state: state,
      month: month,
      monthStart: start,
      dueDate: start,
      graceEnd: grace,
      payByLabel: '${formatDate(grace)}, 11:59 PM',
      daysLeftToPay: daysLeft,
      label: label,
      chip: chip,
      paidTill: paidTill,
      pausedAt: state == RenewalState.paused ? d.pausedAt : null,
      pausedSince: since,
      holdUntil: hold,
      holdPassed: holdPassed,
      riders: riders,
      latestClaim: latest,
      claimOpen: claimOpen,
      canClaim: !claimOpen && !confirmed && renewalClaimAllowed(start, today),
      warning: warning,
    );
  }

  /// driver.claim_payment for a live or paused driver: the month due, full price.
  SubscriptionPayment _claimRenewal(_FakeDriver d, DateTime? periodStart) {
    final now = _now();
    final today = dateOnly(now);
    final (start, end) = renewalPeriod(d.subscriptionUntil, today);
    if (periodStart != null) {
      final p = monthStartOf(periodStart);
      if (p.isBefore(start)) {
        for (final x in d.payments.reversed) {
          if ((x.status == PaymentStatus.claimed || x.status == PaymentStatus.confirmed) && !x.periodEnd.isBefore(p)) {
            throw ApiException('already_claimed', "You've already told us about this payment.", state: x);
          }
        }
        throw ApiException('bad_period', 'The month due now is ${monthName(start)}.');
      }
      if (p.isAfter(start)) {
        throw ApiException(
          'not_due',
          renewalClaimAllowed(p, today)
              ? 'Pay for ${monthName(start)} first.'
              : 'You can pay for ${monthName(p)} from ${formatDayMonth(addDays(p, -claimEarlyDays))}.',
          state: _driverView(d),
        );
      }
    }
    for (final p in d.payments.reversed) {
      if (p.status == PaymentStatus.claimed || (p.status == PaymentStatus.confirmed && sameDay(p.periodStart, start))) {
        throw ApiException('already_claimed', "You've already told us about this payment.", state: p);
      }
    }
    if (!renewalClaimAllowed(start, today)) {
      throw ApiException(
        'not_due',
        'You can pay for ${monthName(start)} from ${formatDayMonth(addDays(start, -claimEarlyDays))}.',
        state: _driverView(d),
      );
    }
    final plan = _planFor(d.vehicle);
    final p = SubscriptionPayment(
      id: 'pay_${++_ids}',
      periodStart: start,
      periodEnd: end,
      amount: plan?.monthlyPrice ?? 0,
      reference: d.reference,
      status: PaymentStatus.claimed,
      claimedAt: now,
    );
    d.payments.add(p);
    final after = autoReviewAfter;
    if (after != null) {
      Timer(after, () {
        if (identical(d.payments.last, p)) _confirm(d);
      });
    }
    return p;
  }

  @override
  Future<Earnings> earnings([DateTime? month]) async {
    await _wait();
    _catchUp();
    _catchUpRenewal();
    final now = _now();
    final m = monthStartOf(month ?? now);
    final end = monthEndOf(m);
    final done = [
      for (final r in _run.values)
        if (!_handedOver.contains(r.id) && r.status == RideStatus.completed && !r.date.isBefore(m) && !r.date.isAfter(end)) r,
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    var upi = 0, cash = 0, notPaid = 0, upiCount = 0, cashCount = 0, notPaidCount = 0;
    final unpaid = <UnpaidRide>[];
    for (final r in done) {
      switch (r.driverPaidMark) {
        case PaymentMark.upi:
          upi += r.fare;
          upiCount++;
        case PaymentMark.cash:
          cash += r.fare;
          cashCount++;
        default:
          notPaid += r.fare;
          notPaidCount++;
          unpaid.add(UnpaidRide(
            rideId: r.id,
            date: r.date,
            pickupTime: r.pickupAt.hour * 60 + r.pickupAt.minute,
            riderId: r.rider.id,
            riderName: r.rider.name,
            fare: r.fare,
            driverPaidMark: r.driverPaidMark,
          ));
      }
    }
    return Earnings(
      month: m,
      monthName: monthName(m),
      upi: upi,
      cash: cash,
      upiCount: upiCount,
      cashCount: cashCount,
      notPaid: notPaid,
      notPaidCount: notPaidCount,
      rides: done.length,
      unpaidRides: unpaid,
      regularRiders: _earningsRiders(),
    );
  }

  /// One row per series whose slots are still his.
  List<EarningsRider> _earningsRiders() {
    final bySeries = <String, List<_FakeSlot>>{};
    for (final s in _mySlots) {
      (bySeries[s.seriesId] ??= []).add(s);
    }
    final out = <EarningsRider>[];
    for (final e in bySeries.entries) {
      final slots = e.value;
      final rider = slots.first.rider;
      final rides = [for (final r in _run.values) if (r.seriesId == e.key) r]..sort((a, b) => a.date.compareTo(b.date));
      final days = ({for (final s in slots) s.weekday}.toList()..sort()).map(weekdayShort).join(', ');
      final ways = {for (final s in slots) s.direction}.length > 1 ? 'both ways' : 'one way';
      final first = rides.isEmpty ? dateOnly(_now()) : rides.first.date;
      out.add(EarningsRider(
        riderId: rider.id,
        name: rider.name,
        initials: rider.initials,
        seriesId: e.key,
        days: days,
        ways: ways,
        since: formatDayMonth(first).split(' ').last,
        fare: rides.isEmpty ? 0 : rides.first.fare,
      ));
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  // ---------------------------------------------------------------------------
  // D6: one-time rides (backend/API.md, "One-time rides").
  // ---------------------------------------------------------------------------
  //
  // The switch ("Take one-time rides"), its stop time (the next regular
  // pickup today − 20 minutes' travel − 10 − 10), the location without a
  // ride (accepted only while the switch is on or a ride is on the way), and
  // one-time offers: now (30 seconds, rings full screen; push
  // `offer_ride_now`) or later (5 minutes, a card on Requests). The demo pick
  // runs when a window passes with Ravi interested, or at [oneTimePicked].
  // A now-ride goes straight to `on_the_way`; a later one is `assigned`.
  // On my way for a regular ride turns the switch off.

  bool _oneTimeOn = false;
  DateTime? _oneTimeOnAt;
  DateTime? _locationAt;
  LocationFix? _lastFix;
  Timer? _demoRequest;

  /// Every position sent without a ride, in order (tests).
  final List<LocationFix> idleFixes = [];

  static const _kavya = OfferRider(firstName: 'Kavya', name: 'Kavya N.', rating: 4.8);
  static const _hsr14 = OfferPlace(label: '14th Main, HSR Layout', lat: 12.9121, lng: 77.6446);
  static const _forum = OfferPlace(label: 'Forum Mall', lat: 12.9346, lng: 77.6113);

  void _setSwitch(bool open) {
    _oneTimeOn = open;
    _oneTimeOnAt = open ? _now() : null;
    _demoRequest?.cancel();
    _demoRequest = null;
    final after = demoOneTimeRequestAfter;
    if (open && after != null) _demoRequest = Timer(after, () => addOneTimeRequest());
  }

  /// The next regular (not one-time) ride today still to be driven.
  DriverRide? _nextRegular() {
    final now = _now();
    final today = dateOnly(now);
    final list = [
      for (final r in _run.values)
        if (!r.isOneTime && !_handedOver.contains(r.id) && r.status == RideStatus.assigned && r.pickupAt.isAfter(now) && dateOnly(r.pickupAt) == today) r,
    ]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
    return list.firstOrNull;
  }

  OneTimeStatus _oneTimeStatus() {
    _catchUp();
    final now = _now();
    final today = dateOnly(now);
    final next = _nextRegular();
    final done = [
      for (final r in _run.values)
        if (r.isOneTime && r.status == RideStatus.completed && dateOnly(r.completedAt ?? r.pickupAt) == today) r,
    ];
    final fix = _lastFix;
    double? km;
    if (next != null && fix != null) km = _roadKm(fix.lat, fix.lng, next.pickup.lat, next.pickup.lng);
    return OneTimeStatus(
      open: _oneTimeOn,
      onAt: _oneTimeOnAt,
      requestsStopAt: next?.pickupAt.subtract(const Duration(minutes: 40)),
      nextRegular: next == null
          ? null
          : NextRegularRide(
              rideId: next.id,
              pickupAt: next.pickupAt,
              rider: next.rider.firstName,
              from: next.pickup.label,
              to: next.drop.label,
              distanceKm: km == null ? null : (km * 10).round() / 10,
            ),
      today: OneTimeToday(
        count: done.length,
        received: done.where((r) => r.driverPaidMark == PaymentMark.upi || r.driverPaidMark == PaymentMark.cash).fold(0, (a, r) => a + r.fare),
        fares: done.fold(0, (a, r) => a + r.fare),
      ),
      locationAt: _locationAt,
    );
  }

  @override
  Future<OneTimeStatus> oneTimeRequests() async {
    await _wait();
    return _oneTimeStatus();
  }

  @override
  Future<OneTimeStatus> setOneTimeRequests(bool open, {double? lat, double? lng}) async {
    await _wait();
    final d = _current;
    if (open && d != null && !_eligible(d)) {
      throw const ApiException('not_eligible', 'One-time requests need you live with an active plan.');
    }
    _setSwitch(open);
    if (open && lat != null && lng != null) {
      _lastFix = LocationFix(lat: lat, lng: lng);
      _locationAt = _now();
    }
    return _oneTimeStatus();
  }

  @override
  Future<void> sendLocationIdle(double lat, double lng, double accuracy) async {
    final fix = LocationFix(lat: lat, lng: lng, accuracy: accuracy);
    await _wait();
    final onTheWay = _run.values.any((r) => r.status == RideStatus.onTheWay && !_handedOver.contains(r.id));
    if (!_oneTimeOn && !onTheWay) {
      throw const ApiException('not_on_the_way', 'Turn on one-time rides or start a ride to share your location.');
    }
    _lastFix = fix;
    _locationAt = _now();
    idleFixes.add(fix);
  }

  /// A one-time ride's offer reaches Ravi now: [later] false, a ride now
  /// (30-second window; push `offer_ride_now`, the app rings full screen);
  /// true, a ride tomorrow at 9:00 (5-minute window, a "One-time ride" card
  /// on Requests; push `offer_ride`).
  Offer addOneTimeRequest({
    bool later = false,
    OfferRider rider = _kavya,
    OfferPlace pickup = _hsr14,
    OfferPlace drop = _forum,
    int fare = 91,
    int tripMinutes = 19,
    double distanceKm = 5.4,
    double pickupKm = 1.4,
    int pickupMinutes = 5,
  }) {
    final now = _now();
    final id = ++_ids;
    final day = later ? addDays(dateOnly(now), 1) : dateOnly(now);
    final pickupTime = later ? 9 * 60 : now.hour * 60 + now.minute;
    final o = _FakeOffer(
      id: 'of_ot_$id',
      kind: OfferKind.ride,
      seriesId: 'ot_$id',
      openedAt: now,
      expiresAt: now.add(later ? const Duration(minutes: 5) : const Duration(seconds: 30)),
      rider: rider,
      pickup: pickup,
      drop: drop,
      startDate: day,
      distanceKm: distanceKm,
      travelMinutes: tripMinutes,
      fare: fare,
      ridesPerMonth: 1,
      payment: PaymentMethod.upi,
      slots: [OfferSlot(weekday: day.weekday, direction: RideDirection.outbound, pickupTime: pickupTime, estimatedDropTime: pickupTime + tripMinutes)],
      rideId: 'ride_ot_$id',
      oneTime: true,
      later: later,
      pickupKm: later ? null : pickupKm,
      pickupMinutes: later ? null : pickupMinutes,
    );
    _offers.add(o);
    _push(later ? 'offer_ride' : 'offer_ride_now');
    return _view(o, now);
  }

  /// Ravi is picked for one-time offer [offerId] now: a now-ride is his and
  /// `on_the_way`; a later one `assigned`. Push `offer_won`.
  void oneTimePicked(String offerId) {
    final o = _find(offerId);
    if (o.closedAt != null) return;
    o.interested = true;
    o.interestedAt ??= _now();
    _close(o, _now(), 'picked');
  }

  /// Another interested driver got one-time offer [offerId]: "This one went
  /// to another driver." Push `offer_lost`.
  void oneTimeLost(String offerId) {
    final o = _find(offerId);
    if (o.closedAt != null) return;
    _close(o, _now(), o.interested ? 'not_picked' : null);
    _push('offer_lost');
  }

  /// Road km between two points: the straight line × 1.4, as the backend.
  static double _roadKm(double lat1, double lng1, double lat2, double lng2) {
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(lat2 - lat1);
    final dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return 2 * 6371.0 * math.asin(math.sqrt(a)) * 1.4;
  }

  void _winOneTime(_FakeOffer o) {
    final now = _now();
    o.wonAt = now;
    final rider = RideRider(id: 'r_${o.rider.firstName.toLowerCase()}', name: o.riderFullName, phone: '9000000103');
    final slot = o.slots.first;
    final pickupAt = o.later
        ? DateTime(o.startDate.year, o.startDate.month, o.startDate.day, slot.pickupTime ~/ 60, slot.pickupTime % 60)
        : now.add(Duration(minutes: o.pickupMinutes ?? 5));
    final r = addRunRide(
      id: o.rideId,
      pickupAt: pickupAt,
      rider: rider,
      pickup: o.pickup,
      drop: o.drop,
      travelMinutes: o.travelMinutes,
      distanceKm: o.distanceKm,
      fare: o.fare,
      usualPayment: o.payment,
      isOneTime: true,
      bookedForLater: o.later,
      addToWeek: o.later,
    );
    if (!o.later) _run[r.id] = _run[r.id]!.copyWith(status: RideStatus.onTheWay, onTheWayAt: now);
    _push('offer_won');
  }
}

class _FakeOffer {
  _FakeOffer({
    this.oneTime = false,
    this.later = false,
    this.pickupKm,
    this.pickupMinutes,
    required this.id,
    required this.kind,
    required this.seriesId,
    required this.openedAt,
    required this.expiresAt,
    required this.rider,
    required this.pickup,
    required this.drop,
    required this.startDate,
    required this.distanceKm,
    required this.travelMinutes,
    required this.fare,
    required this.ridesPerMonth,
    required this.payment,
    required this.slots,
    this.rideId,
    this.reason,
  });

  final String id;
  final OfferKind kind;
  final String seriesId;
  final DateTime openedAt;
  DateTime expiresAt;
  final String? rideId;
  final String? reason;

  /// D6: a one-time ride's offer; [later]: booked for later (5 minutes).
  final bool oneTime;
  final bool later;
  final double? pickupKm;
  final int? pickupMinutes;
  int round = 1;
  final OfferRider rider;
  final OfferPlace pickup;
  final OfferPlace drop;
  final DateTime startDate;
  final double distanceKm;
  final int travelMinutes;
  final int fare;
  final int ridesPerMonth;
  final PaymentMethod payment;
  final List<OfferSlot> slots;

  bool interested = false;
  DateTime? interestedAt;
  bool dismissed = false;
  DateTime? closedAt;
  String? outcome;
  String? result;
  DateTime? wonAt;

  /// "Priya Sharma" in the week, from "Priya S." on the offer.
  String get riderFullName => switch (rider.firstName) {
        'Priya' => 'Priya Sharma',
        'Kavya' => 'Kavya Nair',
        _ => rider.name,
      };
}

class _FakeSlot {
  _FakeSlot({
    required this.id,
    required this.seriesId,
    required this.weekday,
    required this.direction,
    required this.pickupTime,
    required this.rider,
    required this.pickup,
    required this.drop,
  });

  final String id;
  final String seriesId;
  final int weekday;
  final RideDirection direction;
  final int pickupTime;
  final RideRider rider;

  /// Where the series starts and ends (outbound direction).
  final OfferPlace pickup;
  final OfferPlace drop;
  bool released = false;
}

class _FakeLeave {
  _FakeLeave({required this.id, required this.from, required this.to, required this.createdAt});
  final String id;
  final DateTime from;
  DateTime to;
  final DateTime createdAt;
  DateTime? changedAt;
  DateTime? cancelledAt;
}

class _FakeCover {
  _FakeCover({required this.rideId, required this.leaveId, required this.openedAt, required this.offerId});
  final String rideId;
  final String leaveId;
  final DateTime openedAt;
  final String offerId;
  CoverStatus status = CoverStatus.finding;
  String? coverName;
}

class _FakeDriver {
  _FakeDriver({required this.id, required this.phone, required this.name, required this.city, required this.reference});

  /// D5: set on pause, cleared on reactivation.
  DateTime? pausedAt;
  DateTime? holdUntil;

  final String id;
  final String phone;
  final String name;
  final String city;
  final String reference;
  DriverStatus status = DriverStatus.signingUp;
  String? rejectReason;
  String? upiId;
  int? dayOff;
  bool dayOffSet = false;
  DateTime? subscriptionUntil;
  DateTime? submittedAt;
  VehicleDetails? vehicle;
  final Map<String, _FakeItem> items = {};
  final List<SubscriptionPayment> payments = [];
}

class _FakeItem {
  ItemState state = ItemState.missing;
  String? reason;
  String? path;
  DateTime? uploadedAt;
  Uint8List? bytes;
}
