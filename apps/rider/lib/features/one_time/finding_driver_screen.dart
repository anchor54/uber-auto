import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/fares.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/live_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'book_ride_screen.dart' show laterLabel;
import 'cancel_ride_sheet.dart';

/// How R6.3 closes: with the ride once a driver is found for a ride now (Home
/// opens Track ride), or [home] (the rider leaves; Home shows the R6.7
/// card). "Try another ride type" closes it with null: back to R6.2.
class FindingResult {
  const FindingResult({this.ride});
  const FindingResult.home() : ride = null;

  /// The ride now on its way, or null: back to Home.
  final Ride? ride;
}

/// R6.3 Finding a driver for a one-time ride: the pulsing map, "Finding your
/// {type}", "Asking drivers near you. This usually takes under a minute.",
/// the summary (Ride "{type}, now", To, Fare "₹{fare} · pay driver") and
/// "Cancel search · free". It asks for the ride every
/// [AppScope.findingPollEvery] (3 s): the 30-second rounds close on read.
///
/// * A driver found for a ride now: closes with the ride (Track ride next).
/// * A later ride: the rider can leave ("Done"); once picked, "{driver} will
///   pick you up {day} at {time}".
/// * No driver: "No {type} available right now" with "Try again" (a new ride
///   and round 1) and "Try another ride type" (back to R6.2).
class FindingDriverScreen extends StatefulWidget {
  const FindingDriverScreen({super.key, required this.ride});

  final Ride ride;

  @override
  State<FindingDriverScreen> createState() => _FindingDriverScreenState();
}

class _FindingDriverScreenState extends State<FindingDriverScreen> with SingleTickerProviderStateMixin {
  late Ride _ride = widget.ride;
  Timer? _timer;
  bool _started = false;
  bool _inFlight = false;
  bool _busy = false;
  bool _left = false;
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _schedule();
    _pulse.repeat();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  bool get _searching => _ride.status == RideStatus.needsDriver;

  /// Polls while the search runs; stops once it is decided.
  void _schedule() {
    _timer?.cancel();
    _timer = null;
    final every = AppScope.of(context).findingPollEvery;
    if (every == null || !_searching) return;
    _timer = Timer.periodic(every, (_) => _poll());
  }

  Future<void> _poll() async {
    if (_inFlight || !mounted) return;
    _inFlight = true;
    try {
      final r = await AppScope.of(context).api.ride(_ride.id);
      if (!mounted) return;
      _show(r);
    } on ApiException {
      // Offline for a moment: ask again on the next tick.
    } finally {
      _inFlight = false;
    }
  }

  void _show(Ride r) {
    setState(() => _ride = r);
    if (r.status != RideStatus.needsDriver) {
      _timer?.cancel();
      _timer = null;
    }
    if (r.status == RideStatus.needsDriver) {
      if (!(_pulse.isAnimating)) _pulse.repeat();
    } else {
      _pulse.stop();
    }
    if (!r.bookedForLater && (r.status == RideStatus.onTheWay || r.status == RideStatus.assigned)) {
      _leave(FindingResult(ride: r));
    } else if (r.status == RideStatus.cancelled) {
      _leave(const FindingResult.home());
    }
  }

  void _leave(FindingResult result) {
    if (_left || !mounted) return;
    _left = true;
    _timer?.cancel();
    Navigator.of(context).pop(result);
  }

  Future<void> _cancel() async {
    final r = await showCancelRideSheet(context, _ride);
    if (r == null || !mounted) return;
    showInfo(context, _ride.bookedForLater ? 'Booking cancelled. There is nothing to pay.' : 'Search cancelled. There is nothing to pay.');
    _leave(const FindingResult.home());
  }

