import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api.dart';
import 'api_json.dart';
import 'models.dart';
import 'session_store.dart';

/// [RiderApi] over HTTP against the backend in backend/.
///
/// Keeps the session token in [store] so the rider stays signed in. Any 401
/// clears the saved token: the next launch starts at Welcome.
class HttpRiderApi implements RiderApi {
  HttpRiderApi({
    required String baseUrl,
    required this.store,
    http.Client? client,
    this.timeout = const Duration(seconds: 20),
  })  : baseUrl = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl,
        _client = client ?? http.Client();

  final String baseUrl;
  final SessionStore store;
  final Duration timeout;
  final http.Client _client;
  String? _token;

  static const _offline = ApiException('network', "Can't reach the server. Check your connection and try again.");

  Future<Map<String, String>> _headers({bool json = false}) async {
    _token ??= await store.read();
    return {
      if (json) 'content-type': 'application/json',
      if (_token != null) 'authorization': 'Bearer $_token',
    };
  }

  Future<Object?> _send(String method, String path, {Object? body, Map<String, String>? query}) async {
    final uri = Uri.parse('$baseUrl$path').replace(queryParameters: query);
    final request = http.Request(method, uri)..headers.addAll(await _headers(json: body != null));
    if (body != null) request.body = jsonEncode(body);
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(request).timeout(timeout));
    } on TimeoutException {
      throw _offline;
    } on http.ClientException {
      throw _offline;
    }
    final decoded = res.body.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode >= 200 && res.statusCode < 300) return decoded;
    if (res.statusCode == 401 && _token != null) {
      _token = null;
      await store.clear();
    }
    final err = decoded is Map<String, Object?> ? decoded : const <String, Object?>{};
    final state = err['state'];
    throw ApiException(
      (err['code'] as String?) ?? (err['error'] as String?) ?? 'http_${res.statusCode}',
      (err['message'] as String?) ?? 'Something went wrong. Try again.',
      // A series in the state (e.g. 409 already_assigned) comes back as a Series.
      state: state is Map<String, Object?> && state.containsKey('slots') && state.containsKey('rider_id')
          ? _seriesOrRaw(state)
          : (state is Map<String, Object?> && state.containsKey('pickup_at') ? _rideOrRaw(state) : state),
      extra: {
        for (final e in err.entries)
          if (e.key != 'code' && e.key != 'message' && e.key != 'state' && e.key != 'error') e.key: e.value,
      },
    );
  }

  static Object _seriesOrRaw(Map<String, Object?> j) {
    try {
      return seriesFromJson(j);
    } catch (_) {
      return j;
    }
  }

  static Object _rideOrRaw(Map<String, Object?> j) {
    try {
      return rideFromJson(j);
    } catch (_) {
      return j;
    }
  }

  Future<Map<String, Object?>> _get(String path, {Map<String, String>? query}) async =>
      (await _send('GET', path, query: query)) as Map<String, Object?>;

  Future<Object?> _post(String path, Object body) => _send('POST', path, body: body);

  @override
  Future<RiderProfile?> restoreSession() async {
    if ((await store.read()) == null) return null;
    try {
      return riderFromJson(await _get('/v1/me'));
    } on ApiException catch (e) {
      // Offline at launch: keep the token and let Home retry. Only a
      // rejected session sends the rider back to Welcome.
      if (e.code == 'network') rethrow;
      return null;
    }
  }

  @override
  Future<void> sendOtp(String phone) async {
    await _post('/v1/auth/otp', {'phone': phone});
  }

  @override
  Future<RiderProfile> verifyOtp(String phone, String code) async {
    final res = (await _post('/v1/auth/verify', {'phone': phone, 'code': code})) as Map<String, Object?>;
    _token = res['token'] as String;
    await store.write(_token!);
    return riderFromJson((res['user'] ?? res['rider']) as Map<String, Object?>);
  }

  @override
  Future<List<Place>> searchPlaces(String query) async {
    final res = await _get('/v1/places', query: {'q': query});
    return [for (final p in res['places'] as List) placeFromJson(p as Map<String, Object?>)];
  }

  /// The config's ride types, each priced by a preview of [request] with that
  /// type. A type the backend refuses for this route is left out.
  @override
  Future<List<RideTypeOption>> rideTypeOptions(CommuteRequest request) async {
    final res = await _get('/v1/ride-types', query: {'flow': 'recurring'});
    final types = [
      for (final t in res['ride_types'] as List)
        if (RideTypeInfo.tryKey((t as Map<String, Object?>)['ride_type'] as String?) case final type?) type,
    ];
    final fares = await Future.wait([
      for (final type in types)
        previewSeries(CommuteRequest(
          pickup: request.pickup,
          drop: request.drop,
          slots: request.slots,
          rideType: type,
          preferences: request.preferences,
          usualPayment: request.usualPayment,
          startDate: request.startDate,
        )).then<int?>((p) => p.suggestedFare).catchError((Object e) {
          if (e is ApiException && e.code == 'ride_type_not_allowed') return null;
          throw e;
        }),
    ]);
    return [
      for (var i = 0; i < types.length; i++)
        if (fares[i] != null) RideTypeOption(type: types[i], fare: fares[i]!),
    ];
  }

  @override
  Future<SeriesPreview> previewSeries(CommuteRequest request) async =>
      seriesPreviewFromJson((await _post('/v1/series/preview', commuteRequestToJson(request))) as Map<String, Object?>);

  @override
  Future<Series> createSeries(CommuteRequest request) async =>
      seriesFromJson((await _post('/v1/series', commuteRequestToJson(request))) as Map<String, Object?>);

  @override
  Future<Series> getSeries(String id) async => seriesFromJson(await _get('/v1/series/$id'));

  @override
  Future<List<Series>> listSeries() async {
    final res = await _get('/v1/series');
    return [for (final s in res['series'] as List) seriesFromJson(s as Map<String, Object?>)];
  }

  @override
  Future<void> cancelRequest(String id) async {
    await _post('/v1/series/$id/cancel-request', const <String, Object?>{});
  }

  @override
  Future<Series> retrySeries(String id, {CommuteRequest? changes}) async => seriesFromJson(
      (await _post('/v1/series/$id/retry', changes == null ? const <String, Object?>{} : commuteRequestToJson(changes))) as Map<String, Object?>);

  @override
  Future<HomeData> home() async {
    final results = await Future.wait([_get('/v1/me'), listSeries()]);
    final series = results[1] as List<Series>;
    return HomeData(
      profile: riderFromJson(results[0] as Map<String, Object?>),
      series: [for (final s in series) if (s.status != SeriesStatus.ended) s],
    );
  }

  // ---- flow R2 ----

  List<Ride> _rideList(Map<String, Object?> res) => [for (final r in res['rides'] as List) rideFromJson(r as Map<String, Object?>)];

  @override
  Future<List<Ride>> nextRides() async {
    final list = _rideList(await _get('/v1/rides/next'));
    if (_dismissed.isEmpty) return list;
    // A failed ride the rider said "Got it" to: its series' following ride instead.
    final out = <Ride>[];
    for (final r in list) {
      if (!_dismissed.contains(r.id)) {
        out.add(r);
        continue;
      }
      final later = await rides(from: r.date, days: 14);
      final next = later
          .where((x) =>
              x.seriesId == r.seriesId &&
              x.pickupAt.isAfter(r.pickupAt) &&
              x.status != RideStatus.cancelled &&
              !_dismissed.contains(x.id))
          .firstOrNull;
      if (next != null) out.add(next);
    }
    return out;
  }

  /// R4.3 "Got it": failed rides not to show again.
  final Set<String> _dismissed = {};

  @override
  Future<void> dismissRide(String rideId) async {
    _dismissed.add(rideId);
  }

  @override
  Future<List<Ride>> rides({DateTime? from, int days = 14}) async => _rideList(await _get('/v1/rides', query: {
        if (from != null) 'from': dateKey(from),
        'days': '$days',
      }));

  @override
  Future<Ride> ride(String id) async => rideFromJson(await _get('/v1/rides/$id'));

  @override
  Future<LiveRide> live(String id) async => liveRideFromJson(await _get('/v1/rides/$id/live'));

  @override
  Future<void> runningLate(String id) async {
    await _post('/v1/rides/$id/running-late', const <String, Object?>{});
  }

  @override
  Future<Ride> markPaid(String id, PaymentMethod mark) async =>
      rideFromJson((await _post('/v1/rides/$id/paid', {'mark': paymentKey(mark)})) as Map<String, Object?>);

  @override
  Future<Ride> rate(String id, {required int stars, List<String> tags = const [], String? note}) async => rideFromJson(
      (await _post('/v1/rides/$id/rate', ratingToJson(RideRating(stars: stars, tags: tags, note: note)))) as Map<String, Object?>);

  @override
  Future<void> registerDevice(String pushToken, String platform) async {
    await _send('PUT', '/v1/devices', body: {'fcm_token': pushToken, 'platform': platform});
  }
  // ---- flow R3 ----

  Map<String, Object?> _map(Object? v) => v as Map<String, Object?>;

  @override
  Future<ScheduleMonth> schedule(String seriesId, DateTime month) async =>
      scheduleFromJson(await _get('/v1/series/$seriesId/schedule', query: {'month': monthKey(month)}));

  @override
  Future<List<Ride>> skipRides(List<String> rideIds) async => _rideList(_map(await _post('/v1/rides/skip', {'ride_ids': rideIds})));

  @override
  Future<List<Ride>> skipDate(String seriesId, DateTime date, Set<RideDirection> directions) async =>
      _rideList(_map(await _post('/v1/rides/skip', {
        'series_id': seriesId,
        'date': dateKey(date),
        'directions': [for (final d in RideDirection.values) if (directions.contains(d)) directionKey(d)],
      })));

  @override
  Future<ChangePreview> unskipPreview(String rideId) async =>
      changePreviewFromJson(_map(await _post('/v1/rides/$rideId/unskip/preview', const <String, Object?>{})));

  @override
  Future<Ride> unskip(String rideId, {bool confirmDriverChange = false}) async =>
      rideFromJson(_map(await _post('/v1/rides/$rideId/unskip', {'confirm_driver_change': confirmDriverChange})));

  @override
  Future<ChangePreview> changeTimePreview(String rideId, {required int time, TimingMode? timing}) async =>
      changePreviewFromJson(_map(await _post('/v1/rides/$rideId/change-time/preview', timeToJson(time, timing))));

  @override
  Future<Ride> changeTime(String rideId, {required int time, TimingMode? timing, bool confirmDriverChange = false}) async =>
      rideFromJson(_map(await _post('/v1/rides/$rideId/change-time', {
        ...timeToJson(time, timing),
        'confirm_driver_change': confirmDriverChange,
      })));

  @override
  Future<ChangePreview> changeDatePreview(String seriesId, DateTime date, RideDirection direction,
          {required int time, TimingMode? timing}) async =>
      changePreviewFromJson(_map(await _post('/v1/series/$seriesId/dates/${dateKey(date)}/change-time/preview', {
        'direction': directionKey(direction),
        ...timeToJson(time, timing),
      })));

  @override
  Future<Ride> changeDate(String seriesId, DateTime date, RideDirection direction,
          {required int time, TimingMode? timing, bool confirmDriverChange = false}) async =>
      rideFromJson(_map(await _post('/v1/series/$seriesId/dates/${dateKey(date)}/change-time', {
        'direction': directionKey(direction),
        ...timeToJson(time, timing),
        'confirm_driver_change': confirmDriverChange,
      })));

  Map<String, Object?> _slotsBody(Set<int> weekdays, RideDirection direction, int time, TimingMode? timing) => {
        'weekdays': weekdays.toList()..sort(),
        'direction': directionKey(direction),
        ...timeToJson(time, timing),
      };

  @override
  Future<List<SlotChange>> changeSlotsPreview(String seriesId,
      {required Set<int> weekdays, RideDirection direction = RideDirection.outbound, required int time, TimingMode? timing}) async {
    final res = _map(await _post('/v1/series/$seriesId/slots/change-time/preview', _slotsBody(weekdays, direction, time, timing)));
    return [for (final w in res['weekdays'] as List) slotChangeFromJson(_map(w))];
  }

  @override
  Future<SlotChangeResult> changeSlots(String seriesId,
      {required Set<int> weekdays,
      RideDirection direction = RideDirection.outbound,
      required int time,
      TimingMode? timing,
      bool confirmDriverChange = false}) async {
    final res = _map(await _post('/v1/series/$seriesId/slots/change-time', {
      ..._slotsBody(weekdays, direction, time, timing),
      'confirm_driver_change': confirmDriverChange,
    }));
    return SlotChangeResult(
      weekdays: [for (final w in res['weekdays'] as List) slotChangeFromJson(_map(w))],
      series: res['series'] is Map<String, Object?> ? seriesFromJson(_map(res['series'])) : null,
    );
  }

  @override
  Future<PauseResult> pause(String seriesId, {required DateTime from, required DateTime backOn}) async =>
      pauseResultFromJson(_map(await _post('/v1/series/$seriesId/pause', {'from_date': dateKey(from), 'back_on': dateKey(backOn)})));

  @override
  Future<PauseResult> endPause(String seriesId, {DateTime? backOn}) async => pauseResultFromJson(
      _map(await _post('/v1/series/$seriesId/end-pause', {if (backOn != null) 'back_on': dateKey(backOn)})));

  @override
  Future<void> cancelPause(String seriesId) async {
    await _post('/v1/series/$seriesId/cancel-pause', const <String, Object?>{});
  }

  // ---- flow R6 ----

  @override
  Future<RiderProfile> me() async => riderFromJson(await _get('/v1/me'));

  /// The backend keeps no saved-places list yet: the rider's regular pickups
  /// and drop-offs, then the drop-offs of the last two weeks' one-time rides.
  @override
  Future<List<SavedPlace>> savedPlaces() async {
    final out = <SavedPlace>[];
    final seen = <String>{};
    void add(SavedPlace p) {
      if (seen.add(p.place.title.toLowerCase())) out.add(p);
    }

    try {
      for (final s in await listSeries()) {
        if (s.status == SeriesStatus.ended) continue;
        add(SavedPlace(label: s.pickup.title, place: s.pickup));
        add(SavedPlace(label: s.drop.title, place: s.drop));
      }
    } on ApiException {
      // A nicety: the rider can still search.
    }
    try {
      final today = DateTime.now();
      final recent = await rides(from: DateTime(today.year, today.month, today.day - 14), days: 15);
      for (final r in recent.reversed) {
        if (r.isOneTime) add(SavedPlace(label: r.drop.title, place: r.drop, recentAt: r.pickupAt));
      }
    } on ApiException {
      // As above.
    }
    return out;
  }

  @override
  Future<OneTimeQuote> oneTimeQuote({required Place pickup, required Place drop, DateTime? pickupAt}) async =>
      oneTimeQuoteFromJson(_map(await _post('/v1/one-time-rides/quote', oneTimeWhereToJson(pickup, drop, pickupAt))),
          pickup: pickup, drop: drop);

  @override
  Future<Ride> bookOneTime({
    required Place pickup,
    required Place drop,
    DateTime? pickupAt,
    required RideType rideType,
    PaymentMethod? payment,
  }) async =>
      oneTimeBookingFromJson(_map(await _post('/v1/one-time-rides', {
        ...oneTimeWhereToJson(pickup, drop, pickupAt),
        'ride_type': rideType.configKey,
        if (payment != null) 'payment_method': paymentKey(payment),
      })));

  @override
  Future<Ride> retryOneTime(String rideId) async =>
      oneTimeBookingFromJson(_map(await _post('/v1/one-time-rides/$rideId/retry', const <String, Object?>{})));

  @override
  Future<Ride> cancelRide(String id, {String? reason}) async {
    final why = reason?.trim();
    return rideFromJson(_map(await _post('/v1/rides/$id/cancel', {if (why != null && why.isNotEmpty) 'reason': why})));
  }

  // ---- flow R5 ----

  @override
  Future<AccountSummary> account() async => accountFromJson(await _get('/v1/account'));

  @override
  Future<HistoryMonth> history([DateTime? month]) async =>
      historyFromJson(await _get('/v1/rides/history', query: month == null ? null : {'month': monthKey(month)}));

  @override
  Future<Series> setUsualPayment(String seriesId, PaymentMethod method) async =>
      seriesFromJson(_map(await _post('/v1/series/$seriesId/usual-payment', {'usual_payment': paymentKey(method)})));

  @override
  Future<EndPreview> endPreview(String seriesId) async =>
      endPreviewFromJson(_map(await _post('/v1/series/$seriesId/end/preview', const <String, Object?>{})));

  @override
  Future<EndResult> endSeries(String seriesId, {String? lastRideId, bool now = false, String? reason}) async =>
      endResultFromJson(_map(await _post('/v1/series/$seriesId/end', {
        if (now) 'now': true else 'last_ride_id': lastRideId,
        if (reason != null) 'reason': reason,
      })));

  @override
  Future<KeepResult> keepSeries(String seriesId) async =>
      keepResultFromJson(_map(await _post('/v1/series/$seriesId/keep', const <String, Object?>{})));

  /// Tells the server (best effort: offline, the session is still forgotten
  /// here) and clears the saved token.
  @override
  Future<void> signOut({String? pushToken}) async {
    try {
      await _post('/v1/auth/sign-out', {if (pushToken != null) 'fcm_token': pushToken});
    } on ApiException {
      // Signed out here either way.
    } finally {
      _token = null;
      _dismissed.clear();
      await store.clear();
    }
  }
}
