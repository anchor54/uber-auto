import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_scope.dart';
import '../../core/dialer.dart';
import '../../core/models.dart';
import '../../core/push.dart';
import '../../ui/live_map.dart';
import '../../ui/ride_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'arrived_screen.dart';
import 'ride_format.dart';
import 'ride_tracker.dart';

/// What "Share trip" hands over. Tests replace it to record the text; the
/// app copies the trip to the clipboard (no share-sheet plugin yet).
Future<void> Function(BuildContext context, String text) shareTrip = (context, text) async {
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: text));
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Trip details copied. Paste them to share.')));
};

/// R2.3 In the ride: "{Morning / Evening} ride · in progress" with SOS,
/// "Arriving {time}", "{n} min to {drop-off}", a progress bar, the map, and
/// the driver with Share trip. (Change drop is gone: no changes on the day.)
class InRideScreen extends StatefulWidget {
  const InRideScreen({super.key, required this.rideId, this.ride, this.tracker});

  final String rideId;

  /// The ride as last read, shown until the first answer.
  final Ride? ride;

  /// For tests; normally the screen makes its own, polling ride.live every
  /// [AppScope.livePollEvery].
  final RideTracker? tracker;

  @override
  State<InRideScreen> createState() => _InRideScreenState();
}

class _InRideScreenState extends State<InRideScreen> {
  RideTracker? _tracker;
  StreamSubscription<PushEvent>? _pushEvents;
  bool _left = false;

  RideTracker get tracker => _tracker!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tracker != null) return;
    final scope = AppScope.of(context);
    _tracker = widget.tracker ??
        RideTracker(api: scope.api, rideId: widget.rideId, clock: scope.clock, every: scope.livePollEvery, initial: widget.ride);
    _tracker!.addListener(_follow);
    _tracker!.start();
    _pushEvents = scope.push.events.where((e) => e.rideId == widget.rideId).listen((_) => _tracker?.poll());
  }

  /// Completed: R2.4 takes over.
  void _follow() {
    final ride = _tracker?.ride;
    if (_left || ride == null || !mounted) return;
    if (ride.phase == RidePhase.completed) {
      _left = true;
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => ArrivedScreen(ride: ride)));
    } else if (ride.phase.isOver) {
      _left = true;
      Navigator.of(context).pop();
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _pushEvents?.cancel();
    _tracker?.removeListener(_follow);
    if (widget.tracker == null) _tracker?.dispose();
    super.dispose();
  }

  Future<void> _sos(BuildContext context) async {
    final call = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Call 112?'),
        content: const Text("This calls India's emergency number."),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            key: labelKey('Call 112'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Call 112'),
          ),
        ],
      ),
    );
    if (call == true && context.mounted) await callNumber(context, emergencyNumber);
  }

  /// The drawer's height above the bottom inset: handle, driver, Share trip.
  static const _drawerHeight = 168.0;

  @override
  Widget build(BuildContext context) {
    final ride = tracker.ride;
    if (ride == null) return const Scaffold(body: Center(child: CircularProgressIndicator(color: AppColors.green)));
    final live = tracker.live;
    final now = AppScope.of(context).clock.now();
    final pickedUp = ride.pickedUpAt ?? now;
    final arrival = live?.arrivalAt ?? pickedUp.add(Duration(minutes: ride.travelMinutes));
    final left = live?.etaMinutes ?? (arrival.difference(now).inSeconds / 60).ceil().clamp(1, 9999);
    final elapsed = now.difference(pickedUp).inSeconds;
    final total = elapsed + left * 60;
    final progress = total <= 0 ? 0.0 : (elapsed / total).clamp(0.0, 1.0);
    final insets = MediaQuery.paddingOf(context);
    final overMap = EdgeInsets.only(bottom: _drawerHeight + insets.bottom);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: AppColors.surface,
      ),
      child: Scaffold(
        backgroundColor: AppColors.surface,
        body: Column(
          key: const Key('ride.inRide'),
          children: [
            Padding(
              padding: EdgeInsets.only(top: insets.top),
              child: Row(
                children: [
                  Expanded(child: FlowHeader(label: ride.isOneTime ? 'One-time ride · in progress' : '${ride.partOfDay} ride · in progress')),
                  Padding(
                    padding: const EdgeInsets.only(right: 16),
                    child: SizedBox(
                      height: 44,
                      child: FilledButton(
                        key: labelKey('SOS'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.red,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: () => _sos(context),
                        child: Text('SOS', style: AppText.body(15, weight: FontWeight.w700, color: Colors.white)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Arriving ${clockTime(arrival)}', key: const Key('ride.eta'), style: AppText.display(26)),
                  const SizedBox(height: 4),
                  Text('$left min to ${ride.drop.title}', key: const Key('ride.etaDetail'), style: AppText.body(14, color: AppColors.muted)),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      key: const Key('ride.progress'),
                      value: progress,
                      minHeight: 6,
                      color: AppColors.green,
                      backgroundColor: AppColors.greenTint,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RideMap(
                      pickup: ride.pickup,
                      drop: ride.drop,
                      phase: MapPhase.ride,
                      route: ride.route,
                      driver: live?.driverAt,
                      height: double.infinity,
                      rounded: false,
                      overlap: overMap,
                      fallback: LiveRideMap(
                        pickup: ride.pickup,
                        drop: ride.drop,
                        driver: live?.driverAt,
                        towardsDrop: true,
                        height: double.infinity,
                        rounded: false,
                        overlap: overMap,
                      ),
                    ),
                  ),
                  Align(alignment: Alignment.bottomCenter, child: _drawer(context, ride, arrival)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The driver and Share trip, in a sheet over the bottom of the map.
  Widget _drawer(BuildContext context, Ride ride, DateTime arrival) {
    final driver = ride.driver;
    final text = [
      'I\'m on my way to ${ride.drop.title}',
      if (driver != null) 'with ${driver.name}, ${driver.car} ${driver.plate}',
      'arriving around ${clockTime(arrival)}.',
    ].join(' ');
    return Container(
      key: const Key('ride.drawer'),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [BoxShadow(color: Color(0x29000000), blurRadius: 16, offset: Offset(0, -2))],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: AppColors.line, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 14),
              if (driver != null)
                Row(
                  children: [
                    Avatar(driver.initials, size: 44),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(driver.name, style: AppText.body(16, weight: FontWeight.w600)),
                          Text('${driver.car} · ${driver.plate}', style: AppText.body(13, color: AppColors.muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 16),
              OutlineButtonBox(
                key: const Key('ride.share'),
                label: 'Share trip',
                height: 48,
                onPressed: () => shareTrip(context, text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
