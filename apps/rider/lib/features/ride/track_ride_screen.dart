import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/dialer.dart';
import '../../core/fares.dart';
import '../../core/models.dart';
import '../../core/push.dart';
import '../../core/schedule.dart';
import '../../ui/live_map.dart';
import '../../ui/ride_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../one_time/cancel_ride_sheet.dart';
import 'arrived_screen.dart';
import 'in_ride_screen.dart';
import 'ride_format.dart';
import 'ride_tracker.dart';

/// R2.2 Track ride for one ride: driver confirmed, on the way, arrived.
/// A one-time ride (R6.4) reads "One-time ride · driver found", "{driver} is
/// {n} min away", the driver's rating, Call and Cancel (free until the
/// driver arrives, then with a reason), and "Fare · pay {driver} after the
/// ride". No PIN (HLD).
/// When the ride moves on, it gives way so the rider can't get stuck on the
/// wrong screen: picked up → replaced by R2.3 [InRideScreen]; completed →
/// replaced by R2.4 [ArrivedScreen]; a no-show → back to Home, which shows
/// R2.5's notice; anything else → a short note.
///
/// Polls ride.live every [AppScope.livePollEvery] (10 s) while open, and at
/// once when a push about this ride arrives.
class TrackRideScreen extends StatefulWidget {
  const TrackRideScreen({super.key, required this.rideId, this.ride, this.tracker});

  final String rideId;

  /// The ride as Home last read it, shown until the first answer.
  final Ride? ride;

  /// For tests; normally the screen makes its own.
  final RideTracker? tracker;

  @override
  State<TrackRideScreen> createState() => _TrackRideScreenState();
}

