import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../account/account_screen.dart';
import '../earnings/earnings_screen.dart';
import '../one_time/one_time_controller.dart';
import '../one_time/one_time_request_card.dart';
import '../../ui/tab_bar.dart';
import '../requests/requests_screen.dart';
import '../today/today_screen.dart';
import '../week/week_screen.dart';

/// The signed-in app: the bottom bar (Today, Requests, Earnings, Account)
/// and the tab's screen. Each tab is read again whenever it opens.
///
/// Today is the daily run (D3.1); Your week (D2.3) opens from it and from
/// the win banner on Requests. Earnings (D5.1) and Account carry the plan card.
///
/// D6: the shell runs the one-time switch ([OneTimeController]: the position
/// every 30 s while it is on) and shows a ringing request full screen
/// ([OneTimeRequestCard]) when a push says one came, or a look finds one.
class DriverShell extends StatefulWidget {
  const DriverShell({super.key, this.profile, this.initialTab = DriverTab.requests, this.showLiveBanner = false});

  final DriverProfile? profile;
  final DriverTab initialTab;

  /// Just went live (D1): Requests shows the green "You're live" banner.
  final bool showLiveBanner;

  @override
  State<DriverShell> createState() => _DriverShellState();
}

class _DriverShellState extends State<DriverShell> {
  late DriverTab _tab = widget.initialTab;

  /// Bumped on every tab tap, so the tab's screen is built afresh and reloads.
  int _opened = 0;

  /// The win banner opened Your week in the Today tab (at this week's
  /// Monday); any tab tap goes back to the tab's own screen.
  bool _week = false;
  DateTime? _weekStart;

  OneTimeController? _oneTime;
  StreamSubscription<String>? _pushes;
  bool _looking = false;

  /// Requests already shown full screen, so each rings once.
  final Set<String> _rung = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_oneTime != null) return;
    final scope = AppScope.of(context);
    _oneTime = OneTimeController(
      api: scope.api,
      source: scope.location,
      locationEvery: scope.oneTimeLocationEvery,
      requestsEvery: scope.oneTimeRequestsEvery,
    )..onLookForRequests = _lookForRequests;
    _pushes = scope.api.pushes.where((k) => k == 'offer_ride_now').listen((_) => _lookForRequests());
  }

  @override
  void dispose() {
    _pushes?.cancel();
    _oneTime?.dispose();
    super.dispose();
  }

  /// D6.1: a now-request still open that hasn't rung yet opens full screen.
  Future<void> _lookForRequests() async {
    if (_looking || !mounted) return;
    _looking = true;
    try {
      final api = AppScope.of(context).api;
      final now = AppScope.of(context).clock.now();
      final list = await api.offers();
      if (!mounted) return;
      final o = list.offers.where((o) => o.ringsNow && o.openAt(now) && !o.dismissed && !_rung.contains(o.id)).firstOrNull;
      if (o == null) return;
      _rung.add(o.id);
      await Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => OneTimeRequestCard(offer: o)));
      // Back from the request (or its ride): the tab reads again.
      if (mounted) setState(() => _opened++);
    } on ApiException {
      // Not live, or offline: the next push or look tries again.
    } finally {
      _looking = false;
    }
  }

  void _select(DriverTab tab) => setState(() {
        _tab = tab;
        _week = false;
        _weekStart = null;
        _opened++;
      });

  /// The win banner on Requests: Your week (D2.3) at the week the new rides
  /// start, in the Today tab so the bottom bar stays.
  void _openWeek(DateTime? start) => setState(() {
        _tab = DriverTab.today;
        _week = true;
        _weekStart = start;
        _opened++;
      });

  @override
  Widget build(BuildContext context) {
    final Widget body = switch (_tab) {
      DriverTab.today when _week => WeekScreen(
          key: ValueKey('week.$_opened'),
          start: _weekStart,
          onOpenRequests: () => _select(DriverTab.requests),
        ),
      DriverTab.today => TodayScreen(
          key: ValueKey('today.$_opened'),
          onOpenRequests: () => _select(DriverTab.requests),
        ),
      DriverTab.requests => RequestsScreen(
          key: ValueKey('requests.$_opened'),
          profile: widget.profile,
          onOpenWeek: _openWeek,
          showLiveBanner: widget.showLiveBanner,
        ),
      DriverTab.earnings => EarningsScreen(key: ValueKey('earnings.$_opened')),
      DriverTab.account => AccountScreen(key: ValueKey('account.$_opened'), profile: widget.profile),
    };
    return Scaffold(
      body: body,
      bottomNavigationBar: DriverTabBar(current: _tab, onSelect: _select),
    );
  }
}
