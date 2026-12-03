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
/// * R6 one-time rides: quote, book (now or 1 hour to 7 days later), retry
///   and cancel with the backend's rules; 30-second (now) or 5-minute
///   (later) rounds, the demo driver picked when a round closes. Hooks:
///   [oneTimeDriverFound], [noneNearby], [setOneTimeEnabled]; types in
///   [noDriverTypes] are "None nearby" now.
/// * R5 account and ending: account, ride history (this month and the 5
///   before; paid marks for 7 days after a ride), usual payment, the end
///   preview, end with a last ride or now, Keep my commute and sign out,
///   with the backend's rules. A scheduled end turns into `ended` at the
///   first read after its last ride's date. Hooks: [addPastRide] puts a
///   finished ride in history; [signedOutTokens] records sign-outs.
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
    this.oneTimeRidesEnabled = true,
    this.oneTimeRound = const Duration(seconds: 30),
    this.oneTimeLaterRound = const Duration(minutes: 5),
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
  Future<RiderProfile?> restoreSession() async => _profile == null ? null : _profileView;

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
    _profile = RiderProfile(phone: phone, name: demoRiderName);
    return _profileView;
  }

  /// The signed-in rider with the one-time rides switch as it is now.
  RiderProfile get _profileView => RiderProfile(
        phone: _profile?.phone ?? '',
        name: _profile?.name ?? demoRiderName,
        oneTimeRidesEnabled: oneTimeRidesEnabled,
      );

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
    _closeSlotOffers(now);
    _pauseStatus();
    _endSeriesSweep();
  }

  bool _someoneInterested(Series s) => driversInterested && !s.preferences.contains(RidePreference.womanDriver);

  @override
  Future<HomeData> home() async {
    await _wait();
    _catchUp();
    return HomeData(
      profile: _profileView,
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
    final r = _makeRide(s, slot, day);
    if (r != null) _rides[r.id] = r;
  }

  /// The ride generation makes for [slot] on [day]: `assigned` with the
  /// slot's driver (`needs_driver` while a slot offer looks for one),
  /// `skipped` (pause) inside a pause. Null once its pickup has passed.
  Ride? _makeRide(Series s, SeriesSlot slot, DateTime day) {
    final minute = slot.pickupTime;
    final pickupAt = DateTime(day.year, day.month, day.day, minute ~/ 60, minute % 60);
    if (!pickupAt.isAfter(_now())) return null;
    final out = slot.direction == RideDirection.outbound;
    final id = 'ride_${s.id}_${dateKey(day)}_${slot.direction.name}';
    final driver = slot.findingDriver ? null : (slot.driver ?? demoDriverFor(s.rideType).withPhone(demoDriverPhone));
    final paused = _livePauses(s.id).any((p) => p.covers(day));
    return Ride(
      id: id,
      seriesId: s.id,
      date: dateOnly(day),
      direction: slot.direction,
      status: paused ? RideStatus.skipped : (driver == null ? RideStatus.needsDriver : RideStatus.assigned),
      skipReason: paused ? SkipReason.pause : null,
      pickup: out ? s.pickup : s.drop,
      drop: out ? s.drop : s.pickup,
      pickupAt: pickupAt,
      dropAt: pickupAt.add(Duration(minutes: s.travelMinutes)),
      travelMinutes: s.travelMinutes,
      distanceKm: s.distanceKm,
      fare: s.suggestedFare,
      rideType: s.rideType,
      usualPayment: s.usualPayment,
      driver: paused ? null : driver,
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
      if (now.isBefore(r.pickupAt)) _reasons[e.key] = ('no_on_my_way', r.driver?.firstName ?? 'Your driver');
      _rides[e.key] = now.isBefore(r.pickupAt)
          ? r.copyWith(status: RideStatus.needsDriver, clearDriver: true)
          : r.copyWith(status: RideStatus.failed, failedAt: now, failReason: 'missed_by_outage', clearDriver: true);
    }
  }

  /// Applies the demo script, if one is playing, and the On my way check.
  void _runScript() {
    _oneTimeSweep();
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
    final x = _oneTimeView(_cover(r.copyWith(paymentStatus: _paymentStatus(r), noShowOpensAt: noShowOpens)));
    return x.copyWith(stateLabel: x.chipLabel);
  }

  /// R4's fields, as the backend works them out: the slot's regular driver,
  /// whether the ride's driver covers for them, the reason line while a
  /// driver is needed, whether an offer is running, and the regular's next
  /// ride of the series.
  Ride _cover(Ride r) {
    final s = _series.where((x) => x.id == r.seriesId).firstOrNull;
    final regular = s?.slotFor(r.date.weekday, r.direction)?.driver;
    final d = r.driver;
    final isCover = d != null && regular != null && d.id != regular.id;
    final waiting = r.status == RideStatus.needsDriver || r.status == RideStatus.failed;
    final why = _reasons[r.id];
    String? line;
    if (waiting && why != null) {
      final (reason, prev) = why;
      final day = weekdayLong(r.date.weekday);
      line = switch (reason) {
        'leave' => '$prev is off on $day',
        'gave_up' => "$prev can't make this ride",
        'no_on_my_way' => "$prev hasn't started yet",
        'rider_change' => "Your new time doesn't fit $prev's day",
        'slot_released' => '$prev has stopped driving you on ${day}s',
        'day_off_change' => "$prev's day off is now $day",
        _ => null,
      };
    }
    DateTime? back;
    if (regular != null && (isCover || waiting)) {
      for (final x in _rides.values) {
        if (x.seriesId != r.seriesId || !x.date.isAfter(r.date) || x.driver?.id != regular.id) continue;
        if (x.status != RideStatus.assigned && x.status != RideStatus.onTheWay) continue;
        if (back == null || x.date.isBefore(back)) back = x.date;
      }
    }
    return r.copyWith(
      isCover: isCover,
      finding: r.status == RideStatus.needsDriver && !_noOffer.contains(r.id),
      needsDriverReason: why?.$1,
      reasonLine: line,
      clearReasonLine: line == null,
      regularDriver: regular,
      regularDriverNextDate: back,
      clearRegularDriverNextDate: back == null,
    );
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
        if (r.seriesId != s.id || _dismissed.contains(r.id)) return false;
        final overAt = r.completedAt ?? r.noShowAt ?? r.failedAt;
        return r.status == RideStatus.onTheWay ||
            (r.status != RideStatus.cancelled && r.pickupAt.isAfter(now)) ||
            (overAt != null && overAt.isAfter(hourAgo));
      }).firstOrNull;
      if (pick != null) out.add(pick);
    }
    out.addAll(_oneTimeNext(now));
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
    if (!_paidMarkOpen(r, _now())) {
      throw _conflict('too_late', 'Rides can be marked paid for 7 days. This one stays not marked.', id);
    }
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
        if (r.seriesId != s.id || _dismissed.contains(r.id)) return false;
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
  Ride driverGivesUp({String? rideId}) => driverCantMakeIt(rideId);

  // ---- R4: the driver can't make it, covers, no driver found ----

  /// Why each ride needed a driver, and the driver it was taken from.
  final Map<String, (String, String)> _reasons = {};

  /// R4.3: failed rides the rider said "Got it" to (rides.next skips them).
  final Set<String> _dismissed = {};

  @override
  Future<void> dismissRide(String rideId) async {
    await _wait();
    _dismissed.add(rideId);
  }

  /// Rides waiting with no offer running (a slot with no driver yet).
  final Set<String> _noOffer = {};

  Ride _needsDriver(String id, String reason) {
    final r = _rides[id]!;
    _reasons[id] = (reason, r.driver?.firstName ?? 'Your driver');
    _noOffer.remove(id);
    return _set(id, r.copyWith(status: RideStatus.needsDriver, clearDriver: true));
  }

  /// The regular driver taps "Can't do this ride" (R4.1, reason `gave_up`):
  /// `needs_driver`, "{driver} can't make this ride", a one-ride offer runs.
  Ride driverCantMakeIt([String? rideId]) => _needsDriver(_target(rideId), 'gave_up');

  /// The regular driver takes time off from [from] to [to] (default: that
  /// day): each of their rides on those dates is `needs_driver` with
  /// "{driver} is off on {day}" (R4.1, reason `leave`).
  List<Ride> driverTakesLeave(DateTime from, [DateTime? to]) {
    final f = dateOnly(from);
    final t = dateOnly(to ?? from);
    final out = <Ride>[];
    for (final e in _rides.entries.toList()) {
      final r = e.value;
      if (r.status != RideStatus.assigned || r.date.isBefore(f) || r.date.isAfter(t)) continue;
      if (!r.pickupAt.isAfter(_now().add(const Duration(minutes: 15)))) continue;
      out.add(_needsDriver(e.key, 'leave'));
    }
    return out;
  }

  /// The one-ride offer picked a cover (R4.2): `assigned` to [name] (Suresh
  /// by default, in his auto), `is_cover`, the regular driver back on their
  /// next ride.
  Ride coverPicked([String? rideId, String name = 'Suresh Babu']) {
    final id = _target(rideId);
    final r = _rides[id]!;
    final base = demoCoverDriver(r.rideType);
    final first = name.split(' ').first.toLowerCase();
    final cover = Driver(
      id: first == 'suresh' ? base.id : 'd_$first',
      name: name,
      vehicle: base.vehicle,
      plate: base.plate,
      rating: base.rating,
      upiId: base.upiId,
      phone: base.phone,
      rideType: r.rideType,
    );
    _noOffer.remove(id);
    return _set(id, r.copyWith(status: RideStatus.assigned, driver: cover));
  }

  /// Three rounds and nobody fitted (R4.3): `failed`, `no_driver` ("No
  /// driver found", make your own way).
  Ride noCover([String? rideId]) {
    final id = _target(rideId);
    if (!_reasons.containsKey(id)) _reasons[id] = ('gave_up', _rides[id]!.driver?.firstName ?? 'Your driver');
    return _set(id, _rides[id]!.copyWith(status: RideStatus.failed, failedAt: _now(), failReason: 'no_driver', clearDriver: true));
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
    return _set(id, _rides[id]!.copyWith(status: RideStatus.skipped, skipReason: SkipReason.rider, riderChanged: true));
  }

  // ---------------------------------------------------------------- flow R3
  //
  // Skip, change and pause with the backend's rules (backend/API.md, "Skip,
  // change and pause"): the 1-hour cutoff on the shared clock, all-or-nothing
  // skips, the fit check against the demo driver's day, needs_confirmation
  // before a ride or weekday goes to another driver, one pause at a time.

  /// The demo driver's weekly day off (ISO weekday; null: none). Ravi's is Sunday.
  int? driverDayOff = 7;

  /// The demo driver's other regular work, per ISO weekday, as (pickup,
  /// drop-off) in minutes after midnight. As in the spec, Ravi drives Ankit
  /// at 09:50 every weekday (until 10:30), [otherRideTravel] minutes away.
  final Map<int, List<(int, int)>> driverOtherRides = {
    for (var d = 1; d <= 5; d++) d: [(590, 630)],
  };

  /// Travel between the rider's rides and the driver's other work, in minutes.
  int otherRideTravel = 14;

  /// The gap the fit check keeps after travel, as on the backend.
  static const fitBuffer = 10;

  /// Extra work the driver took on single dates (a cover ride), by date key.
  final Map<String, List<(int, int)>> _extraWork = {};

  /// Pauses per series, oldest first.
  final Map<String, List<SeriesPause>> _pauses = {};

  /// Open slot offers: (series id, slot id) → (round, closes at).
  final Map<(String, String), (int, DateTime)> _slotOffers = {};

  /// The driver takes another ride on [date] from [from] to [to] (minutes
  /// after midnight), e.g. a cover ride, so undoing a skip or ending a pause
  /// may no longer fit (tests).
  void driverTakesRide(DateTime date, int from, int to) =>
      (_extraWork[dateKey(date)] ??= []).add((from, to));

  /// The demo driver takes another ride from [pickupAt] to [dropAt] (same
  /// day): a ride of ours overlapping it, with the 10-minute buffer, no
  /// longer fits (tests).
  void addCoverRide(DateTime pickupAt, DateTime dropAt) => driverTakesRide(
        dateOnly(pickupAt),
        pickupAt.hour * 60 + pickupAt.minute,
        sameDay(pickupAt, dropAt) ? dropAt.hour * 60 + dropAt.minute : 1440,
      );

  /// Closes every open slot offer now, as if its window had passed.
  void closeSlotOffers() {
    final now = _now();
    for (final k in _slotOffers.keys.toList()) {
      _slotOffers[k] = (_slotOffers[k]!.$1, now);
    }
    _catchUp();
  }

  /// The pauses of series [seriesId] (tests).
  List<SeriesPause> pausesOf(String seriesId) => List.unmodifiable(_pauses[seriesId] ?? const []);

  Iterable<SeriesPause> _livePauses(String seriesId) => (_pauses[seriesId] ?? const <SeriesPause>[]).where((p) => p.isLive);

  SeriesPause? _livePause(String seriesId) => _livePauses(seriesId).firstOrNull;

  /// The sweeper's pause_status: a pause covering today runs and the series
  /// is `paused`; once it is over, `ended` and the series `active` again.
  void _pauseStatus() {
    final today = _today;
    for (var i = 0; i < _series.length; i++) {
      final s = _series[i];
      final list = _pauses[s.id];
      if (list == null) continue;
      for (var j = 0; j < list.length; j++) {
        final p = list[j];
        if (!p.isLive) continue;
        final status = today.isBefore(p.from)
            ? PauseStatus.scheduled
            : (today.isBefore(p.backOn) ? PauseStatus.running : PauseStatus.ended);
        if (status != p.status) list[j] = p.copyWith(status: status);
      }
      _syncSeries(i);
    }
  }

  /// The series' status and `pause` as the pauses say.
  void _syncSeries(int i) {
    final s = _series[i];
    final live = _livePause(s.id);
    var status = s.status;
    if (status == SeriesStatus.active && live != null && live.isRunning) status = SeriesStatus.paused;
    if (status == SeriesStatus.paused && (live == null || !live.isRunning)) status = SeriesStatus.active;
    final p = s.pause;
    final same = status == s.status &&
        ((p == null && live == null) ||
            (p != null && live != null && p.id == live.id && p.status == live.status && p.backOn == live.backOn));
    if (same) return;
    _series[i] = s.copyWith(status: status, pause: live, clearPause: live == null);
  }

  /// The slot offers' close: Suresh becomes the weekday's regular driver
  /// (while drivers are interested) and takes its waiting rides; after 3
  /// empty rounds the slot keeps no driver and its rides stay waiting.
  void _closeSlotOffers(DateTime now) {
    for (final e in _slotOffers.entries.toList()) {
      final (seriesId, slotId) = e.key;
      final (round, closes) = e.value;
      if (closes.isAfter(now)) continue;
      final i = _series.indexWhere((x) => x.id == seriesId);
      if (i < 0) {
        _slotOffers.remove(e.key);
        continue;
      }
      final s = _series[i];
      final slot = s.slots.where((x) => x.id == slotId).firstOrNull;
      if (slot == null) {
        _slotOffers.remove(e.key);
        continue;
      }
      if (driversInterested) {
        final suresh = demoCoverDriver(s.rideType);
        _series[i] = s.copyWith(slots: [
          for (final x in s.slots) x.id == slotId ? x.moved(timing: x.timing, arriveByTime: x.arriveByTime, pickupTime: x.pickupTime, travelMinutes: s.travelMinutes, driver: suresh, findingDriver: false) : x,
        ]);
        for (final r in _rides.entries.toList()) {
          final v = r.value;
          if (v.seriesId != s.id || v.date.weekday != slot.weekday || v.direction != slot.direction) continue;
          if (v.status != RideStatus.needsDriver || !v.pickupAt.isAfter(now)) continue;
          _rides[r.key] = v.copyWith(status: RideStatus.assigned, driver: suresh);
        }
        _slotOffers.remove(e.key);
      } else if (round < maxRounds) {
        _slotOffers[e.key] = (round + 1, closes.add(roundLength));
      } else {
        _series[i] = s.copyWith(slots: [
          for (final x in s.slots) x.id == slotId ? x.moved(timing: x.timing, arriveByTime: x.arriveByTime, pickupTime: x.pickupTime, travelMinutes: s.travelMinutes, driver: null, findingDriver: false) : x,
        ]);
        _slotOffers.remove(e.key);
      }
    }
  }

  Series _seriesById(String id) {
    _catchUp();
    return _series[_indexOf(id)];
  }

  /// The ride id of [seriesId]'s [direction] ride on [date], if generated.
  String? _rideIdAt(String seriesId, DateTime date, RideDirection direction) {
    for (final e in _rides.entries) {
      final r = e.value;
      if (r.seriesId == seriesId && r.direction == direction && sameDay(r.date, date)) return e.key;
    }
    return null;
  }

  /// The ride row for [date], made now if generation hasn't reached it.
  String? _ensureRide(Series s, SeriesSlot slot, DateTime date) {
    final have = _rideIdAt(s.id, date, slot.direction);
    if (have != null) return have;
    final r = _makeRide(s, slot, dateOnly(date));
    if (r == null) return null;
    _rides[r.id] = r;
    return r.id;
  }

  DateTime _at(DateTime date, int minutes) => DateTime(date.year, date.month, date.day, minutes ~/ 60, minutes % 60);

  ApiException _tooClose(List<String> ids, DateTime cutoff, {Object? state}) => ApiException(
        'too_close_to_pickup',
        'Too close to pickup. Changes are allowed until 1 hour before pickup.',
        state: state,
        extra: {'ride_ids': ids, 'cutoff_at': cutoff.toUtc().toIso8601String()},
      );

  /// The fit check: can [driver] do [s]'s [direction] ride on [date] at
  /// [pickup]? Null when it fits, else `no_driver`, `day_off`,
  /// `previous_ride` or `next_ride`.
  String? _fitReason(Series s, Driver? driver, DateTime date, int pickup, RideDirection direction) {
    if (driver == null) return 'no_driver';
    if (driverDayOff == date.weekday && driver.id == demoDriverFor(s.rideType).id) return 'day_off';
    final drop = pickup + s.travelMinutes;
    // (pickup, drop-off, travel between) of the driver's other work that day.
    final work = <(int, int, int)>[
      if (driver.id == demoDriverFor(s.rideType).id) ...[
        for (final w in driverOtherRides[date.weekday] ?? const <(int, int)>[]) (w.$1, w.$2, otherRideTravel),
        // A cover ride sits right where we'd meet it: only the buffer counts.
        for (final w in _extraWork[dateKey(date)] ?? const <(int, int)>[]) (w.$1, w.$2, 0),
      ],
    ];
    // The rider's other leg that day, when the same driver has it.
    for (final other in s.slots) {
      if (other.weekday != date.weekday || other.direction == direction || !other.active) continue;
      final id = _rideIdAt(s.id, date, other.direction);
      final r = id == null ? null : _rides[id];
      if (r != null) {
        if (r.driver?.id != driver.id || (r.status != RideStatus.assigned && r.status != RideStatus.onTheWay)) continue;
        final at = r.pickupAt.hour * 60 + r.pickupAt.minute;
        work.add((at, at + s.travelMinutes, 0));
      } else if (other.driver?.id == driver.id) {
        work.add((other.pickupTime, other.pickupTime + s.travelMinutes, 0));
      }
    }
    for (final (start, end, travel) in work) {
      if (start <= pickup) {
        if (end + travel + fitBuffer > pickup) return 'previous_ride';
      } else if (drop + travel + fitBuffer > start) {
        return 'next_ride';
      }
    }
    return null;
  }

  /// The weekday form: every date of [weekday] in the next 14 days.
  String? _slotFitReason(Series s, Driver? driver, int weekday, int pickup, RideDirection direction) {
    if (driver == null) return 'no_driver';
    var d = _today;
    for (var i = 0; i <= 14; i++, d = DateTime(d.year, d.month, d.day + 1)) {
      if (d.weekday != weekday) continue;
      final reason = _fitReason(s, driver, d, pickup, direction);
      if (reason != null) return reason;
    }
    return null;
  }

  /// The pickup for [time] given as [timing] (null: the slot's), or 422 `bad_time`.
  (int, int?) _pickupFor(Series s, SeriesSlot? slot, int time, TimingMode? timing) {
    final t = timing ?? slot?.timing ?? TimingMode.pickupAt;
    if (time < 0 || time >= 1440) throw const ApiException('bad_time', 'Pick a time between 12:00 AM and 11:55 PM.');
    if (t == TimingMode.arriveBy) {
      final pickup = pickupForArrival(time, s.travelMinutes);
      if (pickup < 0) throw const ApiException('bad_time', 'That arrival time is too early for this trip.');
      return (pickup, time);
    }
    return (time, null);
  }

  static String _hhmm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  static const _dayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  String _fitMessage(Driver? driver, bool fits, String when, {bool weekday = false}) {
    final name = driver?.firstName ?? 'Your driver';
    if (driver == null) return "We're finding a driver for $when.";
    if (fits) return "$name can still drive you. We'll let him know.";
    return weekday
        ? "$name can't make it on $when. We'll find a new regular driver."
        : "$name can't make it on $when. We'll find another driver for that ride. $name stays your driver on other days.";
  }

  Ride _rideFor(String id) {
    _catchUp();
    final r = _find(id);
    if (r.seriesId == null) throw const ApiException('forbidden', 'This ride is not yours.');
    return r;
  }

  @override
  Future<ScheduleMonth> schedule(String seriesId, DateTime month) async {
    await _wait();
    final s = _seriesById(seriesId);
    _runScript();
    final now = _now();
    final today = _today;
    final first = DateTime(month.year, month.month);
    final pauses = [for (final p in _pauses[s.id] ?? const <SeriesPause>[]) if (p.status != PauseStatus.cancelled) p];
    final days = <ScheduleDay>[];
    var taken = 0, total = 0, skipped = 0, paid = 0;
    for (var d = first; d.month == first.month; d = DateTime(d.year, d.month, d.day + 1)) {
      final rides = <ScheduleRide>[];
      final generated = [
        for (final r in _rides.values)
          if (r.seriesId == s.id && sameDay(r.date, d)) _view(r),
      ];
      for (final r in generated) {
        rides.add(ScheduleRide(
          id: r.id,
          date: d,
          direction: r.direction,
          pickupAt: r.pickupAt,
          status: r.status,
          stateLabel: r.chipLabel,
          skipReason: r.skipReason,
          riderChanged: r.riderChanged,
          driver: r.driver,
          paidMark: r.riderPaidMark?.name ?? (r.driverPaidMark == null ? null : (r.driverPaidMark == DriverPaymentMark.notPaid ? 'not_paid' : r.driverPaidMark!.name)),
          paymentStatus: r.paymentStatus,
          fare: r.fare,
          canChange: (r.status == RideStatus.assigned || r.status == RideStatus.needsDriver || r.status == RideStatus.skipped) &&
              beforeCutoff(now, r.pickupAt),
          cutoffAt: r.cutoffAt,
        ));
      }
      final active = s.status == SeriesStatus.active || s.status == SeriesStatus.paused;
      final endsOn = s.endsOn;
      if (active && !d.isBefore(s.startDate) && !d.isBefore(today) && (endsOn == null || !d.isAfter(endsOn))) {
        for (final slot in s.slots) {
          if (slot.weekday != d.weekday || !slot.active) continue;
          if (rides.any((r) => r.direction == slot.direction)) continue;
          final at = _at(d, slot.pickupTime);
          if (!at.isAfter(now)) continue;
          rides.add(ScheduleRide(
            date: d,
            direction: slot.direction,
            pickupAt: at,
            status: null,
            stateLabel: 'Booked',
            driver: slot.driver,
            fare: s.suggestedFare,
            canChange: beforeCutoff(now, at),
            cutoffAt: at.subtract(changeCutoff),
          ));
        }
      }
      if (rides.isEmpty) continue;
      rides.sort((a, b) => a.pickupAt.compareTo(b.pickupAt));
      for (final r in rides) {
        if (r.status == RideStatus.completed) {
          taken++;
          if (r.paidMark == 'upi' || r.paidMark == 'cash') paid += r.fare;
        }
        if (r.status == RideStatus.skipped) {
          skipped++;
        } else if (r.status != RideStatus.cancelled) {
          total++;
        }
      }
      days.add(ScheduleDay(date: d, paused: pauses.any((p) => p.covers(d)), rides: rides));
    }
    return ScheduleMonth(
      seriesId: s.id,
      month: first,
      days: days,
      pauses: pauses,
      summary: ScheduleSummary(ridesTaken: taken, ridesTotal: total, ridesSkipped: skipped, paidAmount: paid),
    );
  }

  @override
  Future<List<Ride>> skipRides(List<String> rideIds) async {
    await _wait();
    _catchUp();
    final now = _now();
    final rides = [for (final id in rideIds) _rideFor(id)];
    for (final r in rides) {
      if (r.status != RideStatus.assigned && r.status != RideStatus.needsDriver) {
        throw _conflict('wrong_status', "This ride can't be skipped any more.", r.id);
      }
    }
    final late = [for (final r in rides) if (!beforeCutoff(now, r.pickupAt)) r];
    if (late.isNotEmpty) throw _tooClose([for (final r in late) r.id], late.first.cutoffAt, state: late.first);
    for (final r in rides) {
      _rides[r.id] = _rides[r.id]!.copyWith(
        status: RideStatus.skipped,
        skipReason: SkipReason.rider,
        riderChanged: true,
        clearDriver: true,
      );
    }
    return [for (final r in rides) _find(r.id)];
  }

  @override
  Future<List<Ride>> skipDate(String seriesId, DateTime date, Set<RideDirection> directions) async {
    await _wait();
    final s = _seriesById(seriesId);
    final ids = <String>[];
    for (final slot in s.slots) {
      if (slot.weekday != date.weekday || !directions.contains(slot.direction) || !slot.active) continue;
      if (dateOnly(date).isBefore(s.startDate) || dateOnly(date).isBefore(_today)) continue;
      final id = _ensureRide(s, slot, date);
      if (id == null) throw _tooClose(const [], _at(date, slot.pickupTime).subtract(changeCutoff));
      ids.add(id);
    }
    if (ids.isEmpty) throw const ApiException('bad_date', 'There is no ride on that date.');
    return skipRides(ids);
  }

  ChangePreview _unskipPreview(String rideId) {
    final r = _rideFor(rideId);
    if (r.status != RideStatus.skipped || r.skipReason == SkipReason.pause) {
      throw _conflict('not_rider_skipped', "This ride isn't one you skipped.", r.id);
    }
    if (!beforeCutoff(_now(), r.pickupAt)) throw _tooClose([r.id], r.cutoffAt, state: r);
    final s = _seriesById(r.seriesId!);
    final driver = s.slotFor(r.date.weekday, r.direction)?.driver;
    final at = r.pickupAt.hour * 60 + r.pickupAt.minute;
    final reason = driver == null ? 'no_driver' : _fitReason(s, driver, r.date, at, r.direction);
    return ChangePreview(
      rideId: r.id,
      date: r.date,
      oldPickupAt: r.pickupAt,
      pickupAt: r.pickupAt,
      cutoffAt: r.cutoffAt,
      fits: reason == null,
      reason: reason,
      driver: driver,
      message: _fitMessage(driver, reason == null, formatDateCompact(r.date)),
      needsConfirmation: reason != null && driver != null,
    );
  }

  @override
  Future<ChangePreview> unskipPreview(String rideId) async {
    await _wait();
    return _unskipPreview(rideId);
  }

  @override
  Future<Ride> unskip(String rideId, {bool confirmDriverChange = false}) async {
    await _wait();
    final p = _unskipPreview(rideId);
    if (p.needsConfirmation && !confirmDriverChange) {
      throw ApiException('needs_confirmation', p.message, state: _find(rideId), extra: {'preview': p});
    }
    final r = _rides[rideId]!;
    _rides[rideId] = p.fits
        ? r.copyWith(status: RideStatus.assigned, driver: p.driver, clearSkipReason: true)
        : r.copyWith(status: RideStatus.needsDriver, clearDriver: true, clearSkipReason: true);
    return _find(rideId);
  }

  ChangePreview _changePreview(String rideId, int time, TimingMode? timing) {
    final r = _rideFor(rideId);
    if (r.status != RideStatus.assigned && r.status != RideStatus.needsDriver) {
      throw _conflict('wrong_status', "This ride can't be changed any more.", r.id);
    }
    final s = _seriesById(r.seriesId!);
    final (pickup, arriveBy) = _pickupFor(s, s.slotFor(r.date.weekday, r.direction), time, timing);
    final newAt = _at(r.date, pickup);
    if (!beforeCutoff(_now(), r.pickupAt, newAt)) {
      final earlier = newAt.isBefore(r.pickupAt) ? newAt : r.pickupAt;
      throw _tooClose([r.id], earlier.subtract(changeCutoff), state: r);
    }
    final driver = r.driver;
    final reason = driver == null ? 'no_driver' : _fitReason(s, driver, r.date, pickup, r.direction);
    final earlier = newAt.isBefore(r.pickupAt) ? newAt : r.pickupAt;
    return ChangePreview(
      rideId: r.id,
      date: r.date,
      oldPickupAt: r.pickupAt,
      pickupAt: newAt,
      arriveByTime: arriveBy,
      cutoffAt: earlier.subtract(changeCutoff),
      fits: reason == null,
      reason: reason,
      driver: driver,
      message: _fitMessage(driver, reason == null, '${_hhmm(pickup)} on ${formatDateCompact(r.date)}'),
      needsConfirmation: reason != null && driver != null,
    );
  }

  Ride _retime(Ride r, DateTime at) => r.copyWith(
        pickupAt: at,
        dropAt: at.add(Duration(minutes: r.travelMinutes)),
        onMyWayOpensAt: at.subtract(const Duration(minutes: 60)),
        setsOffBy: at.subtract(const Duration(minutes: 15)),
      );

  Ride _applyChange(String rideId, ChangePreview p, bool confirm) {
    if (p.needsConfirmation && !confirm) {
      throw ApiException('needs_confirmation', p.message, state: _find(rideId), extra: {'preview': p});
    }
    var r = _retime(_rides[rideId]!, p.pickupAt).copyWith(riderChanged: true);
    if (!p.fits && r.driver != null) r = r.copyWith(status: RideStatus.needsDriver, clearDriver: true);
    _rides[rideId] = r;
    return _find(rideId);
  }

  @override
  Future<ChangePreview> changeTimePreview(String rideId, {required int time, TimingMode? timing}) async {
    await _wait();
    return _changePreview(rideId, time, timing);
  }

  @override
  Future<Ride> changeTime(String rideId, {required int time, TimingMode? timing, bool confirmDriverChange = false}) async {
    await _wait();
    return _applyChange(rideId, _changePreview(rideId, time, timing), confirmDriverChange);
  }

  /// The ride row of a series' date, for the by-date forms. 422 `bad_date`.
  String _dateRide(String seriesId, DateTime date, RideDirection direction) {
    final s = _seriesById(seriesId);
    final slot = s.slotFor(date.weekday, direction);
    final d = dateOnly(date);
    if (slot == null || !slot.active || d.isBefore(_today) || d.isBefore(s.startDate)) {
      throw const ApiException('bad_date', 'There is no ride on that date.');
    }
    final id = _ensureRide(s, slot, d);
    if (id == null) throw _tooClose(const [], _at(d, slot.pickupTime).subtract(changeCutoff));
    return id;
  }

  @override
  Future<ChangePreview> changeDatePreview(String seriesId, DateTime date, RideDirection direction,
      {required int time, TimingMode? timing}) async {
    await _wait();
    return _changePreview(_dateRide(seriesId, date, direction), time, timing);
  }

  @override
  Future<Ride> changeDate(String seriesId, DateTime date, RideDirection direction,
      {required int time, TimingMode? timing, bool confirmDriverChange = false}) async {
    await _wait();
    final id = _dateRide(seriesId, date, direction);
    return _applyChange(id, _changePreview(id, time, timing), confirmDriverChange);
  }

  List<SlotChange> _slotPreview(String seriesId, Set<int> weekdays, RideDirection direction, int time, TimingMode? timing) {
    final s = _seriesById(seriesId);
    if (direction == RideDirection.returnLeg && !s.returnTrip) {
      throw const ApiException('bad_direction', 'This commute has no return ride.');
    }
    if (weekdays.isEmpty) throw const ApiException('bad_weekday', 'Pick at least one day.');
    final now = _now();
    final out = <SlotChange>[];
    for (final day in weekdays.toList()..sort()) {
      final slot = s.slotFor(day, direction);
      if (slot == null || !slot.active) throw ApiException('bad_weekday', 'You have no ride on ${_dayNames[(day - 1) % 7]}s.');
      final (pickup, arriveBy) = _pickupFor(s, slot, time, timing);
      final driver = slot.driver;
      final reason = driver == null ? 'no_driver' : _slotFitReason(s, driver, day, pickup, direction);
      // The first date both times are still more than an hour away.
      DateTime? first;
      var d = s.startDate.isAfter(_today) ? s.startDate : _today;
      for (var i = 0; i < 21 && first == null; i++, d = DateTime(d.year, d.month, d.day + 1)) {
        if (d.weekday == day && beforeCutoff(now, _at(d, slot.pickupTime), _at(d, pickup))) first = d;
      }
      out.add(SlotChange(
        weekday: day,
        direction: direction,
        slotId: slot.id,
        oldPickupTime: slot.pickupTime,
        pickupTime: pickup,
        arriveByTime: arriveBy,
        firstDate: first,
        fits: reason == null,
        reason: reason,
        driver: driver,
        message: _fitMessage(driver, reason == null, '${_dayNames[day - 1]}s at ${_hhmm(pickup)}', weekday: true),
        needsConfirmation: reason != null && driver != null,
      ));
    }
    return out;
  }

  @override
  Future<List<SlotChange>> changeSlotsPreview(String seriesId,
      {required Set<int> weekdays, RideDirection direction = RideDirection.outbound, required int time, TimingMode? timing}) async {
    await _wait();
    return _slotPreview(seriesId, weekdays, direction, time, timing);
  }

  @override
  Future<SlotChangeResult> changeSlots(String seriesId,
      {required Set<int> weekdays,
      RideDirection direction = RideDirection.outbound,
      required int time,
      TimingMode? timing,
      bool confirmDriverChange = false}) async {
    await _wait();
    final previews = _slotPreview(seriesId, weekdays, direction, time, timing);
    if (previews.any((p) => p.needsConfirmation) && !confirmDriverChange) {
      throw ApiException('needs_confirmation', previews.firstWhere((p) => p.needsConfirmation).message,
          state: _seriesById(seriesId), extra: {'preview': previews});
    }
    final now = _now();
    final i = _indexOf(seriesId);
    final results = <SlotChange>[];
    for (final p in previews) {
      final s = _series[i];
      final slot = s.slotFor(p.weekday, direction)!;
      final keep = p.fits;
      _series[i] = s.copyWith(slots: [
        for (final x in s.slots)
          x.id == slot.id
              ? x.moved(
                  timing: p.arriveByTime != null ? TimingMode.arriveBy : TimingMode.pickupAt,
                  arriveByTime: p.arriveByTime,
                  pickupTime: p.pickupTime,
                  travelMinutes: s.travelMinutes,
                  driver: keep ? x.driver : null,
                  findingDriver: !keep,
                )
              : x,
      ]);
      var moved = 0, waiting = 0;
      for (final e in _rides.entries.toList()) {
        final r = e.value;
        if (r.seriesId != s.id || r.date.weekday != p.weekday || r.direction != direction) continue;
        if (r.date.isBefore(_today)) continue;
        final open = r.status == RideStatus.assigned || r.status == RideStatus.needsDriver;
        final paused = r.status == RideStatus.skipped && r.skipReason == SkipReason.pause;
        if (!open && !paused) continue;
        final newAt = _at(r.date, p.pickupTime);
        if (!beforeCutoff(now, r.pickupAt, newAt)) continue;
        var x = r;
        if (!r.riderChanged) {
          x = _retime(x, newAt);
          moved++;
        }
        if (!keep && open) {
          x = x.copyWith(status: RideStatus.needsDriver, clearDriver: true);
          waiting++;
        }
        _rides[e.key] = x;
      }
      if (!keep) _slotOffers[(s.id, slot.id!)] = (1, now.add(roundLength));
      results.add(SlotChange(
        weekday: p.weekday,
        direction: direction,
        slotId: p.slotId,
        oldPickupTime: p.oldPickupTime,
        pickupTime: p.pickupTime,
        arriveByTime: p.arriveByTime,
        firstDate: p.firstDate,
        fits: p.fits,
        reason: p.reason,
        driver: p.driver,
        message: p.message,
        needsConfirmation: p.needsConfirmation,
        outcome: keep ? 'moved' : 'offered',
        ridesMoved: moved,
        ridesWaiting: waiting,
      ));
    }
    return SlotChangeResult(weekdays: results, series: _series[i]);
  }

  /// A paused ride comes back: `assigned` with its slot's driver if it fits
  /// their day, else `needs_driver`. Returns whether it went to an offer.
  bool _restore(Series s, String id) {
    final r = _rides[id]!;
    final driver = s.slotFor(r.date.weekday, r.direction)?.driver;
    final at = r.pickupAt.hour * 60 + r.pickupAt.minute;
    final fits = driver != null && _fitReason(s, driver, r.date, at, r.direction) == null;
    _rides[id] = fits
        ? r.copyWith(status: RideStatus.assigned, driver: driver, clearSkipReason: true)
        : r.copyWith(status: RideStatus.needsDriver, clearDriver: true, clearSkipReason: true);
    return !fits;
  }

  ApiException _badRange(String message, Series s) => ApiException('bad_range', message, state: s);

  @override
  Future<PauseResult> pause(String seriesId, {required DateTime from, required DateTime backOn}) async {
    await _wait();
    final s = _seriesById(seriesId);
    final start = dateOnly(from);
    final back = dateOnly(backOn);
    if (s.status != SeriesStatus.active && s.status != SeriesStatus.paused) {
      throw ApiException('wrong_status', 'Only a commute with a driver can be paused.', state: s);
    }
    if (start.isBefore(_today)) throw _badRange('Pause from today or later.', s);
    if (!back.isAfter(start)) throw _badRange('Back on must be after the start.', s);
    if (back.isAfter(DateTime(start.year, start.month, start.day + 90))) throw _badRange('Up to 90 days.', s);
    final live = _livePause(s.id);
    if (live != null) {
      throw ApiException('pause_exists', "There's already a pause. Change or end it instead.", state: s, extra: {'pause': live});
    }
    final now = _now();
    final skipped = <String>[];
    var commuteDays = 0;
    for (var d = start; d.isBefore(back); d = DateTime(d.year, d.month, d.day + 1)) {
      if (d.isBefore(s.startDate)) continue;
      var any = false;
      for (final slot in s.slots) {
        if (slot.weekday != d.weekday || !slot.active) continue;
        any = true;
        final id = _ensureRide(s, slot, d);
        if (id == null) continue;
        final r = _rides[id]!;
        if (r.status != RideStatus.assigned && r.status != RideStatus.needsDriver) continue;
        if (!beforeCutoff(now, r.pickupAt)) continue; // past the cutoff: stays booked
        _rides[id] = r.copyWith(status: RideStatus.skipped, skipReason: SkipReason.pause, clearDriver: true);
        skipped.add(id);
      }
      if (any) commuteDays++;
    }
    _ids++;
    final p = SeriesPause(
      id: 'pa_$_ids',
      seriesId: s.id,
      from: start,
      backOn: back,
      status: start.isAfter(_today) ? PauseStatus.scheduled : PauseStatus.running,
      createdAt: now,
    );
    (_pauses[s.id] ??= []).add(p);
    final i = _indexOf(s.id);
    _syncSeries(i);
    return PauseResult(pause: p, ridesSkipped: skipped, commuteDays: commuteDays, series: _series[i]);
  }

  @override
  Future<PauseResult> endPause(String seriesId, {DateTime? backOn}) async {
    await _wait();
    final s = _seriesById(seriesId);
    final live = _livePause(s.id);
    if (live == null) throw ApiException('no_pause', "There's no pause to end.", state: s);
    final tomorrow = DateTime(_today.year, _today.month, _today.day + 1);
    final back = dateOnly(backOn ?? tomorrow);
    if (back.isBefore(tomorrow)) throw _badRange('The back-on date must be tomorrow or later.', s);
    if (!back.isAfter(live.from)) throw _badRange('Back on must be after the start.', s);
    if (!back.isBefore(live.backOn)) throw _badRange('The back-on date must be before the current one.', s);
    final now = _now();
    final restored = <String>[], offered = <String>[];
    for (final e in _rides.entries.toList()) {
      final r = e.value;
      if (r.seriesId != s.id || r.status != RideStatus.skipped || r.skipReason != SkipReason.pause) continue;
      if (r.date.isBefore(back) || !beforeCutoff(now, r.pickupAt)) continue;
      (_restore(s, e.key) ? offered : restored).add(e.key);
    }
    final list = _pauses[s.id]!;
    final j = list.indexWhere((p) => p.id == live.id);
    list[j] = live.copyWith(backOn: back, endedEarlyAt: now);
    final i = _indexOf(s.id);
    _pauseStatus();
    return PauseResult(pause: list[j], ridesRestored: restored, ridesOffered: offered, series: _series[i]);
  }

  @override
  Future<void> cancelPause(String seriesId) async {
    await _wait();
    final s = _seriesById(seriesId);
    final live = _livePause(s.id);
    if (live == null) throw ApiException('no_pause', "There's no pause to cancel.", state: s);
    if (!live.isScheduled) {
      throw ApiException('already_started', 'The pause has started. End it early instead.', state: s, extra: {'pause': live});
    }
    final now = _now();
    for (final e in _rides.entries.toList()) {
      final r = e.value;
      if (r.seriesId != s.id || r.status != RideStatus.skipped || r.skipReason != SkipReason.pause) continue;
      if (!live.covers(r.date) || !beforeCutoff(now, r.pickupAt)) continue;
      _restore(s, e.key);
    }
    final list = _pauses[s.id]!;
    list[list.indexWhere((p) => p.id == live.id)] = live.copyWith(status: PauseStatus.cancelled, cancelledAt: now);
    _syncSeries(_indexOf(s.id));
  }

  @override
  Future<void> registerDevice(String pushToken, String platform) async {
    await _wait();
    pushTokens.add(pushToken);
  }

  // ---------------------------------------------------------------- flow R5

  /// Push tokens sent with sign-out, for tests.
  final List<String?> signedOutTokens = [];

  /// Times the rider signed out, for tests.
  int signOuts = 0;

  static bool _paidMarkOpen(Ride r, DateTime now) => !now.isAfter((r.completedAt ?? r.pickupAt).add(paidMarkWindow));

  static bool _bookable(Ride r) => r.status == RideStatus.assigned || r.status == RideStatus.needsDriver;

  /// "Fri 27 Nov, 18:30", as the backend labels a ride.
  static String _rideLabel(Ride r) => '${formatDateCompact(r.date)}, ${_hhmm(r.pickupAt.hour * 60 + r.pickupAt.minute)}';

  static LastRide _lastRideOf(Ride r) => LastRide(
        rideId: r.id,
        date: r.date,
        direction: r.direction,
        pickupAt: r.pickupAt,
        pickupTime: r.pickupAt.hour * 60 + r.pickupAt.minute,
        label: _rideLabel(r),
      );

  /// The series' rides in pickup order.
  List<Ride> _ridesOf(String seriesId) =>
      [for (final r in _rides.values) if (r.seriesId == seriesId) r]..sort((a, b) => a.pickupAt.compareTo(b.pickupAt));

  /// The rides an end cancels: after the last ride ([last] its pickup; null
  /// for "End now": every ride still ahead) that are booked or skipped by a
  /// pause. Rider-skipped rides stay skipped; rides under way are kept.
  List<String> _cancelSet(String seriesId, DateTime? last, DateTime now) => [
        for (final r in _ridesOf(seriesId))
          if ((_bookable(r) || (r.status == RideStatus.skipped && r.skipReason == SkipReason.pause)) &&
              r.pickupAt.isAfter(last ?? now))
            r.id,
      ];

  ApiException _cantEnd(Series s) => ApiException(
        'wrong_status',
        switch (s.status) {
          SeriesStatus.findingDriver => 'This request is still finding a driver. Cancel the request instead.',
          SeriesStatus.ended => 'This series has already ended.',
          _ => "This series can't be ended.",
        },
        state: s,
      );

  static bool _canEnd(Series s) =>
      s.status == SeriesStatus.active || s.status == SeriesStatus.paused || s.status == SeriesStatus.noDriverFound;

  /// The distinct regular drivers of the series' slots.
  List<Driver> _slotDrivers(Series s) {
    final out = <Driver>[];
    for (final x in s.slots) {
      final d = x.driver;
      if (d != null && !out.any((o) => o.id == d.id)) out.add(d);
    }
    return out;
  }

  /// Closes the series' live pauses (a running one ends, a scheduled one is cancelled).
  void _closePauses(String seriesId, DateTime now) {
    final list = _pauses[seriesId];
    if (list == null) return;
    for (var j = 0; j < list.length; j++) {
      final p = list[j];
      if (!p.isLive) continue;
      list[j] = p.isScheduled ? p.copyWith(status: PauseStatus.cancelled, cancelledAt: now) : p.copyWith(status: PauseStatus.ended);
    }
  }

  /// The series as `ended`: slots inactive (drivers kept), pauses closed,
  /// slot offers closed.
  void _markEnded(int i, DateTime endedAt) {
    final s = _series[i];
    _closePauses(s.id, endedAt);
    _slotOffers.removeWhere((k, _) => k.$1 == s.id);
    _series[i] = s.copyWith(
      status: SeriesStatus.ended,
      endedAt: endedAt,
      endsOn: s.endsOn ?? dateOnly(endedAt),
      clearPause: true,
      slots: [
        for (final x in s.slots)
          SeriesSlot(
            id: x.id,
            weekday: x.weekday,
            direction: x.direction,
            timing: x.timing,
            arriveByTime: x.arriveByTime,
            pickupTime: x.pickupTime,
            estimatedDropTime: x.estimatedDropTime,
            driver: x.driver,
            active: false,
          ),
      ],
    );
  }

  /// The sweeper's end_series: a series whose last ride's date is before
  /// today ends (as at the first sweep after that midnight). Repeats change nothing.
  void _endSeriesSweep() {
    final today = _today;
    for (var i = 0; i < _series.length; i++) {
      final s = _series[i];
      final endsOn = s.endsOn;
      if (endsOn == null || !endsOn.isBefore(today) || !_canEnd(s)) continue;
      _markEnded(i, addDays(endsOn, 1));
    }
  }

  SeriesCard _card(Series s) {
    final drivers = _slotDrivers(s);
    final paidTo = switch (drivers.length) {
      0 => 'your driver',
      1 => drivers.first.firstName,
      _ => 'your drivers',
    };
    final last = s.lastRide;
    final days = s.slots.map((x) => x.weekday).toSet().toList()..sort();
    return SeriesCard(
      series: s,
      chip: seriesChipLabel(s),
      route: '${s.pickup.title} ⇄ ${s.drop.title}',
      days: joinAnd([for (final d in days) weekdayShort(d)]),
      fare: s.suggestedFare,
      paidTo: paidTo,
      fareLine: 'Per ride, paid to $paidTo',
      driver: drivers.length == 1 ? drivers.first : null,
      lastRideLine: last != null && s.status != SeriesStatus.ended ? 'Your last ride is ${last.label}.' : null,
      canEnd: _canEnd(s) && s.endsOn == null,
      canKeep: s.status != SeriesStatus.ended && s.endsOn != null,
      isPast: s.status == SeriesStatus.ended,
    );
  }

  @override
  Future<AccountSummary> account() async {
    await _wait();
    _catchUp();
    final now = _now();
    final live = [for (final s in _series.reversed) if (s.status != SeriesStatus.ended) _card(s)];
    final past = [
      for (final s in _series.reversed)
        if (s.status == SeriesStatus.ended && s.endedAt != null && !now.difference(s.endedAt!).isNegative && now.difference(s.endedAt!) <= pastWindow)
          _card(s),
    ];
    return AccountSummary(
      name: _profile?.name ?? demoRiderName,
      phone: _profile?.phone ?? '',
      usualPayment: live.isEmpty ? PaymentMethod.upi : live.first.series.usualPayment,
      series: live,
      past: past,
      month: _history(monthOf(now)).summary,
    );
  }

  static const historyMonths = 6;

  HistoryMonth _history(DateTime month) {
    final now = _now();
    final m = monthOf(month);
    final rides = <HistoryRide>[];
    var completed = 0, marked = 0, paidAmount = 0, notMarked = 0, notMarkedAmount = 0;
    final list = _sorted().reversed;
    for (final r in list) {
      if (r.date.year != m.year || r.date.month != m.month || r.pickupAt.isAfter(now)) continue;
      final outcome = switch (r.status) {
        RideStatus.completed => HistoryOutcome.completed,
        RideStatus.skipped => HistoryOutcome.skipped,
        RideStatus.riderNoShow => HistoryOutcome.missed,
        RideStatus.failed => HistoryOutcome.noDriver,
        _ => null,
      };
      if (outcome == null) continue;
      final done = outcome == HistoryOutcome.completed;
      if (done) {
        completed++;
        if (r.riderPaidMark != null) {
          marked++;
          paidAmount += r.fare;
        } else {
          notMarked++;
          notMarkedAmount += r.fare;
        }
      }
      rides.add(HistoryRide(
        id: r.id,
        seriesId: r.seriesId,
        date: r.date,
        pickupAt: r.pickupAt,
        pickupTime: r.pickupAt.hour * 60 + r.pickupAt.minute,
        direction: r.direction,
        from: r.pickup.title,
        to: r.drop.title,
        driverName: outcome == HistoryOutcome.noDriver ? null : r.driver?.name,
        outcome: outcome,
        fare: r.fare,
        paidMark: r.riderPaidMark,
        canMarkPaid: done && _paidMarkOpen(r, now),
        markUntil: done ? (r.completedAt ?? r.pickupAt).add(paidMarkWindow) : null,
        isOneTime: r.isOneTime,
      ));
    }
    final thisMonth = monthOf(now);
    return HistoryMonth(
      month: m,
      months: [for (var i = 0; i < historyMonths; i++) monthOf(thisMonth, -i)],
      summary: MonthCounts(
        month: m,
        rides: rides.length,
        completed: completed,
        markedPaid: marked,
        paidAmount: paidAmount,
        notMarked: notMarked,
        notMarkedAmount: notMarkedAmount,
      ),
      rides: rides,
    );
  }

  @override
  Future<HistoryMonth> history([DateTime? month]) async {
    await _wait();
    _catchUp();
    final thisMonth = monthOf(_now());
    final m = monthOf(month ?? thisMonth);
    final back = (thisMonth.year * 12 + thisMonth.month) - (m.year * 12 + m.month);
    if (back < 0 || back >= historyMonths) {
      throw const ApiException('bad_month', 'History goes back to this month and the 5 before.');
    }
    return _history(m);
  }

  /// Puts a finished ride of the latest series (or [seriesId]) in history,
  /// [pickupAt] in the past: completed (optionally marked [paidMark]),
  /// skipped, missed or failed. Returns its id.
  String addPastRide({
    required DateTime pickupAt,
    RideStatus status = RideStatus.completed,
    PaymentMethod? paidMark,
    String? seriesId,
    RideDirection direction = RideDirection.outbound,
  }) {
    final s = seriesId == null ? _series.last : _series[_indexOf(seriesId)];
    final out = direction == RideDirection.outbound;
    final driver = s.slotFor(pickupAt.weekday, direction)?.driver ?? s.mainDriver ?? demoDriverFor(s.rideType).withPhone(demoDriverPhone);
    final day = dateOnly(pickupAt);
    final id = 'ride_${s.id}_${dateKey(day)}_${direction.name}';
    final dropAt = pickupAt.add(Duration(minutes: s.travelMinutes));
    _rides[id] = Ride(
      id: id,
      seriesId: s.id,
      date: day,
      direction: direction,
      status: status,
      pickup: out ? s.pickup : s.drop,
      drop: out ? s.drop : s.pickup,
      pickupAt: pickupAt,
      dropAt: dropAt,
      travelMinutes: s.travelMinutes,
      distanceKm: s.distanceKm,
      fare: s.suggestedFare,
      rideType: s.rideType,
      usualPayment: s.usualPayment,
      driver: status == RideStatus.failed || status == RideStatus.skipped ? null : driver,
      skipReason: status == RideStatus.skipped ? SkipReason.rider : null,
      onTheWayAt: status == RideStatus.completed ? pickupAt.subtract(const Duration(minutes: 15)) : null,
      pickedUpAt: status == RideStatus.completed ? pickupAt : null,
      completedAt: status == RideStatus.completed ? dropAt : null,
      noShowAt: status == RideStatus.riderNoShow ? pickupAt.add(const Duration(minutes: 10)) : null,
      failedAt: status == RideStatus.failed ? pickupAt : null,
      failReason: status == RideStatus.failed ? 'no_driver' : null,
      riderPaidMark: paidMark,
    );
    return id;
  }

  @override
  Future<Series> setUsualPayment(String seriesId, PaymentMethod method) async {
    await _wait();
    final s = _seriesById(seriesId);
    if (s.status == SeriesStatus.ended) throw ApiException('ended', 'This series has ended.', state: s);
    final i = _indexOf(seriesId);
    _series[i] = s.copyWith(usualPayment: method);
    final now = _now();
    for (final e in _rides.entries.toList()) {
      final r = e.value;
      if (r.seriesId != seriesId || !r.pickupAt.isAfter(now)) continue;
      _rides[e.key] = r.copyWith(usualPayment: method);
    }
    return _series[i];
  }

  @override
  Future<EndPreview> endPreview(String seriesId) async {
    await _wait();
    final s = _seriesById(seriesId);
    if (!_canEnd(s)) throw _cantEnd(s);
    _runScript();
    final now = _now();
    final choices = <EndChoice>[
      for (final r in _ridesOf(s.id))
        if (_bookable(r) && beforeCutoff(now, r.pickupAt))
          EndChoice(
            ride: _lastRideOf(r),
            cancels: _cancelSet(s.id, r.pickupAt, now),
            buttonLabel: 'End after ${formatDateCompact(r.date)}',
          ),
    ];
    final drivers = _slotDrivers(s);
    final name = switch (drivers.length) {
      0 => 'Your driver',
      1 => drivers.first.firstName,
      _ => 'Your drivers',
    };
    return EndPreview(
      series: s,
      driverName: name,
      line: 'Choose your last ride. ${name == 'Your drivers' ? 'Your drivers are' : '$name is'} told right away.',
      lastRideChoices: choices,
      nowCancels: _cancelSet(s.id, null, now),
    );
  }

  @override
  Future<EndResult> endSeries(String seriesId, {String? lastRideId, bool now = false, String? reason}) async {
    await _wait();
    if (lastRideId == null && !now) throw const ApiException('not_a_future_ride', 'Choose your last ride, or end now.');
    final s = _seriesById(seriesId);
    if (!_canEnd(s)) throw _cantEnd(s);
    _runScript();
    final at = _now();
    final why = reason?.trim();
    final kept = why == null || why.isEmpty ? null : (why.length > 200 ? why.substring(0, 200) : why);
    Ride? last;
    if (!now) {
      final r = _rides[lastRideId];
      if (r == null || r.seriesId != s.id) {
        throw const ApiException('not_a_future_ride', "That isn't a ride of this series.");
      }
      if (!_bookable(r) || !r.pickupAt.isAfter(at)) {
        throw const ApiException('not_a_future_ride', 'Choose a ride that is still ahead.');
      }
      if (!beforeCutoff(at, r.pickupAt)) {
        throw ApiException('too_close_to_pickup', 'That ride is less than 1 hour away. Choose a later one.',
            state: s, extra: {'cutoff_at': r.pickupAt.subtract(changeCutoff).toUtc().toIso8601String()});
      }
      last = r;
    }
    final cancelled = _cancelSet(s.id, last?.pickupAt, at);
    for (final id in cancelled) {
      _rides[id] = _rides[id]!.copyWith(status: RideStatus.cancelled, cancelReason: 'series_ended', cancelledAt: at);
      _noOffer.remove(id);
    }
    final i = _indexOf(s.id);
    if (last == null) {
      _series[i] = s.copyWith(endsOn: _today, endReason: kept);
      _markEnded(i, at);
    } else {
      _series[i] = s.copyWith(endsOn: last.date, endReason: kept, lastRide: _lastRideOf(last));
    }
    final out = _series[i];
    return EndResult(series: out, endsOn: out.endsOn, ended: last == null, lastRide: out.lastRide, ridesCancelled: cancelled);
  }

  @override
  Future<KeepResult> keepSeries(String seriesId) async {
    await _wait();
    final s = _seriesById(seriesId);
    _runScript();
    if (s.status == SeriesStatus.ended) throw ApiException('already_ended', 'This series has ended. Set up a new one.', state: s);
    if (s.endsOn == null) throw ApiException('no_end_scheduled', "There's no end to undo.", state: s);
    final lastId = s.lastRide?.rideId;
    final last = lastId == null ? null : _rides[lastId];
    if (last != null &&
        (last.pickedUpAt != null || last.status == RideStatus.completed || last.status == RideStatus.riderNoShow)) {
      throw ApiException('already_ended', 'Your last ride has started. Set up a new series.', state: s);
    }
    final now = _now();
    final restored = <String>[], offered = <String>[], paused = <String>[];
    for (final r in _ridesOf(s.id)) {
      if (r.status != RideStatus.cancelled || r.cancelReason != 'series_ended' || !beforeCutoff(now, r.pickupAt)) continue;
      if (_livePauses(s.id).any((p) => p.covers(r.date))) {
        _rides[r.id] = r.copyWith(status: RideStatus.skipped, skipReason: SkipReason.pause, clearDriver: true, clearCancel: true);
        paused.add(r.id);
        continue;
      }
      _rides[r.id] = r.copyWith(clearCancel: true);
      (_restore(s, r.id) ? offered : restored).add(r.id);
    }
    final i = _indexOf(s.id);
    _series[i] = s.copyWith(clearEnd: true);
    return KeepResult(series: _series[i], ridesRestored: restored, ridesOffered: offered, ridesPaused: paused);
  }

  @override
  Future<void> signOut({String? pushToken}) async {
    await _wait();
    signOuts++;
    signedOutTokens.add(pushToken);
    if (pushToken != null) pushTokens.remove(pushToken);
    _profile = null;
  }

  // ---------------------------------------------------------------- flow R6
  //
  // One-time rides with the backend's rules (backend/API.md, "One-time
  // rides"): quote and book now or 1 hour to 7 days later, one now-ride at a
  // time, rounds of [oneTimeRound] (now) or [oneTimeLaterRound] (later), up
  // to 3, then `failed`. When a round closes and drivers are taking rides
  // ([oneTimeDriversInterested]) the demo driver is picked: a now-ride goes
  // straight to `on_the_way` (pickup in about 6 minutes), a later one to
  // `assigned`. Hooks: [oneTimeDriverFound], [noneNearby], [setOneTimeEnabled].

  /// The one-time rides feature switch (GET /v1/me).
  bool oneTimeRidesEnabled;

  /// A now-ride's round (30 seconds, as on the backend).
  final Duration oneTimeRound;

  /// A later ride's round (5 minutes).
  final Duration oneTimeLaterRound;

  /// Whether a driver says yes when a round closes.
  bool oneTimeDriversInterested = true;

  /// The demo driver's minutes to a now-ride's pickup.
  static const oneTimeApproachMinutes = 6;

  /// Open searches by ride id: (round, closes at).
  final Map<String, (int, DateTime)> _searches = {};

  /// Every one-time ride booked or retried, oldest first (tests).
  final List<Ride> oneTimeBookings = [];

  /// Turns the one-time rides feature on or off (env ONE_TIME_RIDES).
  void setOneTimeEnabled(bool on) => oneTimeRidesEnabled = on;

  /// Nobody takes the rider's searching one-time rides (now or later): they
  /// run out of rounds now, `failed` with `no_driver` (R6.3 "No {type}
  /// available right now", R6.7 "No driver found"). Later bookings search
  /// as usual. Types in [noDriverTypes] are always "None nearby" now.
  void noneNearby() {
    _runScript();
    final now = _now();
    for (final id in _searches.keys.toList()) {
      if (_rides[id]?.status == RideStatus.needsDriver) _failSearch(id, now);
    }
  }

  /// The search for one-time ride [rideId] (default: the newest still
  /// searching) picked [name]: a now-ride's driver is on the way, about 6
  /// minutes from the pickup; a later ride is `assigned`.
  Ride oneTimeDriverFound([String? rideId, String name = 'Ravi Kumar']) {
    final id = rideId ?? _newestSearching();
    if (id == null || !_rides.containsKey(id)) throw StateError('No one-time ride is searching');
    final r = _rides[id]!;
    final base = demoDriverFor(r.rideType);
    final first = name.split(' ').first.toLowerCase();
    final driver = Driver(
      id: first == 'ravi' ? base.id : 'd_$first',
      name: name,
      vehicle: base.vehicle,
      plate: base.plate,
      rating: first == 'ravi' ? base.rating : 4.8,
      upiId: first == 'ravi' ? base.upiId : '$first@okaxis',
      phone: demoDriverPhone,
      rideType: r.rideType,
    );
    _assign(id, driver, _now());
    return _find(id);
  }

  String? _newestSearching() {
    String? id;
    for (final e in _searches.keys) {
      id = e;
    }
    return id;
  }

  bool _activeNowRide() => _rides.values.any((r) =>
      r.isOneTime && !r.bookedForLater && (r.status == RideStatus.needsDriver || r.status == RideStatus.onTheWay));

  ApiException get _off => const ApiException('one_time_off', "One-time rides aren't available right now.");

  bool _nearby(RideType t) => !noDriverTypes.contains(t);

  @override
  Future<RiderProfile> me() async {
    await _wait();
    return _profileView;
  }

  @override
  Future<List<SavedPlace>> savedPlaces() async {
    await _wait();
    final byId = {for (final p in demoPlaces) p.id: p};
    final out = <SavedPlace>[
      SavedPlace(label: 'Home', place: byId['home']!),
      SavedPlace(label: 'Office', place: Place(id: 'office', title: 'Office', detail: 'Embassy Tech Village, Gate 3', lat: 12.9406, lng: 77.6964)),
      SavedPlace(label: 'Airport', place: byId['airport']!),
    ];
    final seen = {for (final x in out) x.place.title, 'Home', 'Embassy Tech Village'};
    final recent = [for (final r in _rides.values) if (r.isOneTime) r]..sort((a, b) => b.pickupAt.compareTo(a.pickupAt));
    for (final r in recent) {
      if (!seen.add(r.drop.title)) continue;
      out.add(SavedPlace(label: r.drop.title, place: r.drop, recentAt: r.pickupAt));
    }
    return out;
  }

  void _checkPlaces(Place pickup, Place drop) {
    if (pickup.lat == drop.lat && pickup.lng == drop.lng) {
      throw const ApiException('invalid_request', 'Pickup and drop-off are the same place');
    }
  }

  void _checkLater(DateTime? pickupAt) {
    if (pickupAt == null) return;
    final why = oneTimeTimeProblem(pickupAt, _now());
    if (why != null) throw ApiException('bad_time', why);
  }

  @override
  Future<OneTimeQuote> oneTimeQuote({required Place pickup, required Place drop, DateTime? pickupAt}) async {
    // Checked before any wait, so the switch as it is at the call decides.
    if (!oneTimeRidesEnabled) throw _off;
    await _wait();
    _checkPlaces(pickup, drop);
    _checkLater(pickupAt);
    final km = roadKm(pickup, drop);
    final rounded = (km * 10).round() / 10;
    final later = pickupAt != null;
    return OneTimeQuote(
      pickup: pickup,
      drop: drop,
      pickupAt: pickupAt,
      distanceKm: rounded,
      tripMinutes: travelMinutes(RideType.auto, km),
      rideTypes: [
        for (final t in RideType.values)
          OneTimeOption(
            type: t,
            fare: suggestedFare(t, km),
            seats: switch (t) { RideType.bike => 1, RideType.auto => 3, RideType.cabSuv => 6, _ => 4 },
            tripMinutes: travelMinutes(t, km),
            distanceKm: rounded,
            available: later || _nearby(t),
            noneNearby: !later && !_nearby(t),
            minAway: later || !_nearby(t) ? null : (t == RideType.auto ? oneTimeApproachMinutes : oneTimeApproachMinutes - 1),
          ),
      ],
    );
  }

  @override
  Future<Ride> bookOneTime({
    required Place pickup,
    required Place drop,
    DateTime? pickupAt,
    required RideType rideType,
    PaymentMethod? payment,
  }) async {
    // Checked before any wait, so the switch as it is at the call decides.
    if (!oneTimeRidesEnabled) throw _off;
    await _wait();
    _runScript();
    _checkPlaces(pickup, drop);
    _checkLater(pickupAt);
    return _book(pickup, drop, pickupAt, rideType, payment ?? PaymentMethod.upi, null);
  }

  Ride _book(Place pickup, Place drop, DateTime? pickupAt, RideType type, PaymentMethod payment, String? retryOf) {
    final now = _now();
    final later = pickupAt != null;
    if (!later && _activeNowRide()) {
      throw const ApiException('active_one_time_exists', 'You already have a ride on its way or being searched for.');
    }
    if (!later && !_nearby(type)) {
      throw ApiException('none_nearby', 'No ${type.shortLabel.toLowerCase()} available near you right now.');
    }
    final km = roadKm(pickup, drop);
    final trip = travelMinutes(type, km);
    final at = pickupAt ?? now;
    final id = 'ot_${++_ids}';
    _rides[id] = Ride(
      id: id,
      date: dateOnly(at),
      direction: RideDirection.outbound,
      status: RideStatus.needsDriver,
      pickup: pickup,
      drop: drop,
      pickupAt: at,
      dropAt: at.add(Duration(minutes: trip)),
      travelMinutes: trip,
      distanceKm: (km * 10).round() / 10,
      fare: suggestedFare(type, km),
      rideType: type,
      usualPayment: payment,
      onMyWayOpensAt: at.subtract(const Duration(minutes: 60)),
      setsOffBy: at.subtract(const Duration(minutes: 15)),
      isOneTime: true,
      bookedForLater: later,
      retryOf: retryOf,
    );
    _searches[id] = (1, now.add(later ? oneTimeLaterRound : oneTimeRound));
    final ride = _find(id);
    oneTimeBookings.add(ride);
    return ride;
  }

  @override
  Future<Ride> retryOneTime(String rideId) async {
    // Checked before any wait, so the switch as it is at the call decides.
    if (!oneTimeRidesEnabled) throw _off;
    await _wait();
    final r = _find(rideId);
    if (!r.isOneTime || r.status != RideStatus.failed) {
      throw ApiException('not_failed', 'Only a ride with no driver found can be tried again.', state: r);
    }
    if (r.bookedForLater) _checkLater(r.pickupAt);
    return _book(r.pickup, r.drop, r.bookedForLater ? r.pickupAt : null, r.rideType, r.usualPayment, r.id);
  }

  @override
  Future<Ride> cancelRide(String id, {String? reason}) async {
    await _wait();
    final r = _find(id);
    final why = reason?.trim() ?? '';
    final now = _now();
    if (!r.isOneTime) throw _conflict('wrong_status', 'Skip a regular ride instead of cancelling it.', id);
    final tooClose = r.pickupAt.difference(now) < const Duration(hours: 1);
    switch (r.status) {
      case RideStatus.needsDriver:
        if (r.bookedForLater && tooClose) throw _conflict('too_close_to_pickup', 'Later rides can be cancelled until 1 hour before pickup.', id);
      case RideStatus.assigned:
        if (tooClose) throw _conflict('too_close_to_pickup', 'Later rides can be cancelled until 1 hour before pickup.', id);
      case RideStatus.onTheWay:
        if (r.pickedUpAt != null) throw _conflict('wrong_status', 'This ride has already started.', id);
        if (r.arrivedAt != null && why.isEmpty) {
          throw ApiException('reason_required', "Tell us why you're cancelling: your driver has arrived.", state: r);
        }
      default:
        throw _conflict('wrong_status', 'This ride can no longer be cancelled.', id);
    }
    _searches.remove(id);
    _positions.remove(id);
    if (_scriptedRideId == id) {
      _script = null;
      _scriptedRideId = null;
    }
    _rides[id] = _rides[id]!.copyWith(status: RideStatus.cancelled, cancelledAt: now, cancelReason: why.isEmpty ? null : why);
    return _find(id);
  }

  /// Closes rounds whose window has passed: a driver is picked when one is
  /// taking rides, else the next round opens, and after round 3 the ride fails.
  void _oneTimeSweep() {
    final now = _now();
    for (final id in _searches.keys.toList()) {
      final r = _rides[id];
      if (r == null || r.status != RideStatus.needsDriver) {
        _searches.remove(id);
        continue;
      }
      var (round, closes) = _searches[id]!;
      while (_searches.containsKey(id) && !now.isBefore(closes)) {
        if (oneTimeDriversInterested) {
          _assign(id, demoDriverFor(r.rideType).withPhone(demoDriverPhone), closes);
        } else if (round >= maxRounds) {
          _failSearch(id, closes);
        } else {
          round++;
          closes = closes.add(r.bookedForLater ? oneTimeLaterRound : oneTimeRound);
          _searches[id] = (round, closes);
        }
      }
    }
  }

  void _failSearch(String id, DateTime at) {
    _searches.remove(id);
    _rides[id] = _rides[id]!.copyWith(status: RideStatus.failed, failedAt: at, failReason: 'no_driver');
  }

  /// The pick: a now-ride goes straight to `on_the_way`, its pickup the
  /// driver's travel away; a later ride is `assigned`.
  void _assign(String id, Driver driver, DateTime at) {
    _searches.remove(id);
    final r = _rides[id]!;
    if (r.bookedForLater) {
      _rides[id] = r.copyWith(status: RideStatus.assigned, driver: driver);
      return;
    }
    final pickupAt = at.add(const Duration(minutes: oneTimeApproachMinutes));
    _rides[id] = r.copyWith(
      status: RideStatus.onTheWay,
      driver: driver,
      onTheWayAt: at,
      pickupAt: pickupAt,
      dropAt: pickupAt.add(Duration(minutes: r.travelMinutes)),
      onMyWayOpensAt: pickupAt.subtract(const Duration(minutes: 60)),
      setsOffBy: at,
    );
    // About 1.3 km from the pickup: 6 minutes by auto.
    _positions[id] = (GeoPoint(r.pickup.lat + 0.0115, r.pickup.lng), at);
    if (demoRideAfter != null && _script == null) {
      // Demo mode: the driver plays the ride out by himself.
      final script = FakeRideScript(
        departAt: at,
        pickup: r.pickup,
        drop: r.drop,
        tripMinutes: r.travelMinutes,
        approachMinutes: oneTimeApproachMinutes,
        speed: rideSpeed,
      );
      _rides[id] = _rides[id]!.copyWith(pickupAt: script.pickupAt, dropAt: script.endAt);
      _script = script;
      _scriptedRideId = id;
    }
  }

  RideOffer? _offerOf(String id) {
    final s = _searches[id];
    if (s == null) return null;
    return RideOffer(id: 'of_$id', round: s.$1, status: OfferStatus.open, expiresAt: s.$2);
  }

  /// R6's worked-out fields: cancelling, the ETA, the offer, "Make it a
  /// weekly ride", "Book a one-time ride".
  Ride _oneTimeView(Ride r) {
    final now = _now();
    final bookOneTime = r.status == RideStatus.failed && oneTimeRidesEnabled;
    if (!r.isOneTime) return r.copyWith(bookOneTime: bookOneTime);
    final tooClose = r.pickupAt.difference(now) < const Duration(hours: 1);
    final canCancel = switch (r.status) {
      RideStatus.needsDriver => !(r.bookedForLater && tooClose),
      RideStatus.assigned => !tooClose,
      RideStatus.onTheWay => r.pickedUpAt == null,
      _ => false,
    };
    final onTheWay = r.status == RideStatus.onTheWay && r.arrivedAt == null;
    final eta = onTheWay ? (r.pickupAt.difference(now).inSeconds / 60).ceil() : null;
    return r.copyWith(
      bookOneTime: bookOneTime,
      canCancel: canCancel,
      cancelNeedsReason: r.status == RideStatus.onTheWay && r.arrivedAt != null && r.pickedUpAt == null,
      cancelUntil: r.bookedForLater ? r.pickupAt.subtract(const Duration(hours: 1)) : null,
      offer: _offerOf(r.id),
      clearOffer: !_searches.containsKey(r.id),
      etaMinutes: eta == null ? null : (eta < 1 ? 1 : eta),
      clearEta: eta == null,
      makeItWeekly: r.status == RideStatus.completed
          ? MakeItWeekly(
              pickup: r.pickup,
              drop: r.drop,
              rideType: r.rideType,
              weekday: r.date.weekday,
              pickupTime: r.pickupAt.hour * 60 + r.pickupAt.minute - (r.pickupAt.minute % 5),
            )
          : null,
    );
  }

  /// rides.next's one-time part (R6.7): searching, booked or on the way, or
  /// failed or ended in the last hour.
  List<Ride> _oneTimeNext(DateTime now) {
    final hourAgo = now.subtract(const Duration(hours: 1));
    return [
      for (final r in _sorted())
        if (r.isOneTime && !_dismissed.contains(r.id))
          if (r.status == RideStatus.needsDriver ||
              r.status == RideStatus.assigned ||
              r.status == RideStatus.onTheWay ||
              ((r.completedAt ?? r.noShowAt ?? r.failedAt)?.isAfter(hourAgo) ?? false))
            r,
    ];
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

/// Suresh, who takes rides and weekdays that went to another driver.
Driver demoCoverDriver(RideType type) => Driver(
      id: 'd_suresh',
      name: 'Suresh Babu',
      vehicle: type == RideType.auto ? 'Yellow auto · 3 seats' : 'Silver ${type.shortLabel} · AC',
      plate: 'KA 01 CD 5678',
      rating: 4.7,
      upiId: 'suresh@okicici',
      phone: '9000000204',
      rideType: type,
    );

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