class _TrackRideScreenState extends State<TrackRideScreen> {
  RideTracker? _tracker;
  StreamSubscription<PushEvent>? _pushEvents;
  Ride? _next;
  bool _nextLoaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tracker == null) {
      final scope = AppScope.of(context);
      _tracker = widget.tracker ??
          RideTracker(api: scope.api, rideId: widget.rideId, clock: scope.clock, every: scope.livePollEvery, initial: widget.ride);
      _tracker!.addListener(_loadNext);
      _tracker!.addListener(_follow);
      _tracker!.start();
      // A push about this ride ("Ravi has arrived", …) means it moved: ask
      // now rather than at the next poll.
      _pushEvents = scope.push.events.where((e) => e.rideId == widget.rideId).listen((_) => _tracker?.poll());
    }
  }

  /// The footer's next ride, once the ride itself is known.
  Future<void> _loadNext() async {
    final ride = _tracker?.ride;
    if (_nextLoaded || ride == null) return;
    _nextLoaded = true;
    final scope = AppScope.of(context);
    final next = await loadNextRide(scope.api, ride, scope.clock.now());
    if (mounted && next != null) setState(() => _next = next);
  }

  bool _left = false;

  /// Gives way to the screen for the ride's new phase.
  void _follow() {
    final ride = _tracker?.ride;
    if (_left || ride == null || !mounted) return;
    final navigator = Navigator.of(context);
    switch (ride.phase) {
      case RidePhase.inRide:
        _left = true;
        navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => InRideScreen(rideId: ride.id, ride: ride)));
      case RidePhase.completed:
        _left = true;
        navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => ArrivedScreen(ride: ride, next: _next)));
      case RidePhase.noShow:
        _left = true;
        navigator.pop();
      default:
        break;
    }
  }

  @override
  void dispose() {
    _pushEvents?.cancel();
    _tracker?.removeListener(_loadNext);
    _tracker?.removeListener(_follow);
    if (widget.tracker == null) _tracker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _tracker!;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) {
        final ride = t.ride;
        if (ride == null) return _Loading(error: t.error);
        return switch (ride.phase) {
          // Giving way (see _follow).
          RidePhase.inRide || RidePhase.completed || RidePhase.noShow => const _Loading(),
          RidePhase.confirmed || RidePhase.onTheWay || RidePhase.arrived => _TrackView(tracker: t, next: _next),
          _ => _ClosedView(ride: ride),
        };
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({this.error});
  final Object? error;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Track ride'),
            Expanded(
              child: Center(
                child: error == null
                    ? const CircularProgressIndicator(color: AppColors.green)
                    : Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          error is ApiException ? (error as ApiException).message : 'Something went wrong.',
                          key: const Key('track.error'),
                          textAlign: TextAlign.center,
                          style: AppText.body(15, color: AppColors.muted),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// R2.2: before On my way, on the way, arrived. No PIN (HLD).
class _TrackView extends StatefulWidget {
  const _TrackView({required this.tracker, this.next});

  final RideTracker tracker;
  final Ride? next;

  @override
  State<_TrackView> createState() => _TrackViewState();
}

class _TrackViewState extends State<_TrackView> {
  bool _sending = false;
  bool _sent = false;
  bool _cancelling = false;

  RideTracker get t => widget.tracker;

  /// R6.4 Cancel: the cancel sheet; once cancelled, back to Home.
  Future<void> _cancel() async {
    final ride = t.ride;
    if (ride == null || _cancelling) return;
    _cancelling = true;
    final r = await showCancelRideSheet(context, ride);
    _cancelling = false;
    if (r == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Ride cancelled. There is nothing to pay.')));
    Navigator.of(context).pop();
  }

  Future<void> _runningLate() async {
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.of(context);
    final first = t.ride!.driverFirstName;
    try {
      await AppScope.of(context).api.runningLate(t.rideId);
      _sent = true;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('We told $first you\'re running about 5 minutes late.')));
      await t.poll();
    } on ApiException catch (e) {
      if (e.code == 'already_sent') _sent = true;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ride = t.ride!;
    final live = t.live;
    final driver = ride.driver;
    final first = ride.driverFirstName;
    final phase = ride.phase;
    final now = AppScope.of(context).clock.now();
    final eta = live?.etaMinutes;
    final position = live?.position;
    final age = live?.positionAgeSeconds ?? 0;
    final stale = live?.stale ?? false;

    if (ride.isOneTime) return _oneTime(ride, now);

    final String title;
    final String detail;
    switch (phase) {
      case RidePhase.onTheWay:
        title = eta == null ? '$first is on the way' : '$first is $eta min away';
        final arrival = live?.arrivalAt;
        detail = [
          if (arrival != null) 'Arriving ${clockTime(arrival)}',
          if (driver != null) driver.car,
          if (driver != null) driver.plate,
        ].join(' · ');
      case RidePhase.arrived:
        title = '$first has arrived';
        detail = 'Waiting at ${ride.pickup.title}';
      default:
        title = '${ride.partOfDay} ride · ${clockTime(ride.pickupAt)}';
        final by = ride.setsOffBy ?? ride.pickupAt.subtract(const Duration(minutes: 15));
        detail = '$first usually sets off by ${clockTime(by)}. We\'ll tell you when he\'s on the way.';
    }
    final started = phase == RidePhase.onTheWay || phase == RidePhase.arrived;
    final lateSent = _sent || ride.runningLate;
    // R4.5: the live ETA lands more than 10 minutes after pickup.
    final late = ride.minutesLate(now, etaMinutes: eta, arrivalAt: live?.arrivalAt);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Track ride'),
            Expanded(
              child: ListView(
                key: const Key('ride.track'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  RideMap(
                    pickup: ride.pickup,
                    drop: ride.drop,
                    phase: MapPhase.approach,
                    driver: started ? position : null,
                    fallback: LiveRideMap(
                      pickup: ride.pickup,
                      drop: ride.drop,
                      driver: started ? position : null,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(title, key: const Key('track.title'), style: AppText.display(26)),
                  const SizedBox(height: 4),
                  Text(detail, key: const Key('track.detail'), style: AppText.body(14, color: AppColors.muted, height: 1.4)),
                  if (started && stale && position != null) ...[
                    const SizedBox(height: 6),
                    Text(lastSeen(age),
                        key: const Key('track.lastSeen'), style: AppText.body(13, color: AppColors.orangeText, weight: FontWeight.w600)),
                  ],
                  const SizedBox(height: 14),
                  if (late != null) ...[
                    Container(
                      key: const Key('track.lateBanner'),
                      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                      decoration: BoxDecoration(color: AppColors.orangeTint, borderRadius: BorderRadius.circular(14)),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$first is running about $late min late',
                              style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orangeText, height: 1.35),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlineButtonBox(
                            key: const Key('track.lateCall'),
                            label: 'Call',
                            expand: false,
                            onPressed: driver?.phone == null ? null : () => callNumber(context, driver!.phone!),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (driver != null)
                    CardBox(
                      child: Row(
                        children: [
                          Avatar(driver.initials, size: 44),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${driver.name} · ${ride.rideType.label}', style: AppText.body(15, weight: FontWeight.w600)),
                                const SizedBox(height: 2),
                                Text('${driver.car} · ${driver.plate}', key: const Key('track.vehicle'), style: AppText.body(13, color: AppColors.muted)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (started) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlineButtonBox(
                            key: const Key('track.call'),
                            label: 'Call',
                            onPressed: driver?.phone == null ? null : () => callNumber(context, driver!.phone!),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlineButtonBox(
                            key: const Key('track.runningLate'),
                            label: lateSent ? 'Sent' : "I'm running late",
                            onPressed: lateSent || _sending ? null : _runningLate,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (widget.next != null) ...[
                    const SizedBox(height: 16),
                    Text('Next ride', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
                    const SizedBox(height: 4),
                    Text(nextRideLine(widget.next!, now), key: const Key('ride.nextLeg'), style: AppText.body(14)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// R6.4 for a one-time ride (and a later one before the driver sets off).
  Widget _oneTime(Ride ride, DateTime now) {
    final live = t.live;
    final driver = ride.driver;
    final first = ride.driverFirstName;
    final phase = ride.phase;
    final eta = live?.etaMinutes ?? ride.etaMinutes;
    final position = live?.position;
    final started = phase == RidePhase.onTheWay || phase == RidePhase.arrived;
    final at = clockTime(ride.pickupAt);
    final (label, title, note) = switch (phase) {
      RidePhase.onTheWay => (
          'One-time ride · driver found',
          eta == null ? '$first is on the way' : '$first is $eta min away',
          'Free to cancel until $first arrives.',
        ),
      RidePhase.arrived => (
          'One-time ride',
          '$first has arrived',
          '$first is waiting at ${ride.pickup.title}. Cancelling now needs a reason, and $first will be told.',
        ),
      _ => (
          'One-time ride · driver found',
          '$first will pick you up ${weekdayLong(ride.pickupAt.weekday)} at $at',
          ride.cancelUntil == null ? '' : 'Free to cancel until ${clockTime(ride.cancelUntil!)} on ${formatDateCompact(ride.cancelUntil!)}.',
        ),
    };
    final late = ride.minutesLate(now, etaMinutes: live?.etaMinutes, arrivalAt: live?.arrivalAt);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Track ride'),
            Expanded(
              child: ListView(
                key: const Key('ride.track'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  RideMap(
                    pickup: ride.pickup,
                    drop: ride.drop,
                    phase: MapPhase.approach,
                    driver: started ? position : null,
                    fallback: LiveRideMap(pickup: ride.pickup, drop: ride.drop, driver: started ? position : null),
                  ),
                  const SizedBox(height: 14),
                  Text(label, key: const Key('track.oneTime'), style: AppText.body(13, weight: FontWeight.w600, color: AppColors.green)),
                  const SizedBox(height: 4),
                  Text(title, key: const Key('track.title'), style: AppText.display(26)),
                  if (started && (live?.stale ?? false) && position != null) ...[
                    const SizedBox(height: 6),
                    Text(lastSeen(live?.positionAgeSeconds ?? 0),
                        key: const Key('track.lastSeen'), style: AppText.body(13, color: AppColors.orangeText, weight: FontWeight.w600)),
                  ],
                  if (late != null) ...[
                    const SizedBox(height: 8),
                    Text('$first is running about $late min late',
                        key: const Key('track.lateBanner'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orangeText)),
                  ],
                  const SizedBox(height: 14),
                  if (driver != null)
                    CardBox(
                      child: Row(
                        children: [
                          Avatar(driver.initials, size: 44),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${driver.name} · ${driver.rating} rating',
                                    key: const Key('track.driver'), style: AppText.body(15, weight: FontWeight.w600)),
                                const SizedBox(height: 2),
                                Text('${driver.car} · ${driver.plate}', key: const Key('track.vehicle'), style: AppText.body(13, color: AppColors.muted)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlineButtonBox(
                          key: const Key('track.call'),
                          label: 'Call',
                          onPressed: driver?.phone == null ? null : () => callNumber(context, driver!.phone!),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlineButtonBox(
                          key: const Key('track.cancel'),
                          label: 'Cancel',
                          onPressed: ride.canCancel ? _cancel : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  CardBox(
                    child: PriceRow(
                      label: 'Fare · pay $first after the ride',
                      price: formatRupees(ride.fare),
                      priceKey: const Key('track.fare'),
                    ),
                  ),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(note, key: const Key('track.cancelNote'), style: AppText.body(13, color: AppColors.muted, height: 1.4)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// R2.5: the driver waited 10 minutes and left. Nothing is owed.
class NoShowNotice extends StatelessWidget {
  const NoShowNotice({super.key, required this.ride, this.next});
  final Ride ride;
  final Ride? next;

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    return _MessageScaffold(
      key: const Key('ride.noShow'),
      title: 'Ride missed',
      body: noShowMessage(ride),
      next: next == null ? null : nextRideLine(next!, now),
      button: 'Got it',
    );
  }
}

/// R2.5's words, also on Home's card.
String noShowMessage(Ride r) =>
    '${r.driverFirstName} waited 10 minutes at ${r.pickup.title} and had to leave. This ride is marked as missed.';

class _ClosedView extends StatelessWidget {
  const _ClosedView({required this.ride});
  final Ride ride;

  @override
  Widget build(BuildContext context) {
    final (title, body) = switch (ride.phase) {
      RidePhase.findingDriver => ('Finding another driver', "We're finding you another driver for this ride. We'll tell you who's coming."),
      RidePhase.noDriver => ('No driver found', "We couldn't find a driver for this ride. Please make your own way. There's nothing to pay."),
      RidePhase.skipped => ('This ride is skipped', "There's nothing to pay for it. Your other rides are still booked."),
      _ => ('This ride was cancelled', "There's nothing to pay for it."),
    };
    return _MessageScaffold(key: const Key('ride.closed'), title: title, body: body, button: 'Done');
  }
}

class _MessageScaffold extends StatelessWidget {
  const _MessageScaffold({super.key, required this.title, required this.body, required this.button, this.next});
  final String title;
  final String body;
  final String button;
  final String? next;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                children: [
                  Text(title, style: AppText.display(26)),
                  const SizedBox(height: 10),
                  Text(body, key: const Key('ride.message'), style: AppText.body(15, color: AppColors.muted, height: 1.45)),
                  if (next != null) ...[
                    const SizedBox(height: 16),
                    Text('Next ride', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
                    const SizedBox(height: 4),
                    Text(next!, key: const Key('ride.nextLeg'), style: AppText.body(14)),
                  ],
                ],
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(key: const Key('ride.done'), label: button, onPressed: () => Navigator.of(context).pop()),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
