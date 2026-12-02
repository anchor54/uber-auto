import 'api.dart';
import 'fake_ride_script.dart';
import 'fares.dart';
import 'models.dart';
import 'schedule.dart';

/// In-memory backend used in demo mode and in every test.
///
/// It plays the same story as the real backend (backend/API.md), on the
/// injected clock, so tests move the clock instead of waiting:
/// * The OTP is always [demoOtp]. The rider is "Priya Sharma".
/// * Creating a series opens round 1 of offers for [roundLength] (15 minutes,
///   as on the backend; demo mode uses 8 seconds). When a round closes, the
///   demo driver Ravi was interested and is picked: the series becomes
///   active with Ravi on every weekday, and two weeks of rides are created.
/// * With the "Woman driver" preference nobody is interested: after 3 rounds
///   the series is `no_driver_found`, so the "No driver yet" path can be
///   tested. So is every request while [driversInterested] is false.
/// * Ride types in [noDriverTypes] have no eligible driver: straight to
///   `no_driver_found`, no rounds.
/// * [closeRound] closes the open round now, whatever the clock says.
/// * An active series has a ride per slot for the next two weeks (flow R2),
///   `assigned` to Ravi. The driver's side is played by hooks:
///   [driverOnMyWay], [moveDriver], [arrive], [start], [end],
///   [driverNoShow], [driverMarksPaid], [driverGivesUp],
///   [anotherDriverPicked], [noDriverFound]. [playNextRide] makes the next
///   ride play itself out on the clock; in demo mode [demoRideAfter] does
///   that on its own, sped up by [rideSpeed]. There is no PIN step.
class FakeRiderApi implements RiderApi {
  FakeRiderApi({
    this.latency = Duration.zero,
    List<RideType>? rideTypes,
    this.roundLength = const Duration(minutes: 15),
    this.driversInterested = true,
    Set<RideType>? noDriverTypes,
    this.demoRideAfter,
    this.rideSpeed = 1,
    DateTime Function()? now,
  })  : rideTypes = rideTypes ?? RideType.values,
        noDriverTypes = noDriverTypes ?? <RideType>{},
        _explicitNow = now != null,
        _now = now ?? DateTime.now;

  static const demoOtp = '123456';

  /// Rounds per request before `no_driver_found`, as on the backend.
  static const maxRounds = 3;

  final Duration latency;

  /// The ride types the config allows for regular rides, in config order.
  final List<RideType> rideTypes;

  /// How long each round of offers stays open.
  final Duration roundLength;

  /// Whether the demo driver says "I'm interested" (unless the rider asked
  /// for a woman driver).
  bool driversInterested;

  /// Ride types with no eligible driver at all.
  final Set<RideType> noDriverTypes;

  /// Demo mode: once the series is active, the next ride starts playing after this long.
  final Duration? demoRideAfter;

  /// How much faster than real time a scripted ride plays.
  final double rideSpeed;
  DateTime Function() _now;
  final bool _explicitNow;

  /// Uses the app's clock, unless the test gave this backend its own.
  void syncClock(DateTime Function() now) {
    if (!_explicitNow) _now = now;
  }


  /// Push tokens registered, for tests.
  final List<String> pushTokens = [];

  /// Every request sent to create or retry a series, for tests.
  final List<CommuteRequest> requests = [];

  RiderProfile? _profile;

  /// Newest last.
  final List<Series> _series = [];
  int _ids = 0;

  /// The latest series, for tests to inspect.
  Series? get series {
    _catchUp();
    return _series.isEmpty ? null : _series.last;
  }

  /// Every series, oldest first.
  List<Series> get allSeries {
    _catchUp();
    return List.unmodifiable(_series);
  }

  Future<void> _wait() => latency == Duration.zero ? Future<void>.value() : Future<void>.delayed(latency);

  /// Demo sessions live as long as this object: a fresh app starts signed out.
  @override
  Future<RiderProfile?> restoreSession() async => _profile;

