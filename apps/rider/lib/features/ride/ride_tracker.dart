import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../core/api.dart';
import '../../core/clock.dart';
import '../../core/models.dart';

/// Follows one ride while its screen is open: asks for ride.live every
/// [every] (10 seconds, as the spec says).
///
/// * [every] null: no timer (tests); [poll] still asks on demand.
/// * Stops asking while the app is in the background, and asks straight
///   away when it comes back.
/// * Stops for good once the ride is over (completed, no-show, …).
class RideTracker extends ChangeNotifier with WidgetsBindingObserver {
  RideTracker({
    required this.api,
    required this.rideId,
    required this.clock,
    this.every = const Duration(seconds: 10),
    Ride? initial,
  }) : ride = initial;

  final RiderApi api;
  final String rideId;
  final Clock clock;
  final Duration? every;

  /// The ride as last read.
  Ride? ride;

  /// The last live view; null until the first answer.
  LiveRide? live;
  Object? error;
  Timer? _timer;
  bool _started = false;
  bool _disposed = false;
  bool _inFlight = false;

  RidePhase? get phase => ride?.phase;

  bool get polling => _timer != null;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    await poll();
    _schedule();
  }

  /// Asks for the live view now. Safe to call any time.
  Future<void> poll() async {
    if (_inFlight || _disposed) return;
    _inFlight = true;
    try {
      final next = await api.live(rideId);
      if (_disposed) return;
      live = next;
      ride = next.ride;
      error = null;
      if (next.phase.isOver) _stop();
    } on ApiException catch (e) {
      error = e; // Keep showing the last view; try again on the next tick.
    } finally {
      _inFlight = false;
    }
    _notify();
  }

  /// Takes a ride an action returned (paid, rated, …).
  void update(Ride r) {
    ride = r;
    _notify();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    final e = every;
    if (e == null || _disposed || (phase?.isOver ?? false)) return;
    _timer = Timer.periodic(e, (_) => poll());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started || _disposed) return;
    if (state == AppLifecycleState.resumed) {
      poll();
      _schedule();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _stop();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stop();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
