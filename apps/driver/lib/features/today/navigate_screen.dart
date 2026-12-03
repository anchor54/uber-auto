import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/dialer.dart';
import '../../core/location.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/route_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../one_time/one_time_summary_screen.dart';
import 'ride_complete_screen.dart';
import 'rider_not_here_screen.dart';
import 'run_format.dart';

/// How many times the driver called each rider, by ride id (D3.3's
/// "Called {n} times").
final Map<String, int> callsMade = {};

/// Calls the rider of [ride] and counts it.
Future<void> callRider(BuildContext context, DriverRide ride) async {
  final phone = ride.rider.phone;
  if (phone == null) {
    showInfo(context, "${ride.rider.firstName}'s number isn't available.");
    return;
  }
  callsMade[ride.id] = (callsMade[ride.id] ?? 0) + 1;
  await callNumber(context, phone);
}

/// The ride after On my way: D3.2 Pickup until Start ride, then D3.4
/// Drop-off until End ride (then D3.6 Ride complete).
///
/// * Pickup: the navigation strip, the rider's card with Call, I've arrived
///   (until tapped), then Start ride (no PIN step for now), the 10-minute
///   wait note, and "Rider not here?" (enabled 10 minutes after the later of
///   arrival and pickup; "Available at {time}" before).
/// * Drop-off: the navigation card, SOS, "Dropping {rider} · arrive {time}",
///   the drop-off, progress, End ride.
///
/// While the ride is on the way the phone's position is sent every
/// [AppScope.locationEvery] (10 s); it stops when the screen closes or the
/// backend says the ride isn't on the way.
class NavigateScreen extends StatefulWidget {
  const NavigateScreen({super.key, required this.ride});

  final DriverRide ride;

  @override
  State<NavigateScreen> createState() => _NavigateScreenState();
}

