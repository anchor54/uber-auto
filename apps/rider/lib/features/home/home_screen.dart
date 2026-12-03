import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/push.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/tab_bar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../commute_setup/review_screen.dart';
import '../commute_setup/setup_controller.dart';
import '../commute_setup/setup_screen.dart';
import '../ride/arrived_screen.dart';
import '../ride/replacement_screen.dart';
import '../ride/track_ride_screen.dart';
import '../schedule/schedule_screen.dart';
import '../schedule/skip_screen.dart';
import '../one_time/book_ride_screen.dart';
import '../one_time/cancel_ride_sheet.dart';
import '../one_time/finding_driver_screen.dart';
import '../../ui/calendar.dart';
import '../account/account_screen.dart';
import '../account/end_commute_screen.dart';
import '../account/ending_notice.dart';
import 'next_ride_card.dart';
import 'one_time_card.dart';
import 'paused_card.dart';

/// Home, with a card for every series that isn't ended:
/// * R1.5 `finding_driver`: "Finding your driver", with Cancel request.
/// * R1.6 / R2.1 `active`: the next ride card ([NextRideCard]) from
///   rides.next, with its state, Track ride and Skip; R2.5's no-show notice.
/// * R1.7 `no_driver_found`: "No driver yet": Try again, Change times or
///   ride type, Cancel request.
/// * R3.5 a running pause: the paused card ([PausedCard]) with End pause
///   early and View schedule; a scheduled one adds "Pause starts {date}" to
///   the next ride card. Skip opens R3.1, the Schedule tab and "Full
///   schedule" open R3.2.
/// * R5.4 a scheduled end: "Ends {date}", "Your last ride is …" and Keep my
///   commute on the series' card ([EndingNotice]); once ended the card goes.
/// * R1.6b no series (or only ended ones): "Set up a daily or weekly ride".
/// * R6: "Where to?" books a one-time ride (R6.1, only while the one-time
///   rides switch is on); R6.7 a card per one-time ride from rides.next
///   (searching, booked, on the way, or failed in the last hour).
///
/// The series are read again whenever Home opens, comes back to the
/// foreground or a result push arrives, so a missed push never leaves the
/// rider on a stale card.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// Rides whose pay-and-rate screen already opened by itself this session,
/// per backend, so Done isn't undone by the next Home load.
final _openedUnsettled = Expando<Set<String>>();