  @override
  Future<void> sendOtp(String phone) async {
    await _wait();
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(phone)) {
      throw const ApiException('invalid_phone', 'Enter a 10-digit mobile number starting with 6, 7, 8 or 9');
    }
  }

  @override
  Future<RiderProfile> verifyOtp(String phone, String code) async {
    await _wait();
    if (code != demoOtp) {
      throw const ApiException('invalid_code', "That code isn't right. Check the SMS and try again.");
    }
    return _profile = RiderProfile(phone: phone, name: demoRiderName);
  }

  @override
  Future<List<Place>> searchPlaces(String query) async {
    await _wait();
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return demoPlaces;
    return demoPlaces.where((p) => p.title.toLowerCase().contains(q) || p.detail.toLowerCase().contains(q)).toList();
  }

  @override
  Future<List<RideTypeOption>> rideTypeOptions(CommuteRequest request) async {
    await _wait();
    final km = roadKm(request.pickup, request.drop);
    return [for (final t in rideTypes) RideTypeOption(type: t, fare: suggestedFare(t, km))];
  }

  // ---------------------------------------------------------------- R1

  DateTime get _today => dateOnly(_now());

  /// What the backend checks and works out for a request (series.preview).
  SeriesPreview _preview(CommuteRequest r) {
    if (!rideTypes.contains(r.rideType)) {
      throw ApiException('ride_type_not_allowed', '${r.rideType.shortLabel} rides aren\'t available for regular rides here.');
    }
    if (r.slots.isEmpty) throw const ApiException('invalid_request', 'Pick at least one day.');
    final start = r.startDate;
    if (start != null && !dateOnly(start).isAfter(_today)) {
      throw const ApiException('start_too_soon', 'The first ride can be tomorrow at the earliest.');
    }
    final km = roadKm(r.pickup, r.drop);
    final minutes = travelMinutes(r.rideType, km);
    final slots = <SeriesSlot>[];
    for (final s in r.slots) {
      final pickup = s.timing == TimingMode.arriveBy ? pickupForArrival(s.time, minutes) : s.time;
      if (pickup < 0) throw const ApiException('invalid_time', 'That arrival time is too early for this trip.');
      slots.add(SeriesSlot(
        weekday: s.weekday,
        direction: s.direction,
        timing: s.timing,
        arriveByTime: s.timing == TimingMode.arriveBy ? s.time : null,
        pickupTime: pickup,
        estimatedDropTime: pickup + minutes,
      ));
    }
    slots.sort((a, b) => a.weekday != b.weekday ? a.weekday.compareTo(b.weekday) : a.direction.index.compareTo(b.direction.index));
    final days = {for (final s in slots) s.weekday};
    var from = _today;
    if (start != null && dateOnly(start).isAfter(from.add(const Duration(days: 1)))) {
      from = dateOnly(start).subtract(const Duration(days: 1));
    }
    return SeriesPreview(
      rideType: r.rideType,
      distanceKm: (km * 10).round() / 10,
      travelMinutes: minutes,
      startDate: firstRideDate(from, days),
      suggestedFare: suggestedFare(r.rideType, km),
      ridesPerMonth: (slots.length * 30 / 7).round(),
      slots: slots,
    );
  }

  @override
  Future<SeriesPreview> previewSeries(CommuteRequest request) async {
    await _wait();
    return _preview(request);
  }

  SeriesOffer _openRound(int round, DateTime at) {
    _ids++;
    return SeriesOffer(id: 'of_$_ids', round: round, status: OfferStatus.open, openedAt: at, expiresAt: at.add(roundLength));
  }

  SeriesOffer _closed(SeriesOffer o, OfferOutcome outcome) =>
      SeriesOffer(id: o.id, round: o.round, status: OfferStatus.closed, openedAt: o.openedAt, expiresAt: o.expiresAt, outcome: outcome);

  /// A request goes out: round 1, or no rounds at all when nobody is eligible.
  Series _request(Series s) {
    if (noDriverTypes.contains(s.rideType)) return s.copyWith(status: SeriesStatus.noDriverFound, clearOffer: true);
    return s.copyWith(status: SeriesStatus.findingDriver, offer: _openRound(1, _now()));
  }

  @override
  Future<Series> createSeries(CommuteRequest request) async {
    await _wait();
    final p = _preview(request);
    requests.add(request);
    _ids++;
    final s = Series(
      id: 'sr_$_ids',
      status: SeriesStatus.findingDriver,
      rideType: request.rideType,
      preferences: {...request.preferences},
      pickup: request.pickup,
      drop: request.drop,
      startDate: p.startDate,
      distanceKm: p.distanceKm,
      travelMinutes: p.travelMinutes,
      suggestedFare: p.suggestedFare,
      usualPayment: request.usualPayment,
      requestedAt: _now(),
      slots: [for (final (i, slot) in p.slots.indexed) _withId(slot, 'sl_${_ids}_$i')],
      version: 0,
    );
    final created = _request(s);
    _series.add(created);
    return created;
  }

  SeriesSlot _withId(SeriesSlot s, String id) => SeriesSlot(
        id: id,
        weekday: s.weekday,
        direction: s.direction,
        timing: s.timing,
        arriveByTime: s.arriveByTime,
        pickupTime: s.pickupTime,
        estimatedDropTime: s.estimatedDropTime,
        driver: s.driver,
        active: s.active,
      );

  int _indexOf(String id) {
    final i = _series.indexWhere((s) => s.id == id);
    if (i < 0) throw const ApiException('not_found', 'No such series');
    return i;
  }

  @override
  Future<Series> getSeries(String id) async {
    await _wait();
    _catchUp();
    return _series[_indexOf(id)];
  }

  @override
  Future<List<Series>> listSeries() async {
    await _wait();
    _catchUp();
    return _series.reversed.toList();
  }

  @override
  Future<void> cancelRequest(String id) async {
    await _wait();
    _catchUp();
    final i = _indexOf(id);
    final s = _series[i];
    switch (s.status) {
      case SeriesStatus.ended:
        return;
      case SeriesStatus.findingDriver:
      case SeriesStatus.noDriverFound:
        final o = s.offer;
        _series[i] = s.copyWith(
          status: SeriesStatus.ended,
          offer: o != null && o.status != OfferStatus.closed ? _closed(o, OfferOutcome.cancelled) : o,
        );
      case SeriesStatus.active:
      case SeriesStatus.paused:
        final driver = s.slots.map((x) => x.driver).whereType<Driver>().firstOrNull;
        throw ApiException(
          'already_assigned',
          '${driver?.firstName ?? 'A driver'} was just assigned.',
          state: s,
        );
    }
  }

  @override
  Future<Series> retrySeries(String id, {CommuteRequest? changes}) async {
    await _wait();
    _catchUp();
    final i = _indexOf(id);
    final s = _series[i];
    if (s.status != SeriesStatus.noDriverFound) {
      throw ApiException('not_retryable', 'This request is not waiting for a retry.', state: s);
    }
    final base = s.toRequest();
    final r = changes ?? base;
    requests.add(r);
    final p = _preview(r);
    final next = _request(s.copyWith(
      rideType: r.rideType,
      preferences: {...r.preferences},
      usualPayment: r.usualPayment,
      startDate: p.startDate,
      suggestedFare: p.suggestedFare,
      travelMinutes: p.travelMinutes,
      distanceKm: p.distanceKm,
      slots: [for (final (j, slot) in p.slots.indexed) _withId(slot, '${s.id}_r${s.version}_$j')],
    ));
    _series[i] = next;
    return next;
  }

  /// Closes every open round now, as if its window had passed: the pick runs.
  void closeRound() {
    final now = _now();
    for (var i = 0; i < _series.length; i++) {
      final s = _series[i];
      final o = s.offer;
      if (s.status != SeriesStatus.findingDriver || o == null || o.status != OfferStatus.open) continue;
      if (o.expiresAt.isAfter(now)) {
        _series[i] = s.copyWith(
          offer: SeriesOffer(id: o.id, round: o.round, status: o.status, openedAt: o.openedAt, expiresAt: now),
        );
      }
    }
    _catchUp();
  }

  /// Runs the sweep: closes rounds whose window has passed and picks.
  void _catchUp() {
    final now = _now();
    for (var i = 0; i < _series.length; i++) {
      var s = _series[i];
      while (s.status == SeriesStatus.findingDriver) {
        final o = s.offer;
        if (o == null || o.status != OfferStatus.open || o.expiresAt.isAfter(now)) break;
        if (_someoneInterested(s)) {
          final ravi = demoDriverFor(s.rideType).withPhone(demoDriverPhone);
          s = s.copyWith(
            status: SeriesStatus.active,
            offer: _closed(o, OfferOutcome.assigned),
            slots: [for (final slot in s.slots) slot.withDriver(ravi)],
          );
          _series[i] = s;
          _seriesActive(s);
        } else if (o.round < maxRounds) {
          s = s.copyWith(offer: _openRound(o.round + 1, o.expiresAt));
        } else {
          s = s.copyWith(status: SeriesStatus.noDriverFound, offer: _closed(o, OfferOutcome.noFit));
        }
      }
      _series[i] = s;
    }
  }

  bool _someoneInterested(Series s) => driversInterested && !s.preferences.contains(RidePreference.womanDriver);

  @override
  Future<HomeData> home() async {
    await _wait();
    _catchUp();
    return HomeData(
      profile: _profile ?? const RiderProfile(phone: '', name: demoRiderName),
      series: [for (final s in _series.reversed) if (s.status != SeriesStatus.ended) s],
    );
  }

  // ---------------------------------------------------------------- flow R2

  /// Rides by id. Only the hooks below and the demo script move them.
  final Map<String, Ride> _rides = {};

  /// The driver's latest position per ride, and when it was sent.
  final Map<String, (GeoPoint, DateTime)> _positions = {};
  String? _scriptedRideId;
  FakeRideScript? _script;

  /// Every "I'm running late" the rider sent, by ride id (tests).
  final List<String> lateNotices = [];

  /// Creates two weeks of rides, as the backend's generation does when a
  /// driver is picked: `assigned`, with the slot's driver.
  void _seriesActive(Series s) {
    final today = _today;
    var day = s.startDate.isAfter(today) ? s.startDate : today;
    final last = today.add(const Duration(days: 14));
    while (!day.isAfter(last)) {
      for (final slot in s.slots) {
        if (slot.weekday != day.weekday || !slot.active) continue;
        final out = slot.direction == RideDirection.outbound;
        _addRide(s, slot, day, out ? s.pickup : s.drop, out ? s.drop : s.pickup);
      }
      day = DateTime(day.year, day.month, day.day + 1);
    }
    final after = demoRideAfter;
    if (after != null) playNextRide(at: _now().add(after), speed: rideSpeed);
  }

  void _addRide(Series s, SeriesSlot slot, DateTime day, Place pickup, Place drop) {
    final minute = slot.pickupTime;
    final pickupAt = DateTime(day.year, day.month, day.day, minute ~/ 60, minute % 60);
    if (!pickupAt.isAfter(_now())) return;
    final id = 'ride_${s.id}_${dateKey(day)}_${slot.direction.name}';
    _rides[id] = Ride(
      id: id,
      seriesId: s.id,
      date: day,
      direction: slot.direction,
      status: RideStatus.assigned,
      pickup: pickup,
      drop: drop,
      pickupAt: pickupAt,
      dropAt: pickupAt.add(Duration(minutes: s.travelMinutes)),
      travelMinutes: s.travelMinutes,
      distanceKm: s.distanceKm,
      fare: s.suggestedFare,
      rideType: s.rideType,
      usualPayment: s.usualPayment,
      driver: slot.driver ?? demoDriverFor(s.rideType).withPhone(demoDriverPhone),
      onMyWayOpensAt: pickupAt.subtract(const Duration(minutes: 60)),
      setsOffBy: pickupAt.subtract(const Duration(minutes: 15)),
    );
  }

  static String dateKey(DateTime d) =>
      '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';

  /// Makes the next assigned ride play itself out from [at] (default now):
  /// it becomes today's ride, the driver taps On my way at [at] and the rest
  /// follows the script. For demo mode and tests.
  void playNextRide({
    DateTime? at,
    double? speed,
    FakeRideOutcome outcome = FakeRideOutcome.completed,
  }) {
    final next = _sorted().where((r) => r.status == RideStatus.assigned).firstOrNull;
    if (next == null) return;
    final script = FakeRideScript(
      departAt: at ?? _now(),
      pickup: next.pickup,
      drop: next.drop,
      tripMinutes: next.travelMinutes,
      speed: speed ?? rideSpeed,
      outcome: outcome,
    );
    final pickupAt = script.pickupAt;
    _rides.remove(next.id);
    final id = 'ride_demo_${dateKey(pickupAt)}_${next.direction.name}';
    _rides[id] = Ride(
      id: id,
      seriesId: next.seriesId,
      date: dateOnly(pickupAt),
      direction: next.direction,
      status: RideStatus.assigned,
      pickup: next.pickup,
      drop: next.drop,
      pickupAt: pickupAt,
      dropAt: script.endAt,
      travelMinutes: next.travelMinutes,
      distanceKm: next.distanceKm,
      fare: next.fare,
      rideType: next.rideType,
      usualPayment: next.usualPayment,
      driver: next.driver,
      onMyWayOpensAt: script.departAt.subtract(const Duration(minutes: 1)),
      setsOffBy: script.departAt,
    );
    _scriptedRideId = id;
    _script = script;
  }

  /// The sweeper's On my way check: an `assigned` ride with no On my way by
  /// pickup − 15 minutes goes to `needs_driver` ("Finding another driver");
  /// found only after pickup (an outage): `failed`, `missed_by_outage`. The
  /// demo's scripted ride plays its own driver and is left alone.
  void _onMyWayCheck() {
    final now = _now();
    for (final e in _rides.entries.toList()) {
      final r = e.value;
      if (r.status != RideStatus.assigned || e.key == _scriptedRideId) continue;
      if (now.isBefore(r.pickupAt.subtract(const Duration(minutes: 15)))) continue;
      _rides[e.key] = now.isBefore(r.pickupAt)
          ? r.copyWith(status: RideStatus.needsDriver, clearDriver: true)
          : r.copyWith(status: RideStatus.failed, failedAt: now, failReason: 'missed_by_outage', clearDriver: true);
    }
  }

  /// Applies the demo script, if one is playing, and the On my way check.
  void _runScript() {
    _onMyWayCheck();
    final script = _script;
    final id = _scriptedRideId;
    if (script == null || id == null) return;
    final r = _rides[id];
    if (r == null) return;
    final now = _now();
    _rides[id] = script.apply(r, now);
    final at = _rides[id]!.status == RideStatus.onTheWay ? script.driverAt(now) : null;
    if (at != null) {
      _positions[id] = (at, now);
    } else if (_rides[id]!.status != RideStatus.onTheWay) {
      _positions.remove(id);
    }
  }

  static PaymentStatus _paymentStatus(Ride r) {
    final d = r.driverPaidMark;
    final rider = r.riderPaidMark;
    if (d == DriverPaymentMark.notPaid) return rider == null ? PaymentStatus.unpaid : PaymentStatus.disputed;
    if (d != null) return PaymentStatus.paid;
    if (rider != null) return PaymentStatus.paidByRider;
    return PaymentStatus.unmarked;
  }

  /// The ride as the backend would send it: worked-out fields filled in.
  Ride _view(Ride r) {
    DateTime? noShowOpens;
    if (r.status == RideStatus.onTheWay && r.pickedUpAt == null) {
      final arrived = r.arrivedAt;
      final from = arrived != null && arrived.isAfter(r.pickupAt) ? arrived : r.pickupAt;
      noShowOpens = from.add(const Duration(minutes: 10));
    }
    final x = r.copyWith(paymentStatus: _paymentStatus(r), noShowOpensAt: noShowOpens);
    return x.copyWith(stateLabel: x.chipLabel);
  }

  List<Ride> _sorted() {
    _runScript();
    return [for (final r in _rides.values) _view(r)]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
  }

  Ride _find(String id) {
    _runScript();
    final r = _rides[id];
    if (r == null) throw const ApiException('not_found', 'No such ride.');
    return _view(r);
  }

  ApiException _conflict(String code, String message, String id) => ApiException(code, message, state: _find(id));

  @override
  Future<List<Ride>> nextRides() async {
    await _wait();
    _catchUp();
    final now = _now();
    final hourAgo = now.subtract(const Duration(hours: 1));
    final out = <Ride>[];
    for (final s in _series) {
      if (s.status != SeriesStatus.active && s.status != SeriesStatus.paused) continue;
      final pick = _sorted().where((r) {
        if (r.seriesId != s.id) return false;
        final overAt = r.completedAt ?? r.noShowAt ?? r.failedAt;
        return r.status == RideStatus.onTheWay ||
            (r.status != RideStatus.cancelled && r.pickupAt.isAfter(now)) ||
            (overAt != null && overAt.isAfter(hourAgo));
      }).firstOrNull;
      if (pick != null) out.add(pick);
    }
    return out;
  }

  @override
  Future<List<Ride>> rides({DateTime? from, int days = 14}) async {
    await _wait();
    _catchUp();
    final start = dateOnly(from ?? _now());
    final end = start.add(Duration(days: days));
    return [
      for (final r in _sorted())
        if (!r.date.isBefore(start) && r.date.isBefore(end)) r,
    ];
  }

  @override
  Future<Ride> ride(String id) async {
    await _wait();
    return _find(id);
  }

  @override
  Future<LiveRide> live(String id) async {
    await _wait();
    final r = _find(id);
    final now = _now();
    final pos = r.status == RideStatus.onTheWay ? _positions[id] : null;
    if (pos == null) return LiveRide(ride: r);
    final (at, recorded) = pos;
    final age = now.difference(recorded).inSeconds;
    final to = r.pickedUpAt == null ? r.pickup : r.drop;
    final km = haversineKm(at.lat, at.lng, to.lat, to.lng) * roadFactor;
    final eta = travelMinutes(r.rideType, km) < 1 ? 1 : travelMinutes(r.rideType, km);
    return LiveRide(
      ride: r,
      position: at,
      positionAgeSeconds: age < 0 ? 0 : age,
      stale: age > 60,
      etaMinutes: eta,
      arrivalAt: now.add(Duration(minutes: eta)),
    );
  }

  @override
  Future<void> runningLate(String id) async {
    await _wait();
    final r = _find(id);
    if (r.lateNoticeAt != null) throw _conflict('already_sent', 'You already told ${r.driverFirstName}.', id);
    if (r.status != RideStatus.onTheWay || r.pickedUpAt != null) {
      throw _conflict('wrong_status', 'You can only send this while your driver is on the way.', id);
    }
    _rides[id] = _rides[id]!.copyWith(lateNoticeAt: _now());
    lateNotices.add(id);
  }

  @override
  Future<Ride> markPaid(String id, PaymentMethod mark) async {
    await _wait();
    final r = _find(id);
    if (r.status != RideStatus.completed) throw _conflict('not_completed', 'Mark the payment once the ride has ended.', id);
    _rides[id] = _rides[id]!.copyWith(riderPaidMark: mark);
    return _find(id);
  }

  @override
  Future<Ride> rate(String id, {required int stars, List<String> tags = const [], String? note}) async {
    final rating = RideRating(stars: stars, tags: tags, note: note);
    await _wait();
    final r = _find(id);
    if (r.status != RideStatus.completed) throw _conflict('not_completed', 'Rate the ride once it has ended.', id);
    if (r.riderStars != null) throw _conflict('already_rated', 'You already rated this ride.', id);
    if (rating.stars < 1 || rating.stars > 5) throw const ApiException('bad_stars', 'Choose 1 to 5 stars.');
    final trimmed = rating.note?.trim();
    _rides[id] = _rides[id]!.copyWith(
      riderStars: rating.stars,
      riderTags: rating.tags,
      riderNote: trimmed == null || trimmed.isEmpty ? null : trimmed,
    );
    return _find(id);
  }

  // ---- hooks that play the driver's side (tests and demos) ----
  //
  // Each acts on [rideId], else on the rider's next ride (the first of
  // rides.next), and only changes the backend: the app sees it at its next
  // read. Times are the shared clock's now.

  /// The next ride the hooks act on by default: the first of rides.next.
  String? get nextRideId {
    _runScript();
    final now = _now();
    final hourAgo = now.subtract(const Duration(hours: 1));
    for (final s in _series) {
      if (s.status != SeriesStatus.active && s.status != SeriesStatus.paused) continue;
      final pick = _sorted().where((r) {
        if (r.seriesId != s.id) return false;
        final overAt = r.completedAt ?? r.noShowAt ?? r.failedAt;
        return r.status == RideStatus.onTheWay ||
            (r.status != RideStatus.cancelled && r.pickupAt.isAfter(now)) ||
            (overAt != null && overAt.isAfter(hourAgo));
      }).firstOrNull;
      if (pick != null) return pick.id;
    }
    return null;
  }

  /// Every ride, in pickup order (tests).
  List<Ride> get allRides => _sorted();

  String _target(String? id) {
    final t = id ?? nextRideId;
    if (t == null || !_rides.containsKey(t)) throw StateError('No ride for the driver to act on');
    return t;
  }

  Ride _set(String id, Ride r) {
    _rides[id] = r;
    return _find(id);
  }

  /// The driver taps On my way: `on_the_way`, his position about 2 km from
  /// the pickup, recorded now.
  Ride driverOnMyWay({String? rideId}) {
    final id = _target(rideId);
    final r = _rides[id]!;
    final now = _now();
    _positions[id] = (GeoPoint(r.pickup.lat + 0.018, r.pickup.lng), now);
    return _set(id, r.copyWith(status: RideStatus.onTheWay, onTheWayAt: now));
  }

  /// The driver's phone sends a position (ride.location).
  void moveDriver(GeoPoint at, {String? rideId, DateTime? recordedAt}) {
    _positions[_target(rideId)] = (at, recordedAt ?? _now());
  }

  /// I've arrived: the position is at the pickup.
  Ride arrive({String? rideId}) {
    final id = _target(rideId);
    final r = _rides[id]!;
    _positions[id] = (GeoPoint(r.pickup.lat, r.pickup.lng), _now());
    return _set(id, r.copyWith(arrivedAt: _now()));
  }

  /// Start ride (no PIN): the rider is in.
  Ride start({String? rideId}) {
    final id = _target(rideId);
    final r = _rides[id]!;
    return _set(id, r.copyWith(arrivedAt: r.arrivedAt ?? _now(), pickedUpAt: _now()));
  }

  /// End ride: `completed`.
  Ride end({String? rideId}) {
    final id = _target(rideId);
    _positions.remove(id);
    return _set(id, _rides[id]!.copyWith(status: RideStatus.completed, completedAt: _now()));
  }

  /// Mark no-show and leave: `rider_no_show`.
  Ride driverNoShow({String? rideId}) {
    final id = _target(rideId);
    _positions.remove(id);
    return _set(id, _rides[id]!.copyWith(status: RideStatus.riderNoShow, noShowAt: _now()));
  }

  /// The driver's payment mark (D3.6).
  Ride driverMarksPaid(DriverPaymentMark mark, {String? rideId}) {
    final id = _target(rideId);
    return _set(id, _rides[id]!.copyWith(driverPaidMark: mark));
  }

  /// Can't do this ride: `needs_driver` ("Finding another driver").
  Ride driverGivesUp({String? rideId}) {
    final id = _target(rideId);
    return _set(id, _rides[id]!.copyWith(status: RideStatus.needsDriver, clearDriver: true));
  }

  /// The one-ride offer found another driver: `assigned` again.
  Ride anotherDriverPicked({String? rideId, Driver? driver}) {
    final id = _target(rideId);
    final r = _rides[id]!;
    return _set(
      id,
      r.copyWith(
        status: RideStatus.assigned,
        driver: driver ??
            Driver(id: 'd_suresh', name: 'Suresh Babu', vehicle: 'Yellow auto · 3 seats', plate: 'KA 01 CD 5678', rating: 4.7, upiId: 'suresh@okicici', phone: '9000000204', rideType: r.rideType),
      ),
    );
  }

  /// No driver in time: `failed`, `no_driver` ("No driver found").
  Ride noDriverFound({String? rideId}) {
    final id = _target(rideId);
    return _set(id, _rides[id]!.copyWith(status: RideStatus.failed, failedAt: _now(), failReason: 'no_driver', clearDriver: true));
  }

  /// The rider skipped it (as R3 will do it): `skipped`.
  Ride skipRide({String? rideId}) {
    final id = _target(rideId);
    return _set(id, _rides[id]!.copyWith(status: RideStatus.skipped));
  }

  @override
  Future<void> registerDevice(String pushToken, String platform) async {
    await _wait();
    pushTokens.add(pushToken);
  }
}

