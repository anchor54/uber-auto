import 'dart:async';

import 'api.dart';
import 'models.dart';

/// Where the phone is. The app reads it every 10 seconds while a ride is on
/// the way and sends it to the backend (ride.location).
///
/// Behind an interface so tests and demo mode use [FakeLocationSource] or
/// [SimulatedLocationSource]; real builds use [NoLocationSource] until a GPS
/// plugin is added (see README), so nothing is sent from them yet.
abstract class LocationSource {
  /// The current position, or null when it isn't known (no permission, no fix).
  Future<LocationFix?> current();

  /// The ride's pickup (then its drop-off): lets a simulated source drive
  /// towards it. Real sources ignore it.
  void aimAt(OfferPlace target) {}
}

/// Knows no position: nothing is sent.
class NoLocationSource extends LocationSource {
  @override
  Future<LocationFix?> current() async => null;
}

/// Hands out [fixes] in order, then repeats the last. Counts the reads.
class FakeLocationSource extends LocationSource {
  FakeLocationSource([List<LocationFix>? fixes])
      : fixes = fixes ?? const [LocationFix(lat: 12.9532, lng: 77.6245, accuracy: 12)];

  final List<LocationFix> fixes;
  int reads = 0;
  OfferPlace? target;

  @override
  Future<LocationFix?> current() async {
    if (fixes.isEmpty) return null;
    final f = fixes[reads < fixes.length ? reads : fixes.length - 1];
    reads++;
    return f;
  }

  @override
  void aimAt(OfferPlace target) => this.target = target;
}

/// Demo mode: starts about 2 km north of the target and covers a fifth of
/// the way each read, so the rider's map shows the driver coming.
class SimulatedLocationSource extends LocationSource {
  LocationFix? _at;
  OfferPlace? _target;

  @override
  void aimAt(OfferPlace target) {
    if (_target?.label == target.label && _target?.lat == target.lat) return;
    _target = target;
    _at ??= LocationFix(lat: target.lat + 0.018, lng: target.lng, accuracy: 15);
  }

  @override
  Future<LocationFix?> current() async {
    final t = _target;
    final at = _at;
    if (t == null || at == null) return at;
    final next = LocationFix(lat: at.lat + (t.lat - at.lat) * 0.2, lng: at.lng + (t.lng - at.lng) * 0.2, accuracy: 15);
    _at = next;
    return next;
  }
}

/// Sends the phone's position for one ride: once at [start], then every
/// [every] (10 s) until [stop], or until the backend answers 409
/// `not_on_the_way` (the ride is over). [every] null: only the first send
/// (tests). Never runs once stopped, so a closed screen sends nothing.
class LocationSender {
  LocationSender({required this.api, required this.rideId, required this.source, this.every, this.onStopped});

  final DriverApi api;
  final String rideId;
  final LocationSource source;
  final Duration? every;

  /// Called when the backend says the ride isn't on the way any more.
  final void Function()? onStopped;

  Timer? _timer;
  bool _stopped = false;
  bool _sending = false;

  /// Positions sent so far.
  int sent = 0;

  /// The last position read, for the navigation strip's distance.
  LocationFix? last;

  bool get running => !_stopped;

  void start() {
    if (_stopped || _timer != null) return;
    sendNow();
    final e = every;
    if (e != null) _timer = Timer.periodic(e, (_) => sendNow());
  }

  Future<void> sendNow() async {
    if (_stopped || _sending) return;
    _sending = true;
    try {
      final fix = await source.current();
      if (fix == null || _stopped) return;
      last = fix;
      await api.sendLocation(rideId, fix.lat, fix.lng, fix.accuracy ?? 0);
      sent++;
    } on ApiException catch (e) {
      if (e.code == 'not_on_the_way') {
        stop();
        onStopped?.call();
      }
      // Anything else (offline): try again on the next tick.
    } finally {
      _sending = false;
    }
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }
}
