import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/api.dart';
import '../../core/location.dart';
import '../../core/models.dart';

/// The one-time switch (D6.0) for the signed-in app: its state as the
/// backend last said, turning it on and off, and, while it is on, the phone's
/// position every [locationEvery] (30 s; ride.location without a ride) and a
/// look for new requests every [requestsEvery].
///
/// Made by the driver shell and found by any screen through [of] (pushed
/// ride screens sit outside the shell). Timers stop on [dispose] and when
/// the switch goes off.
///
/// No GPS plugin yet ([NoLocationSource] in real builds): when the source
/// knows no position, [fallback] (where the driver was last: their last
/// drop-off, else their next pickup) is sent instead, so the backend still
/// sees the driver as near.
class OneTimeController extends ChangeNotifier {
  OneTimeController({
    required this.api,
    required this.source,
    this.locationEvery = const Duration(seconds: 30),
    this.requestsEvery,
  }) {
    _byApi[api] = this;
  }

  final DriverApi api;
  final LocationSource source;
  final Duration? locationEvery;

  /// How often to look for a new request while the switch is on (real
  /// builds have no push channel yet). Null: only on pushes and reads.
  final Duration? requestsEvery;

  static final _byApi = Expando<OneTimeController>();

  /// The controller of the app running on [api], if one is running.
  static OneTimeController? of(DriverApi api) => _byApi[api];

  /// Where to say the driver is when the phone knows no position.
  LocationFix? fallback;

  /// Called on every look for requests (the shell shows a ringing one).
  VoidCallback? onLookForRequests;

  OneTimeStatus? _status;
  Timer? _location;
  Timer? _requests;
  bool _busy = false;
  bool _disposed = false;
  bool _sending = false;

  OneTimeStatus? get status => _status;
  bool get open => _status?.open ?? false;
  bool get busy => _busy;

  /// Takes the switch as the backend has it (Today's run carries it too).
  void take(OneTimeStatus? s) {
    if (s == null || _disposed) return;
    _status = s;
    _sync();
    notifyListeners();
  }

  Future<OneTimeStatus?> refresh() async {
    try {
      final s = await api.oneTimeRequests();
      take(s);
      return s;
    } on ApiException {
      return _status;
    }
  }

  /// Turns the switch on or off. Throws [ApiException] (`not_eligible`).
  Future<OneTimeStatus> set(bool open) async {
    _busy = true;
    notifyListeners();
    try {
      final fix = open ? await _fix() : null;
      final s = await api.setOneTimeRequests(open, lat: fix?.lat, lng: fix?.lng);
      take(s);
      return s;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<LocationFix?> _fix() async => await source.current() ?? fallback;

  void _sync() {
    if (open) {
      final every = locationEvery;
      if (_location == null && every != null) _location = Timer.periodic(every, (_) => sendLocation());
      final look = requestsEvery;
      if (_requests == null && look != null) _requests = Timer.periodic(look, (_) => onLookForRequests?.call());
    } else {
      _location?.cancel();
      _location = null;
      _requests?.cancel();
      _requests = null;
    }
  }

  /// Sends the position once (the timer's work).
  Future<void> sendLocation() async {
    if (_sending || !open || _disposed) return;
    _sending = true;
    try {
      final fix = await _fix();
      if (fix == null || !open || _disposed) return;
      await api.sendLocationIdle(fix.lat, fix.lng, fix.accuracy ?? 0);
    } on ApiException catch (e) {
      // The switch went off on the server (On my way, the sweeper).
      if (e.code == 'not_on_the_way') await refresh();
    } finally {
      _sending = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _location?.cancel();
    _requests?.cancel();
    if (identical(_byApi[api], this)) _byApi[api] = null;
    super.dispose();
  }
}