/// The demo rider, as in the backend's spec seed.
const demoRiderName = 'Priya Sharma';

/// The demo driver's number, shared once he is picked.
const demoDriverPhone = '9000000201';

const demoPlaces = <Place>[
  Place(id: 'home', title: 'Home', detail: '14th Main, HSR Layout', lat: 12.9121, lng: 77.6446),
  Place(id: 'etv', title: 'Embassy Tech Village', detail: 'Gate 3', lat: 12.9406, lng: 77.6964),
  Place(id: 'koramangala', title: 'Koramangala', detail: 'Koramangala, Bengaluru', lat: 12.9352, lng: 77.6245),
  Place(id: 'whitefield', title: 'Whitefield', detail: 'Whitefield, Bengaluru', lat: 12.9698, lng: 77.7178),
  Place(id: 'manyata', title: 'Manyata Tech Park', detail: 'Hebbal', lat: 13.0475, lng: 77.6203),
  Place(id: 'itpl', title: 'ITPL', detail: 'Whitefield', lat: 12.9866, lng: 77.7378),
  Place(id: 'forum', title: 'Forum Mall', detail: 'Koramangala', lat: 12.9346, lng: 77.6113),
  Place(id: 'indiranagar', title: 'Indiranagar Metro', detail: '100 Feet Road', lat: 12.9784, lng: 77.6408),
  Place(id: 'airport', title: 'Kempegowda Airport', detail: 'Terminal 2', lat: 13.1989, lng: 77.7068),
];

/// Ravi, the demo driver who takes every request, in a vehicle of [type].
Driver demoDriverFor(RideType type) {
  final (vehicle, plate) = switch (type) {
    RideType.bike => ('Black Splendor · helmet', 'KA 51 EX 2210'),
    RideType.auto => ('Green auto · 3 seats', 'KA 05 AB 1234'),
    RideType.cabHatchback => ('Grey Swift · AC · 4 seats', 'KA 03 MB 5521'),
    RideType.cabSedan => ('White Dzire · AC · 4 seats', 'KA 01 AB 1234'),
    RideType.cabSuv => ('White Ertiga · AC · 6 seats', 'KA 01 MP 8890'),
  };
  return Driver(
    id: 'd_ravi',
    name: 'Ravi Kumar',
    vehicle: vehicle,
    plate: plate,
    rating: 4.9,
    upiId: 'ravi.kumar@okbank',
    rideType: type,
  );
}