  Future<void> _tryAgain() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await AppScope.of(context).api.retryOneTime(_ride.id);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ride = r;
      });
      _pulse.repeat();
      _schedule();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showInfo(context, e.message);
    }
  }

  String get _when => _ride.bookedForLater ? laterLabel(_ride.pickupAt) : 'now';

  @override
  Widget build(BuildContext context) {
    final r = _ride;
    final failed = r.status == RideStatus.failed;
    final foundLater = r.bookedForLater && (r.status == RideStatus.assigned || r.status == RideStatus.onTheWay);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FlowHeader(label: 'One-time ride', onBack: () => _leave(const FindingResult.home())),
            Expanded(
              child: ListView(
                key: const Key('finding.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  _map(),
                  const SizedBox(height: 16),
                  if (failed) ..._noDriver(r) else if (foundLater) ..._found(r) else ..._searchingCopy(r),
                  const SizedBox(height: 16),
                  CardBox(
                    child: Column(
                      children: [
                        SummaryRow('Ride', '${r.rideType.label}, $_when', valueKey: const Key('finding.ride')),
                        const SizedBox(height: 10),
                        SummaryRow('To', r.drop.title, valueKey: const Key('finding.to')),
                        const SizedBox(height: 10),
                        SummaryRow('Fare', '${formatRupees(r.fare)} · pay driver', valueKey: const Key('finding.fare')),
                      ],
                    ),
                  ),
                  if (_searching && r.canCancel) ...[
                    const SizedBox(height: 8),
                    Center(child: LinkButton(label: 'Cancel search · free', onPressed: _cancel)),
                  ],
                ],
              ),
            ),
            if (failed)
              BottomActions(
                children: [
                  PrimaryButton(label: 'Try again', loading: _busy, onPressed: _tryAgain),
                  const SizedBox(height: 8),
                  OutlineButtonBox(label: 'Try another ride type', height: 48, onPressed: _busy ? null : _anotherType),
                ],
              )
            else if (r.bookedForLater)
              BottomActions(
                children: [PrimaryButton(label: 'Done', onPressed: () => _leave(const FindingResult.home()))],
              ),
          ],
        ),
      ),
    );
  }

  /// "Try another ride type": back to R6.2.
  void _anotherType() {
    if (_left) return;
    _left = true;
    _timer?.cancel();
    Navigator.of(context).pop();
  }

  List<Widget> _searchingCopy(Ride r) => [
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            r.bookedForLater ? 'Finding your ${r.rideType.noun} for ${weekdayShort(r.pickupAt.weekday)} ${formatTime(r.pickupAt.hour * 60 + r.pickupAt.minute)}' : 'Finding your ${r.rideType.noun}',
            key: const Key('finding.title'),
            style: AppText.display(26),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          r.bookedForLater
              ? "We're asking ${r.rideType.noun} drivers. We'll tell you as soon as one says yes; you can leave this screen."
              : 'Asking drivers near you. This usually takes under a minute.',
          key: const Key('finding.body'),
          style: AppText.body(14, color: AppColors.muted, height: 1.45),
        ),
      ];

  List<Widget> _found(Ride r) {
    final d = r.driver;
    final at = '${weekdayLong(r.pickupAt.weekday)} at ${formatTime(r.pickupAt.hour * 60 + r.pickupAt.minute)}';
    return [
      Semantics(
        header: true,
        liveRegion: true,
        child: Text('${r.driverFirstName} will pick you up $at', key: const Key('finding.title'), style: AppText.display(26)),
      ),
      if (d != null) ...[
        const SizedBox(height: 6),
        Text('${d.car} · ${d.plate}', style: AppText.body(14, color: AppColors.muted)),
      ],
    ];
  }

  List<Widget> _noDriver(Ride r) => [
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            r.bookedForLater
                ? "We couldn't find a driver for ${weekdayShort(r.pickupAt.weekday)} ${formatTime(r.pickupAt.hour * 60 + r.pickupAt.minute)}"
                : 'No ${r.rideType.noun} available right now',
            key: const Key('finding.title'),
            style: AppText.display(26),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Nothing was booked and there is nothing to pay. Try again, or try another ride type. '
          "We never book a different type without asking.",
          key: const Key('finding.body'),
          style: AppText.body(14, color: AppColors.muted, height: 1.45),
        ),
      ];

  /// The map with rings pulsing out from the pickup while drivers are asked.
  Widget _map() {
    return SizedBox(
      height: 180,
      child: Stack(
        children: [
          Positioned.fill(
            child: LiveRideMap(pickup: _ride.pickup, drop: _ride.drop, height: 180),
          ),
          if (_searching)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: AnimatedBuilder(
                    animation: _pulse,
                    builder: (context, _) {
                      final t = _pulse.value;
                      return Container(
                        width: 40 + 120 * t,
                        height: 40 + 120 * t,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.green.withValues(alpha: 0.25 * (1 - t)),
                          border: Border.all(color: AppColors.green.withValues(alpha: 0.6 * (1 - t)), width: 2),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