class _NavigateScreenState extends State<NavigateScreen> {
  late DriverRide _ride = widget.ride;
  LocationSender? _sender;
  LocationSource? _source;
  Timer? _waitTimer;
  Timer? _tick;
  StreamSubscription<String>? _pushes;
  DriverRide? _next;
  bool _busy = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    _source = scope.location;
    _startSending();
    _armWait();
    final every = scope.tickEvery;
    if (every != null) {
      _tick = Timer.periodic(every, (_) {
        if (mounted) setState(() {});
      });
    }
    _loadNext();
    // "Priya is running about 5 minutes late" and other ride pushes.
    _pushes = scope.api.pushes.where((k) => k.startsWith('ride_')).listen((_) => _refresh());
  }

  @override
  void dispose() {
    _pushes?.cancel();
    _sender?.stop();
    _waitTimer?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  void _startSending() {
    final source = _source;
    if (source == null || _ride.status != RideStatus.onTheWay) return;
    source.aimAt(_ride.pickedUpAt == null ? _ride.pickup : _ride.drop);
    if (_sender != null) return;
    final scope = AppScope.of(context);
    _sender = LocationSender(
      api: scope.api,
      rideId: _ride.id,
      source: source,
      every: scope.locationEvery,
      onStopped: _refresh,
    )..start();
  }

  /// Redraws when "Rider not here?" opens.
  void _armWait() {
    _waitTimer?.cancel();
    _waitTimer = null;
    if (_ride.phase != RunPhase.toPickup && _ride.phase != RunPhase.atPickup) return;
    final now = AppScope.of(context).clock.now();
    final opens = _ride.waitEndsAt;
    if (!opens.isAfter(now)) return;
    _waitTimer = Timer(opens.difference(now) + const Duration(milliseconds: 200), () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _loadNext() async {
    try {
      final run = await AppScope.of(context).api.run(from: _ride.date);
      if (mounted) setState(() => _next = nextAfter(_ride, run.rides));
    } on ApiException {
      // The next pickup is only for the wait note.
    }
  }

  Future<void> _refresh() async {
    try {
      final r = await AppScope.of(context).api.ride(_ride.id);
      if (mounted) _show(r);
    } on ApiException {
      // Keep what's on screen.
    }
  }

  /// A new state of the ride: completed and no-show leave this screen.
  void _show(DriverRide r) {
    if (r.phase == RunPhase.completed) {
      _sender?.stop();
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => r.isOneTime ? OneTimeSummaryScreen(ride: r) : RideCompleteScreen(ride: r)));
      return;
    }
    if (r.phase.isOver) {
      _sender?.stop();
      // D6: the rider cancelled a one-time ride.
      if (r.status == RideStatus.cancelled) showInfo(context, '${r.rider.firstName} cancelled the ride.');
      Navigator.of(context).pop();
      return;
    }
    setState(() => _ride = r);
    _armWait();
    _startSending();
  }

  Future<void> _act(Future<DriverRide> Function() call) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await call();
      if (!mounted) return;
      setState(() => _busy = false);
      _show(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showInfo(context, rideErrorMessage(e));
      final state = e.state;
      if (state is DriverRide) _show(state);
    }
  }

  Future<void> _riderNotHere() async {
    final r = await Navigator.of(context).push<DriverRide>(MaterialPageRoute(builder: (_) => RiderNotHereScreen(ride: _ride, next: _next)));
    if (!mounted) return;
    if (r != null && r.phase == RunPhase.noShow) {
      _sender?.stop();
      Navigator.of(context).pop();
      return;
    }
    _refresh();
  }

  Future<void> _sos() async {
    final call = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.cardRaised,
        title: const Text('Call 112?'),
        content: const Text("This calls India's emergency number."),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(key: labelKey('Call 112'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Call 112')),
        ],
      ),
    );
    if (call == true && mounted) await callNumber(context, emergencyNumber);
  }

  @override
  Widget build(BuildContext context) {
    final dropping = _ride.phase == RunPhase.toDrop;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            FlowHeader(
              label: dropping ? 'Drop-off' : 'Pickup',
              trailing: dropping
                  ? SizedBox(
                      height: 40,
                      child: FilledButton(
                        key: labelKey('SOS'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.red,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _sos,
                        child: Text('SOS', style: AppText.body(14, weight: FontWeight.w700, color: AppColors.onYellow)),
                      ),
                    )
                  : null,
            ),
            _strip(dropping ? _ride.drop : _ride.pickup),
            Expanded(
              child: ListView(
                key: Key(dropping ? 'nav.dropOff' : 'nav.pickup'),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                children: dropping ? _dropOff() : _pickup(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: _mainButton(),
            ),
          ],
        ),
      ),
    );
  }

  /// "3.2 km · Head to Koramangala", with Open in maps.
  Widget _strip(OfferPlace to) {
    final at = _sender?.last;
    final distance = at == null ? null : formatDistance(straightKm(at.lat, at.lng, to.lat, to.lng) * 1.4);
    return Container(
      key: const Key('nav.strip'),
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: BoxDecoration(color: AppColors.green, borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          const Icon(Icons.navigation, color: AppColors.onYellow, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              distance == null ? 'Head to ${to.label}' : '$distance · Head to ${to.label}',
              style: AppText.body(15, weight: FontWeight.w600, color: AppColors.onYellow),
            ),
          ),
          LinkButton(label: 'Open in maps', color: AppColors.onYellow, onPressed: () => navigateTo(context, to)),
        ],
      ),
    );
  }

  List<Widget> _pickup() {
    final r = _ride;
    final now = AppScope.of(context).clock.now();
    final first = r.rider.firstName;
    final mins = minutesUntil(r.pickupAt, now);
    final arrived = r.arrivedAt;
    final waitOpen = !now.isBefore(r.waitEndsAt);
    final nextPickup = _next == null ? '' : ' and head to your ${formatClock(_next!.pickupAt)} pickup';
    return [
      RouteMap(pickup: r.pickup, drop: r.drop, height: 170),
      const SizedBox(height: 12),
      CardBox(
        child: Row(
          children: [
            Avatar(r.rider.initials, size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(arrived != null ? 'Picking up · at ${formatClock(arrived)}' : 'Picking up · $mins min',
                      key: const Key('nav.pickingUp'), style: AppText.body(12, weight: FontWeight.w600, color: AppColors.yellow)),
                  const SizedBox(height: 2),
                  Text(r.rider.firstName, key: const Key('nav.rider'), style: AppText.body(16, weight: FontWeight.w600)),
                  Text(r.pickup.label, style: AppText.body(13, color: AppColors.muted)),
                ],
              ),
            ),
            OutlineButtonBox(label: 'Call', expand: false, onPressed: () => callRider(context, r)),
          ],
        ),
      ),
      if (r.riderRunningLate) ...[
        const SizedBox(height: 10),
        CardBox(
          key: const Key('nav.late'),
          color: AppColors.cardRaised,
          child: Text('$first is running about 5 minutes late.', style: AppText.body(14, color: AppColors.orange, weight: FontWeight.w600)),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        'Wait up to 10 minutes. After that you can mark a no-show$nextPickup.',
        key: const Key('nav.waitNote'),
        style: AppText.body(13, color: AppColors.muted, height: 1.4),
      ),
      const SizedBox(height: 4),
      Row(
        children: [
          LinkButton(
            label: 'Rider not here?',
            color: waitOpen ? AppColors.yellow : AppColors.muted,
            onPressed: waitOpen ? _riderNotHere : null,
          ),
          if (!waitOpen)
            Text('Available at ${formatClock(r.waitEndsAt)}', key: const Key('nav.availableAt'), style: AppText.body(13, color: AppColors.muted)),
        ],
      ),
    ];
  }

  List<Widget> _dropOff() {
    final r = _ride;
    final now = AppScope.of(context).clock.now();
    final picked = r.pickedUpAt ?? now;
    final arrive = picked.add(Duration(minutes: r.travelMinutes));
    final total = arrive.difference(picked).inSeconds;
    final progress = total <= 0 ? 1.0 : (now.difference(picked).inSeconds / total).clamp(0.0, 1.0);
    return [
      RouteMap(pickup: r.pickup, drop: r.drop, height: 200),
      const SizedBox(height: 12),
      CardBox(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Dropping ${r.rider.firstName} · arrive ${formatClock(arrive)}', key: const Key('nav.dropping'), style: AppText.display(20)),
            const SizedBox(height: 4),
            Text(r.drop.label, style: AppText.body(14, color: AppColors.muted)),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: const Key('nav.progress'),
                value: progress,
                minHeight: 6,
                color: AppColors.yellow,
                backgroundColor: AppColors.line,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _mainButton() {
    final r = _ride;
    return switch (r.phase) {
      RunPhase.toPickup => PrimaryButton(label: "I've arrived", loading: _busy, onPressed: () => _act(() => AppScope.of(context).api.arrived(r.id))),
      RunPhase.atPickup => PrimaryButton(label: 'Start ride', loading: _busy, onPressed: () => _act(() => AppScope.of(context).api.start(r.id))),
      RunPhase.toDrop => PrimaryButton(label: 'End ride', loading: _busy, onPressed: () => _act(() => AppScope.of(context).api.end(r.id))),
      _ => PrimaryButton(label: "Back to today's run", onPressed: () => Navigator.of(context).pop()),
    };
  }
}
