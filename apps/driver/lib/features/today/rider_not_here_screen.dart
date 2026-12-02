import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'navigate_screen.dart';
import 'run_format.dart';

/// D3.3 Rider no-show: a ring timer of the minutes waited, up to 10:00
/// (from the later of arrival and pickup), "{rider} hasn't come out", the
/// contact attempts with Call again, "Nothing to collect for a no-show.
/// Their next ride stays booked.", and Mark no-show and leave / Keep
/// waiting. Pops with the ride once it is marked.
///
/// The ring redraws every [AppScope.tickEvery] (1 s); null: only on changes.
class RiderNotHereScreen extends StatefulWidget {
  const RiderNotHereScreen({super.key, required this.ride, this.next});

  final DriverRide ride;

  /// The driver's next ride, if known.
  final DriverRide? next;

  @override
  State<RiderNotHereScreen> createState() => _RiderNotHereScreenState();
}

class _RiderNotHereScreenState extends State<RiderNotHereScreen> {
  Timer? _tick;
  bool _busy = false;

  DriverRide get ride => widget.ride;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final every = AppScope.of(context).tickEvery;
    if (_tick == null && every != null) {
      _tick = Timer.periodic(every, (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _markNoShow() async {
    if (_busy) return;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    try {
      final r = await AppScope.of(context).api.noShow(ride.id);
      if (!mounted) return;
      showInfo(context, 'Marked as a no-show. ${ride.rider.firstName}\'s next ride stays booked.');
      navigator.pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showInfo(context, rideErrorMessage(e));
    }
  }

  Future<void> _callAgain() async {
    await callRider(context, ride);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    final first = ride.rider.firstName;
    const wait = Duration(minutes: 10);
    var waited = now.difference(ride.waitFrom);
    if (waited.isNegative) waited = Duration.zero;
    if (waited > wait) waited = wait;
    final mm = waited.inMinutes;
    final ss = (waited.inSeconds % 60).toString().padLeft(2, '0');
    final calls = callsMade[ride.id] ?? 0;
    final arrived = ride.arrivedAt;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Rider not here'),
            Expanded(
              child: ListView(
                key: const Key('noShow.list'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  Center(
                    child: SizedBox(
                      width: 168,
                      height: 168,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          CircularProgressIndicator(
                            key: const Key('noShow.ring'),
                            value: math.min(1, waited.inSeconds / wait.inSeconds),
                            strokeWidth: 10,
                            color: AppColors.yellow,
                            backgroundColor: AppColors.line,
                          ),
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('$mm:$ss', key: const Key('noShow.timer'), style: AppText.display(36)),
                                Text('of 10:00', style: AppText.body(13, color: AppColors.muted)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text("$first hasn't come out", style: AppText.display(26)),
                  const SizedBox(height: 4),
                  Text(
                    arrived == null ? ride.pickup.label : 'You arrived at ${formatClock(arrived)} · ${ride.pickup.label}',
                    key: const Key('noShow.arrived'),
                    style: AppText.body(14, color: AppColors.muted),
                  ),
                  const SizedBox(height: 16),
                  CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.check_circle, color: AppColors.green, size: 20),
                            const SizedBox(width: 8),
                            Expanded(child: Text('Arrival alert sent to $first', style: AppText.body(14))),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.call, color: AppColors.muted, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text('Called $calls ${calls == 1 ? 'time' : 'times'}', key: const Key('noShow.calls'), style: AppText.body(14)),
                            ),
                            LinkButton(label: 'Call again', onPressed: _callAgain),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('Nothing to collect for a no-show. Their next ride stays booked.',
                      style: AppText.body(13, color: AppColors.muted, height: 1.4)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                children: [
                  PrimaryButton(label: 'Mark no-show and leave', loading: _busy, onPressed: _markNoShow),
                  const SizedBox(height: 10),
                  OutlineButtonBox(label: 'Keep waiting', height: 52, onPressed: () => Navigator.of(context).pop()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
