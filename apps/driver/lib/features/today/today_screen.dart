import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/dialer.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../one_time/one_time_controller.dart';
import '../one_time/one_time_summary_screen.dart';
import '../one_time/one_time_switch.dart';
import '../renewal/renewal_screen.dart';
import '../week/week_screen.dart';
import 'cant_do_ride_screen.dart';
import 'navigate_screen.dart';
import 'ride_complete_screen.dart';
import 'run_format.dart';

/// D3.1 Today's run: "Plan paid till {date}", the day's rides as a
/// timeline, the next ride's card with On my way (from 60 minutes before
/// pickup) and Start navigation, ⋯ → "Can't do this ride" on every ride not
/// yet started, and "Free until {time}" between rides. "Your week" (D2.3)
/// stays a tap away.
///
/// Read again when it opens, on pull-down, after every ride screen, every
/// [AppScope.refreshEvery] when set, and when the next On my way opens.
class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, this.onOpenRequests});

  /// Goes to the Requests tab (from Your week).
  final VoidCallback? onOpenRequests;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> with WidgetsBindingObserver {
  Future<DriverRun>? _data;
  DriverRun? _run;

  /// D5: the plan as last read: the header chip while due, and the paused
  /// view (PausedBanner, in RenewalView) instead of the run while paused.
  Plan? _plan;
  Timer? _refresh;
  Timer? _tick;
  StreamSubscription<String>? _pushes;

  /// The ride whose action is under way, so it can't be tapped twice.
  String? _busy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_data == null) {
      _load();
      final scope = AppScope.of(context);
      final every = scope.refreshEvery;
      if (every != null) _refresh = Timer.periodic(every, (_) => _reload());
      // On my way opens on the clock: look at it again every tick, and
      // redraw only when what the card shows would change.
      final tick = scope.tickEvery;
      if (tick != null) _tick = Timer.periodic(tick, (_) => _onTick());
      // A ride push (the rider is running late, …): read the run again.
      _pushes = scope.api.pushes.where((k) => k.startsWith('ride_')).listen((_) => _reload());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refresh?.cancel();
    _tick?.cancel();
    _pushes?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  void _load() {
    final scope = AppScope.of(context);
    scope.api.plan().then((p) {
      if (mounted) setState(() => _plan = p);
    }, onError: (Object _) {});
    final next = scope.api.run(from: scope.clock.now());
    _data = next;
    next.then((run) {
      if (!mounted) return;
      _run = run;
      _shown = _clockState(run);
      _oneTime(run);
    }, onError: (Object _) {});
  }

  void _reload() {
    if (!mounted) return;
    setState(_load);
  }

  /// D6.0: the switch as the run carries it, and where the driver is when
  /// the phone can't say (their last drop-off, else their next pickup).
  void _oneTime(DriverRun run) {
    final c = OneTimeController.of(AppScope.of(context).api);
    if (c == null) return;
    c.take(run.oneTime);
    final now = AppScope.of(context).clock.now();
    final last = run.rides.where((r) => r.phase == RunPhase.completed).lastOrNull;
    final next = run.rides.where((r) => r.phase == RunPhase.upcoming && r.pickupAt.isAfter(now)).firstOrNull;
    final at = last?.drop ?? next?.pickup;
    if (at != null) c.fallback = LocationFix(lat: at.lat, lng: at.lng, accuracy: 50);
    // A ringing request the app hasn't shown yet.
    if (c.open) c.onLookForRequests?.call();
  }

  Future<void> _pullDown() async {
    _reload();
    try {
      await _data;
    } catch (_) {
      // Shown on screen.
    }
  }

  /// What on screen depends on the clock: which On my way buttons are open,
  /// and the minutes in "leave in {n} min".
  String _shown = '';

  String _clockState(DriverRun run) {
    final now = AppScope.of(context).clock.now();
    return [
      for (final r in run.rides) '${r.id}:${!now.isBefore(r.opensAt)}',
      now.hour * 60 + now.minute,
    ].join(',');
  }

  void _onTick() {
    final run = _run;
    if (!mounted || run == null) return;
    final state = _clockState(run);
    if (state == _shown) return;
    _shown = state;
    setState(() {});
  }

  Future<void> _onMyWay(DriverRide ride) async {
    if (_busy != null) return;
    setState(() => _busy = ride.id);
    final api = AppScope.of(context).api;
    try {
      final r = await api.onMyWay(ride.id);
      if (!mounted) return;
      setState(() => _busy = null);
      await _openRide(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = null);
      showInfo(context, rideErrorMessage(e));
      if (e.code != 'too_early') _reload();
    }
  }

  Future<void> _openRide(DriverRide ride) async {
    final Widget screen = ride.phase == RunPhase.completed
        ? (ride.isOneTime ? OneTimeSummaryScreen(ride: ride) : RideCompleteScreen(ride: ride))
        : NavigateScreen(ride: ride);
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    _reload();
  }

  Future<void> _cantDo(DriverRide ride) async {
    final gaveUp = await Navigator.of(context).push<DriverRide>(MaterialPageRoute(builder: (_) => CantDoRideScreen(ride: ride)));
    if (!mounted) return;
    if (gaveUp != null) {
      // It leaves the run: only that one ride moves.
      showInfo(context, "We're finding ${ride.rider.firstName} another driver for this ride.");
    }
    _reload();
  }

  void _openWeek() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => WeekScreen(onOpenRequests: widget.onOpenRequests == null ? null : () {
        Navigator.of(context).pop();
        widget.onOpenRequests!();
      }),
    ));
  }

  /// D5.2 from the header chip.
  Future<void> _openRenewal() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RenewalScreen()));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    final plan = _plan;
    if (plan != null && plan.state == RenewalState.paused) {
      // D5.3 instead of the run while paused; the run returns once live.
      return SafeArea(
        child: RenewalView(key: const Key('today.paused'), initial: plan, embedded: true, onReactivated: _reload),
      );
    }
    return SafeArea(
      child: FutureBuilder<DriverRun>(
        future: _data,
        builder: (context, snap) {
          final run = snap.data;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(run, now),
              Expanded(
                child: RefreshIndicator(
                  color: AppColors.yellow,
                  onRefresh: _pullDown,
                  child: ListView(
                    key: const Key('today.list'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    children: [
                      if (snap.hasError)
                        Text(
                          snap.error is ApiException ? (snap.error as ApiException).message : "Something went wrong loading today's run.",
                          key: const Key('today.error'),
                          style: AppText.body(14, color: AppColors.muted),
                        )
                      else if (run == null)
                        const Padding(
                          padding: EdgeInsets.all(32),
                          child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                        )
                      else
                        ..._timeline(run, now),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Outside the list, so it never scrolls away.
  Widget _header(DriverRun? run, DateTime now) {
    final today = dateOnly(now);
    final n = run?.rideCount ?? 0;
    final m = run?.regularRiders ?? 0;
    final paidTill = run?.planPaidTill;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _planChip(paidTill),
                ),
              ),
              LinkButton(key: const Key('today.week'), label: 'Your week', onPressed: _openWeek),
            ],
          ),
          const SizedBox(height: 6),
          Semantics(header: true, child: Text("Today's run", style: AppText.display(28))),
          const SizedBox(height: 4),
          Text(
            '${formatDate(today)} · $n ${n == 1 ? 'ride' : 'rides'} · $m regular ${m == 1 ? 'rider' : 'riders'}',
            key: const Key('today.summary'),
            style: AppText.body(14, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  /// "Plan paid till {date}"; D5: "{month} fee due · {n} days left" while
  /// the renewal is due (taps open D5.2), "Checking your payment" while a
  /// claim waits.
  Widget _planChip(DateTime? paidTill) {
    final p = _plan;
    final r = p?.renewal;
    if (p != null && r != null && p.state == RenewalState.due) {
      return _chip(r.label, key: const Key('today.renewal'), background: AppColors.yellow, foreground: AppColors.onYellow, onTap: _openRenewal);
    }
    if (p != null && r != null && p.state == RenewalState.claimed) {
      return _chip('Checking your payment', key: const Key('today.renewal'), background: AppColors.cardRaised, foreground: AppColors.muted, onTap: _openRenewal);
    }
    if (paidTill == null) return const SizedBox.shrink();
    return _chip('Plan paid till ${formatDayMonth(paidTill)}', key: const Key('today.plan'), background: AppColors.greenDark, foreground: AppColors.green);
  }

  Widget _chip(String text, {required Key key, required Color background, required Color foreground, VoidCallback? onTap}) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(999)),
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(12, weight: FontWeight.w600, color: foreground)),
    );
    if (onTap == null) return KeyedSubtree(key: key, child: chip);
    return Semantics(
      key: key,
      button: true,
      child: InkWell(borderRadius: BorderRadius.circular(999), onTap: onTap, child: chip),
    );
  }

  List<Widget> _timeline(DriverRun run, DateTime now) {
    // A ride given up (or taken by the On my way check) has left the run.
    const covered = <DriverRide>[];
    final rows = run.rides;
    final oneTime = _oneTimeSwitch(run, now);
    if (rows.isEmpty) {
      return [
        if (oneTime != null) ...[oneTime, const SizedBox(height: 10)],
        CardBox(
          key: const Key('today.empty'),
          child: Text('No rides today. Your week shows what is coming.', style: AppText.body(14, color: AppColors.muted, height: 1.4)),
        ),
      ];
    }
    // The next ride: one under way, else the first still to be driven.
    final next = run.rides.where((r) => r.phase.isLive).firstOrNull ?? run.rides.where((r) => r.phase == RunPhase.upcoming).firstOrNull;
    final out = <Widget>[
      if (oneTime != null) ...[oneTime, const SizedBox(height: 10)],
    ];
    DriverRide? prev;
    if (next != null && next.phase == RunPhase.upcoming) {
      // Free until it's time to leave for the first ride still to come.
      final before = run.rides.where((x) => x.pickupAt.isBefore(next.pickupAt) && !x.phase.isOver).isEmpty;
      final until = leaveBy(next, _previous(run.rides, next)?.drop);
      if (before && until.difference(now) >= const Duration(minutes: 30) && _previous(run.rides, next) == null) {
        out.add(_free(until, next));
      }
    }
    for (final r in rows) {
      final isCovered = covered.contains(r);
      if (prev != null && !isCovered) {
        final freeFrom = prev.completedAt ?? prev.estimatedDropAt;
        final freeUntil = leaveBy(r, prev.drop);
        if (freeUntil.difference(freeFrom) >= const Duration(minutes: 45)) {
          out.add(_free(freeUntil, r));
        }
      }
      if (r.id == next?.id) {
        out.add(_nextCard(r, prev, now));
      } else {
        out.add(_row(r, now, covered: isCovered));
      }
      out.add(const SizedBox(height: 10));
      if (!isCovered) prev = r;
    }
    return out;
  }

  /// D6.0: the one-time switch on the free stretch from now (none while a
  /// ride is under way): "{from} – {to} · Free", to when the driver must
  /// leave for the next ride.
  Widget? _oneTimeSwitch(DriverRun run, DateTime now) {
    final c = OneTimeController.of(AppScope.of(context).api);
    if (c == null || run.rides.any((r) => r.phase.isLive)) return null;
    final next = run.rides.where((r) => r.phase == RunPhase.upcoming && r.pickupAt.isAfter(now)).firstOrNull;
    final until = next == null ? null : leaveBy(next, _previous(run.rides, next)?.drop);
    if (until != null && !until.isAfter(now)) return null;
    return OneTimeSwitch(controller: c, from: now, to: until);
  }

  /// The ride before [r] in the run that ended (its drop-off is where the driver will be).
  DriverRide? _previous(List<DriverRide> rides, DriverRide r) =>
      rides.where((x) => x.pickupAt.isBefore(r.pickupAt) && x.phase != RunPhase.handedOver).lastOrNull;

  Widget _free(DateTime until, DriverRide next) => Padding(
        key: Key('today.free.${next.id}'),
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            const SizedBox(width: 64),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.line),
                ),
                child: Text('Free until ${formatClock(until)}', style: AppText.body(13, color: AppColors.muted)),
              ),
            ),
          ],
        ),
      );

  /// "Dropped 8:14 AM", "Return trip", "Covered by another driver", …
  String _stateLine(DriverRide r, {required bool covered}) {
    if (covered) return 'Covered by another driver';
    return switch (r.phase) {
      RunPhase.completed => 'Dropped ${formatClock(r.completedAt ?? r.estimatedDropAt)}',
      RunPhase.noShow => 'No-show · ${formatClock(r.noShowAt ?? r.pickupAt)}',
      RunPhase.toPickup => 'On my way',
      RunPhase.atPickup => 'At pickup',
      RunPhase.toDrop => 'Dropping ${r.rider.firstName}',
      RunPhase.handedOver => 'Covered by another driver',
      RunPhase.failed || RunPhase.cancelled => 'Cancelled',
      RunPhase.skipped => 'Skipped by the rider',
      RunPhase.upcoming => r.direction == RideDirection.returnLeg ? 'Return trip' : 'Upcoming',
    };
  }

  /// D4.5: a ride this driver covers for another: the "Cover" tag and
  /// "You're covering {rider}, {day} {time}".
  List<Widget> _coverLine(DriverRide r) => [
        const SizedBox(height: 6),
        Row(
          key: Key('today.covering.${r.id}'),
          children: [
            Chip2('Cover', key: Key('today.cover.${r.id}'), background: AppColors.greenDark, foreground: AppColors.green),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                "You're covering ${r.rider.firstName}, ${weekdayShort(r.date.weekday)} ${formatClock(r.pickupAt)}",
                style: AppText.body(12, color: AppColors.muted),
              ),
            ),
          ],
        ),
      ];

  Widget _timeColumn(DriverRide r, {bool strong = false}) => SizedBox(
        width: 64,
        child: Text(
          formatClock(r.pickupAt),
          style: AppText.body(14, weight: FontWeight.w600, color: strong ? AppColors.yellow : AppColors.ink),
        ),
      );

  Widget _more(DriverRide r) => PopupMenuButton<String>(
        key: Key('more.${r.id}'),
        tooltip: 'More',
        icon: const Icon(Icons.more_horiz, color: AppColors.muted),
        color: AppColors.cardRaised,
        onSelected: (_) => _cantDo(r),
        itemBuilder: (_) => [
          PopupMenuItem<String>(
            key: labelKey("Can't do this ride"),
            value: 'cant',
            child: Text("Can't do this ride", style: AppText.body(15)),
          ),
        ],
      );

  Widget _row(DriverRide r, DateTime now, {required bool covered}) {
    final done = covered || r.phase.isOver;
    return Row(
      key: Key('today.ride.${r.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 14), child: _timeColumn(r)),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: covered || r.phase == RunPhase.upcoming ? null : () => _openRide(r),
            child: CardBox(
              padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
              color: done ? AppColors.ground : AppColors.card,
              border: done ? Border.all(color: AppColors.divider) : null,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${r.rider.firstName} · ${rideRoute(r)}',
                            style: AppText.body(14, weight: FontWeight.w600, color: done ? AppColors.muted : AppColors.ink)),
                        const SizedBox(height: 3),
                        Text(_stateLine(r, covered: covered),
                            key: Key('today.state.${r.id}'),
                            style: AppText.body(13, color: r.phase == RunPhase.noShow ? AppColors.orange : AppColors.muted)),
                        if (r.isCover) ..._coverLine(r),
                      ],
                    ),
                  ),
                  if (!covered && r.phase == RunPhase.upcoming) _more(r) else const SizedBox(width: 10),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _nextCard(DriverRide r, DriverRide? prev, DateTime now) {
    final live = r.phase.isLive;
    final open = !now.isBefore(r.opensAt);
    // From the last drop-off when there is one; else a 15-minute lead at the
    // vehicle's speed (the phone's position isn't read here).
    final km = prev == null ? speedKmh(r.vehicleType) * 15 / 60 : roadKmBetween(prev.drop, r.pickup);
    final leaveIn = minutesUntil(leaveBy(r, prev?.drop), now);
    final line = live
        ? _stateLine(r, covered: false)
        : 'Next · leave in $leaveIn min · ${km.toStringAsFixed(1)} km to pickup';
    final busy = _busy == r.id;
    return Row(
      key: const Key('today.next'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 16), child: _timeColumn(r, strong: true)),
        Expanded(
          child: CardBox(
            key: Key('today.ride.${r.id}'),
            color: AppColors.cardRaised,
            border: Border.all(color: AppColors.yellow, width: 1.5),
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Avatar(r.rider.initials, size: 36),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${r.rider.firstName} · ${rideRoute(r)}', style: AppText.body(15, weight: FontWeight.w600)),
                          const SizedBox(height: 3),
                          Text(line, key: Key('today.state.${r.id}'), style: AppText.body(13, color: AppColors.yellow)),
                          if (r.isCover) ..._coverLine(r),
                        ],
                      ),
                    ),
                    if (r.phase == RunPhase.upcoming) _more(r) else const SizedBox(width: 10),
                  ],
                ),
                if (r.riderRunningLate) ...[
                  const SizedBox(height: 8),
                  Text('${r.rider.firstName} is running about 5 minutes late.',
                      key: const Key('today.late'), style: AppText.body(13, color: AppColors.orange)),
                ],
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  // Under way: Start navigation leads back to the ride's screen,
                  // where it was (pickup or drop-off).
                  child: live
                      ? PrimaryButton(label: 'Start navigation', height: 52, onPressed: () => _openRide(r))
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            PrimaryButton(
                              label: 'On my way',
                              height: 52,
                              loading: busy,
                              onPressed: open ? () => _onMyWay(r) : null,
                            ),
                            if (!open) ...[
                              const SizedBox(height: 6),
                              Text('Opens at ${formatClock(r.opensAt)}',
                                  key: const Key('today.opensAt'), textAlign: TextAlign.center, style: AppText.body(13, color: AppColors.muted)),
                            ],
                            const SizedBox(height: 8),
                            OutlineButtonBox(label: 'Start navigation', onPressed: () => navigateTo(context, r.pickup)),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