/// No-show notices the rider dismissed with "Got it", per backend.
final _dismissedNoShows = Expando<Set<String>>();

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  /// While a driver is being found, Home checks back this often.
  static const findingRefresh = Duration(seconds: 5);

  /// Close to a pickup, or with a ride under way: so "Track ride" appears
  /// soon after the driver departs.
  static const rideRefresh = Duration(seconds: 15);

  Future<HomeData>? _data;

  /// The last Home that loaded (the Schedule tab opens its series).
  HomeData? _lastData;
  Timer? _poll;

  /// rides.next: each active or paused series' next ride (flow R2).
  List<Ride> _next = const [];

  /// "{n} min away" for rides on the way, from ride.live.
  Map<String, int> _eta = const {};
  bool _pushRegistered = false;
  StreamSubscription<PushEvent>? _pushEvents;

  /// The ride whose screen Home has open, so a second tap doesn't stack it.
  String? _openRideId;

  /// Series with a call under way (cancel, retry), so buttons can't be tapped twice.
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pushEvents ??= AppScope.of(context).push.events.listen(_onPush);
    if (_data == null) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _pushEvents?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _openRideId == null) _reload();
  }

  /// A series result (driver confirmed, no driver yet) reads Home again. A
  /// tapped ride notification opens its ride; one that arrives while the app
  /// is open makes Home ask for the latest.
  void _onPush(PushEvent e) {
    if (!mounted) return;
    final rideId = e.rideId;
    if (e.opened && rideId != null && rideId != _openRideId) {
      _openRide(rideId);
    } else if (_openRideId == null) {
      _reload();
    }
  }

  /// [withEta]: also ask ride.live for "{n} min away" (not on the
  /// background refresh, so only Track ride polls ride.live).
  void _load({bool withEta = true}) {
    final scope = AppScope.of(context);
    final api = scope.api;
    final next = api.home().then((h) async {
      // If the ride calls fail, Home still shows the series. One-time rides
      // (R6.7) come from rides.next too, with or without a series.
      try {
        _next = await api.nextRides();
        final eta = <String, int>{};
        for (final r in _next) {
          if (r.phase != RidePhase.onTheWay) continue;
          final m = withEta ? (await api.live(r.id)).etaMinutes : _eta[r.id];
          if (m != null) eta[r.id] = m;
        }
        _eta = eta;
      } on ApiException {
        _next = const [];
        _eta = const {};
      }
      return h;
    });
    _data = next;
    next.then((d) {
      if (!mounted) return;
      _lastData = d;
      _poll?.cancel();
      final now = scope.clock.now();
      final soon = _next.any((r) =>
          r.phase.isLive ||
          r.phase == RidePhase.findingDriver ||
          (r.phase == RidePhase.confirmed && r.pickupAt.difference(now) < const Duration(minutes: 90)));
      if (d.series.any((s) => s.status == SeriesStatus.findingDriver)) {
        _poll = Timer(findingRefresh, _reload);
      } else if (soon) {
        _poll = Timer(rideRefresh, () {
          if (mounted) setState(() => _load(withEta: false));
        });
      }
      _afterLoad(d);
    }, onError: (Object _) {});
  }

  /// [s]'s entry in rides.next.
  Ride? _rideFor(Series s) => _next.where((r) => r.seriesId == s.id && !r.isOneTime).firstOrNull;

  /// R6.7: the one-time rides in rides.next.
  List<Ride> get _oneTime => [for (final r in _next) if (r.isOneTime) r];

  // ---------------------------------------------------------------- R6

  /// R6.1 → R6.3; a driver found for a ride now opens Track ride.
  Future<void> _bookRide() async {
    _poll?.cancel();
    _clearMessages();
    final ride = await Navigator.of(context).push<Ride>(MaterialPageRoute(
      settings: const RouteSettings(name: BookRideScreen.routeName),
      builder: (_) => const BookRideScreen(),
    ));
    if (!mounted) return;
    if (ride != null) {
      await _openRide(ride.id, ride: ride);
    } else {
      _reload();
    }
  }

  /// R6.3 for a one-time ride still searching.
  Future<void> _openFinding(Ride ride) async {
    _poll?.cancel();
    _clearMessages();
    final res = await Navigator.of(context).push<FindingResult>(MaterialPageRoute(builder: (_) => FindingDriverScreen(ride: ride)));
    if (!mounted) return;
    final found = res?.ride;
    if (found != null) {
      await _openRide(found.id, ride: found);
    } else {
      _reload();
    }
  }

  /// R6.7 Cancel: the cancel sheet, then Home again.
  Future<void> _cancelOneTime(Ride ride) async {
    final r = await showCancelRideSheet(context, ride);
    if (r == null || !mounted) return;
    showInfo(context, 'Ride cancelled. There is nothing to pay.');
    _reload();
  }

  /// R6.7 "Try again" on a one-time ride no driver was found for.
  Future<void> _retryOneTime(Ride ride) async {
    if (!_busy.add(ride.id)) return;
    setState(() {});
    try {
      final again = await AppScope.of(context).api.retryOneTime(ride.id);
      if (!mounted) return;
      if (!again.bookedForLater) {
        _busy.remove(ride.id);
        await _openFinding(again);
        return;
      }
      showInfo(context, "We're looking for a driver again.");
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    }
    _busy.remove(ride.id);
    if (mounted) setState(_load);
  }

  Widget _oneTimeCard(Ride r) => OneTimeRideCard(
        ride: r,
        busy: _busy.contains(r.id),
        onCancel: () => _cancelOneTime(r),
        onDetails: () => r.phase == RidePhase.findingDriver ? _openFinding(r) : _openRide(r.id, ride: r),
        onTrack: () => _openRide(r.id, ride: r),
        onTryAgain: () => _retryOneTime(r),
        onPayRate: () => _openArrived(r),
      );

  Future<void> _afterLoad(HomeData d) async {
    final scope = AppScope.of(context);
    if (!_pushRegistered && d.series.isNotEmpty) {
      _pushRegistered = true;
      final token = await scope.push.token();
      if (token != null) {
        try {
          await scope.api.registerDevice(token, scope.push.platform);
        } on ApiException {
          _pushRegistered = false; // Try again on the next load.
        }
      }
      // The app was opened from a notification: go to its ride. A series
      // result needs nothing more: Home has just read the series.
      final launch = await scope.push.takeLaunchEvent();
      final rideId = launch?.rideId;
      if (rideId != null && mounted) {
        _openRide(rideId);
        return;
      }
    }
    // A finished ride the rider hasn't marked or rated opens R2.4, once.
    if (!mounted) return;
    final seen = _openedUnsettled[scope.api] ??= <String>{};
    final ride = _next
        .where((r) => r.phase == RidePhase.completed && r.riderPaidMark == null && !r.rated && !seen.contains(r.id))
        .firstOrNull;
    if (ride == null) return;
    seen.add(ride.id);
    _openArrived(ride);
  }

  /// R2.2 Track ride (and what follows it) for ride [id].
  Future<void> _openRide(String id, {Ride? ride}) async {
    _poll?.cancel();
    _clearMessages();
    _openRideId = id;
    // Track ride shows R2.4 itself once the ride ends: don't open it again.
    (_openedUnsettled[AppScope.of(context).api] ??= <String>{}).add(id);
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TrackRideScreen(rideId: id, ride: ride)));
    if (_openRideId == id) _openRideId = null;
    if (mounted) _reload();
  }

  /// R2.4 Arrived, pay and rate for a completed ride.
  Future<void> _openArrived(Ride ride) async {
    _poll?.cancel();
    _clearMessages();
    _openRideId = ride.id;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ArrivedScreen(ride: ride)));
    if (_openRideId == ride.id) _openRideId = null;
    if (mounted) _reload();
  }

  void _reload() {
    if (!mounted) return;
    setState(_load);
  }

  Future<void> _refresh() async {
    _reload();
    try {
      await _data;
    } catch (_) {
      // The error state shows on screen.
    }
  }

  /// A message from the last flow floats over the next screens and can
  /// cover their buttons: clear it when leaving Home.
  void _clearMessages() => ScaffoldMessenger.of(context).hideCurrentSnackBar();

  Future<void> _push(Widget screen) async {
    _poll?.cancel();
    _clearMessages();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) _reload();
  }

  Future<void> _startSetup() => _push(const NewCommuteScreen());

  DateTime get _today => dateOnly(AppScope.of(context).clock.now());

  void _viewRequest(Series s) => _push(ReviewRequestScreen(setup: CommuteSetup.fromSeries(s, today: _today), series: s));

  /// R1.7: R1.2 filled in, then R1.3 and R1.4, whose button retries.
  void _changeRequest(Series s) => _push(NewCommuteScreen(setup: CommuteSetup.fromSeries(s, today: _today)));

  /// After a cancel or retry: read Home again, and only then let the card
  /// go idle, so its progress shows until the new state is on screen.
  Future<void> _settle(Series s) async {
    if (mounted) {
      setState(_load);
      try {
        await _data;
      } catch (_) {
        // The error state shows on screen.
      }
    }
    _busy.remove(s.id);
    if (mounted) setState(() {});
  }

  Future<void> _retry(Series s) async {
    if (!_busy.add(s.id)) return;
    setState(() {});
    try {
      await AppScope.of(context).api.retrySeries(s.id);
      if (mounted) showInfo(context, requestSentMessage);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      await _settle(s);
    }
  }

  Future<void> _cancel(Series s) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel this request?'),
        content: const Text("Drivers will stop seeing it. You haven't paid anything."),
        actions: [
          TextButton(
            key: const Key('cancelRequest.keep'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep request'),
          ),
          TextButton(
            key: const Key('cancelRequest.confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Cancel request'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted || !_busy.add(s.id)) return;
    setState(() {});
    final api = AppScope.of(context).api;
    try {
      await api.cancelRequest(s.id);
      if (mounted) showInfo(context, 'Request cancelled.');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'already_assigned') {
        // No progress bar under the dialog: it would never stop animating.
        setState(() => _busy.remove(s.id));
        await _justAssigned(e.state is Series ? e.state as Series : s);
      } else {
        showInfo(context, e.message);
      }
    } finally {
      await _settle(s);
    }
  }

  /// The pick committed before the cancel: the rider keeps the driver, or ends the series.
  Future<void> _justAssigned(Series s) async {
    final driver = s.slots.map((x) => x.driver).whereType<Driver>().firstOrNull;
    final name = driver?.firstName ?? 'A driver';
    final end = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('home.justAssigned'),
        content: Text('$name was just assigned. Keep him, or end the series?'),
        actions: [
          TextButton(
            key: const Key('justAssigned.end'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('End the series'),
          ),
          TextButton(
            key: const Key('justAssigned.keep'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep him'),
          ),
        ],
      ),
    );
    if (end == true && mounted) await _push(EndCommuteScreen(series: s));
  }

  Widget _loadError(Object? error) {
    final message = error is ApiException ? error.message : 'Something went wrong loading your rides.';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          key: const Key('home.error'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
            const SizedBox(height: 16),
            PrimaryButton(key: const Key('home.retry'), label: 'Try again', onPressed: _reload),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: FutureBuilder<HomeData>(
          future: _data,
          builder: (context, snap) {
            if (snap.hasError) return _loadError(snap.error);
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator(color: AppColors.green));
            }
            final data = snap.data!;
            final series = data.series;
            return RefreshIndicator(
              color: AppColors.green,
              onRefresh: _refresh,
              child: ListView(
                key: Key(series.isEmpty ? 'home.empty' : 'home.commute'),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                children: [
                  _whereTo(now, data.profile),
                  const SizedBox(height: 14),
                  for (final r in _oneTime) ...[_oneTimeCard(r), const SizedBox(height: 14)],
                  if (series.isEmpty) _emptyState() else ..._seriesState(series, now, data.profile),
                ],
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: RiderTabBar(
        current: RiderTab.home,
        onSelect: (tab) {
          switch (tab) {
            case RiderTab.home:
              _reload();
            case RiderTab.schedule:
              _openSchedule();
            case RiderTab.account:
              _push(const AccountScreen());
          }
        },
      ),
    );
  }

  Widget _whereTo(DateTime now, RiderProfile profile) {
    final name = profile.firstName;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: AppColors.ink, borderRadius: BorderRadius.circular(20)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            name == null ? greetingFor(now) : '${greetingFor(now)}, $name',
            key: const Key('home.greeting'),
            style: AppText.body(13, color: AppColors.darkMuted),
          ),
          if (profile.oneTimeRidesEnabled) ...[
            const SizedBox(height: 12),
            Semantics(
              button: true,
              label: 'Where to? Book a ride now',
              excludeSemantics: true,
              child: Material(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  key: const Key('home.whereTo'),
                  borderRadius: BorderRadius.circular(14),
                  onTap: _bookRide,
                  child: SizedBox(
                    height: 52,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          const AppIcon(AppIcons.search, size: 20),
                          const SizedBox(width: 10),
                          Expanded(child: Text('Where to?', style: AppText.display(20, letterSpacing: 0))),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: AppColors.chip, borderRadius: BorderRadius.circular(999)),
                            child: Text('Now', style: AppText.body(12, weight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _emptyState() {
    return CardBox(
      radius: 20,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: AppColors.greenTint, borderRadius: BorderRadius.circular(12)),
            alignment: Alignment.center,
            child: const AppIcon(AppIcons.repeat, color: AppColors.green),
          ),
          const SizedBox(height: 12),
          Semantics(header: true, child: Text('No regular rides yet', style: AppText.display(22, letterSpacing: 0))),
          const SizedBox(height: 12),
          Text(
            'Going somewhere every weekday, or every Saturday? Set it up once and get the same driver '
            'at the same time, at a fixed fare per ride.',
            style: AppText.body(14, color: AppColors.muted, height: 1.45),
          ),
          const SizedBox(height: 12),
          PrimaryButton(
            key: const Key('home.setup'),
            label: 'Set up a daily or weekly ride',
            height: 48,
            onPressed: _startSetup,
          ),
        ],
      ),
    );
  }

  List<Widget> _seriesState(List<Series> series, DateTime now, RiderProfile profile) {
    final today = dateOnly(now);
    final active = series.where((s) => s.status == SeriesStatus.active || s.status == SeriesStatus.paused).firstOrNull;
    final finding = series.where((s) => s.status == SeriesStatus.findingDriver).firstOrNull;
    final dismissed = _dismissedNoShows[AppScope.of(context).api] ??= <String>{};
    final noShow = _next.where((x) => x.phase == RidePhase.noShow && !dismissed.contains(x.id)).firstOrNull;
    return [
      if (noShow != null) ...[
        CardBox(
          key: const Key('home.noShow'),
          color: AppColors.orangeTint,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                noShowMessage(noShow),
                style: AppText.body(14, color: AppColors.orangeText, weight: FontWeight.w600, height: 1.4),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: LinkButton(
                  key: const Key('home.noShow.gotIt'),
                  label: 'Got it',
                  color: AppColors.orangeText,
                  height: 40,
                  onPressed: () => setState(() => dismissed.add(noShow.id)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: Text('Your commute', style: AppText.display(22, letterSpacing: 0))),
            LinkButton(
              key: const Key('home.addRegular'),
              label: '+ Add a regular ride',
              size: 13,
              height: 32,
              onPressed: _startSetup,
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      for (final s in series) ...[
        switch (s.status) {
          SeriesStatus.findingDriver => _requestCard(s, now, noDriver: false),
          SeriesStatus.noDriverFound => _requestCard(s, now, noDriver: true),
          _ => _activeCard(s, now, oneTime: profile.oneTimeRidesEnabled),
        },
        const SizedBox(height: 14),
      ],
      if (active != null)
        _weekStrip(active, today)
      else if (finding != null)
        _waitingWeek(finding),
    ];
  }

  // ---------------------------------------------------------------- R1.5 / R1.7

  /// "8:40 AM (Fri 9:30 AM) · back at 6:30 PM · Cab · Sedan"
  String _timesLine(Series s) {
    final out = s.outbound;
    if (out.isEmpty) return s.rideType.label;
    final base = out.first.pickupTime;
    final exceptions = [for (final x in out) if (x.pickupTime != base) '${weekdayShort(x.weekday)} ${formatTime(x.pickupTime)}'];
    final back = s.returns;
    return [
      exceptions.isEmpty ? formatTime(base) : '${formatTime(base)} (${exceptions.join(', ')})',
      if (back.isNotEmpty) 'back at ${formatTime(back.first.pickupTime)}',
      s.rideType.label,
    ].join(' · ');
  }

  String _requestedLabel(Series s, DateTime now) {
    final at = s.requestedAt;
    final time = formatTime(at.hour * 60 + at.minute);
    return sameDay(at, now) ? 'Requested today, $time' : 'Requested ${formatDateCompact(at)}, $time';
  }

  Widget _requestCard(Series s, DateTime now, {required bool noDriver}) {
    final busy = _busy.contains(s.id);
    final route = s.returnTrip ? '${s.pickup.title} ⇄ ${s.drop.title}' : '${s.pickup.title} → ${s.drop.title}';
    return Container(
      key: Key(noDriver ? 'home.noDriver' : 'home.finding'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [BoxShadow(color: Color(0x0F12161A), blurRadius: 2, offset: Offset(0, 1))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_requestedLabel(s, now), style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
              ),
              StatusChip(
                noDriver ? 'No driver yet' : 'Finding your driver',
                key: Key(noDriver ? 'home.noDriverChip' : 'home.findingChip'),
                background: noDriver ? AppColors.orangeTint : AppColors.chip,
                foreground: noDriver ? AppColors.orangeText : AppColors.ink,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('${daysLabel(s.weekdays)} · $route', style: AppText.body(16, weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(_timesLine(s), key: const Key('home.requestTimes'), style: AppText.body(13, color: AppColors.muted)),
          const SizedBox(height: 12),
          Text(
            noDriver
                ? 'No ${s.rideType.noun} driver could take every one of these rides yet. '
                    'Try again, or change the times or ride type to reach more drivers.'
                : "We've sent your request to ${s.rideType.noun} drivers. We'll notify you as soon as your "
                    'driver is confirmed, usually within 15 minutes.',
            style: AppText.body(13, color: AppColors.ink, height: 1.45),
          ),
          const SizedBox(height: 14),
          if (busy) ...[
            const LinearProgressIndicator(key: Key('home.busy'), color: AppColors.green, backgroundColor: AppColors.greenTint),
            const SizedBox(height: 10),
          ],
          if (noDriver) ...[
            PrimaryButton(
              key: const Key('noDriver.retry'),
              label: 'Try again',
              height: 48,
              loading: busy,
              onPressed: () => _retry(s),
            ),
            const SizedBox(height: 8),
            OutlineButtonBox(
              key: const Key('noDriver.change'),
              label: 'Change times or ride type',
              onPressed: busy ? null : () => _changeRequest(s),
            ),
            const SizedBox(height: 8),
            OutlineButtonBox(
              key: const Key('home.cancelRequest'),
              label: 'Cancel request',
              onPressed: busy ? null : () => _cancel(s),
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: OutlineButtonBox(
                    key: const Key('home.viewRequest'),
                    label: 'View request',
                    onPressed: () => _viewRequest(s),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlineButtonBox(
                    key: const Key('home.cancelRequest'),
                    label: 'Cancel request',
                    onPressed: busy ? null : () => _cancel(s),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _waitingWeek(Series s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text('This week', style: AppText.body(15, weight: FontWeight.w600)),
        ),
        const SizedBox(height: 8),
        CardBox(
          key: const Key('home.waitingWeek'),
          child: Text(
            'Your rides start ${formatDateCompact(s.startDate)}, once your driver is confirmed.',
            style: AppText.body(14, color: AppColors.muted, height: 1.4),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- R1.6 / R2.1

  /// R3.2, for the active or paused series (or an empty schedule).
  void _openSchedule() {
    final data = _lastData;
    final s = data?.series.where((x) => x.status == SeriesStatus.active || x.status == SeriesStatus.paused).firstOrNull;
    _push(ScheduleScreen(seriesId: s?.id));
  }

  /// R3.5 End pause early: a new back-on date, tomorrow or later and before
  /// the current one.
  Future<void> _endPauseEarly(Series s) async {
    final p = s.pause;
    if (p == null) return;
    final tomorrow = addDays(_today, 1);
    final afterStart = addDays(p.from, 1);
    final first = tomorrow.isAfter(afterStart) ? tomorrow : afterStart;
    final last = addDays(p.backOn, -1);
    if (last.isBefore(first)) {
      showInfo(context, 'Your rides start again on ${formatDateCompact(p.backOn)}.');
      return;
    }
    final picked = await showCalendarPicker(context, title: 'Back on', first: first, last: last, initial: first);
    if (picked == null || !mounted || !_busy.add(s.id)) return;
    setState(() {});
    try {
      await AppScope.of(context).api.endPause(s.id, backOn: picked);
      if (mounted) showInfo(context, 'Welcome back. Rides start again on ${formatDateCompact(picked)}.');
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      await _settle(s);
    }
  }

  /// R5.4 "Keep my commute": the scheduled end is undone.
  Future<void> _keep(Series s) async {
    if (!_busy.add(s.id)) return;
    setState(() {});
    try {
      await keepCommute(context, s);
    } finally {
      await _settle(s);
    }
  }

  Widget _activeCard(Series s, DateTime now, {bool oneTime = false}) {
    final pause = s.pause;
    final ending = s.endScheduled ? EndingNotice(series: s, busy: _busy.contains(s.id), onKeep: () => _keep(s)) : null;
    if (s.status == SeriesStatus.paused || (pause != null && pause.isRunning)) {
      return PausedCard(
        ending: ending,
        series: s,
        busy: _busy.contains(s.id),
        onEndEarly: () => _endPauseEarly(s),
        onViewSchedule: _openSchedule,
      );
    }
    final ride = _rideFor(s);
    return NextRideCard(
      ending: ending,
      pauseStarts: pause != null && pause.isScheduled ? pause.from : null,
      series: s,
      ride: ride,
      now: now,
      etaMinutes: ride == null ? null : _eta[ride.id],
      onTrack: ride == null ? null : () => _openRide(ride.id, ride: ride),
      onPayRate: ride == null ? null : () => _openArrived(ride),
      onSkip: () => _push(SkipScreen(series: s, date: ride?.date)),
      onDetails: ride == null ? null : () => _push(ReplacementScreen(ride: ride)),
      onSkipRide: ride == null ? null : () => _skipRide(s, ride),
      onGotIt: ride == null ? null : () => _gotIt(s, ride),
      // R4.3 "Book a one-time ride", only while one-time rides are on.
      onBookOneTime: oneTime ? _bookRide : null,
      lateMinutes: ride == null ? null : ride.minutesLate(now, etaMinutes: _eta[ride.id]),
    );
  }

  /// R4.1 "Skip this ride": this one ride, at once (the 1-hour cutoff applies).
  Future<void> _skipRide(Series s, Ride ride) async {
    if (!_busy.add(s.id)) return;
    setState(() {});
    try {
      await AppScope.of(context).api.skipRides([ride.id]);
      if (mounted) showInfo(context, 'Skipped. There is nothing to pay for this ride.');
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      await _settle(s);
    }
  }

  /// R4.3 "Got it": the failed ride stops showing; Home goes on to the next.
  Future<void> _gotIt(Series s, Ride ride) async {
    if (!_busy.add(s.id)) return;
    setState(() {});
    try {
      await AppScope.of(context).api.dismissRide(ride.id);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      await _settle(s);
    }
  }

  Widget _weekStrip(Series s, DateTime today) {
    final monday = weekStart(today);
    final showWeekend = s.weekdays.any((d) => d > 5);
    final count = showWeekend ? 7 : 5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(child: Text('This week', style: AppText.body(15, weight: FontWeight.w600))),
              LinkButton(
                key: const Key('home.fullSchedule'),
                label: 'Full schedule',
                size: 13,
                height: 32,
                onPressed: _openSchedule,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: _dayCell(monday.add(Duration(days: i)), s, today)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _dayCell(DateTime day, Series s, DateTime today) {
    final isToday = sameDay(day, today);
    final legs = s.slots.where((x) => x.weekday == day.weekday && x.active).length;
    final booked = !day.isBefore(s.startDate) && !day.isBefore(today);
    final dotColor = isToday ? AppColors.yellow : AppColors.outline;
    return Container(
      key: Key('home.day.${day.weekday}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: isToday ? AppColors.ink : AppColors.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(weekdayShort(day.weekday), style: AppText.body(12, color: isToday ? AppColors.darkMuted : AppColors.muted)),
          const SizedBox(height: 4),
          Text('${day.day}', style: AppText.body(16, weight: FontWeight.w600, color: isToday ? Colors.white : AppColors.ink)),
          const SizedBox(height: 4),
          SizedBox(
            height: 8,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (booked)
                  for (var l = 0; l < legs; l++) ...[
                    if (l > 0) const SizedBox(width: 4),
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: dotColor, width: 1.5)),
                    ),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
