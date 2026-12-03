import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../ui/tab_bar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../regular_days/regular_days_screen.dart';
import '../requests/requests_screen.dart';
import '../time_off/time_off_screen.dart';
import '../today/today_screen.dart';
import '../week/week_screen.dart';

/// The signed-in app: the bottom bar (Today, Requests, Earnings, Account)
/// and the tab's screen. Each tab is read again whenever it opens.
///
/// Today is the daily run (D3.1); Your week (D2.3) opens from it and from
/// the win banner on Requests. Earnings and Account come with their own flows.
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
      DriverTab.earnings => const _ComingSoon(key: ValueKey('earnings'), title: 'Earnings', flow: 'D4'),
      DriverTab.account => _ComingSoon(
          key: const ValueKey('account'),
          title: 'Account',
          flow: 'D5',
          line: widget.profile?.name,
          // D4: time off and regular days live here too.
          actions: [
            OutlineButtonBox(
              key: const Key('account.timeOff'),
              label: 'Time off',
              height: 54,
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TimeOffScreen())),
            ),
            const SizedBox(height: 10),
            OutlineButtonBox(
              key: const Key('account.regularDays'),
              label: 'Your regular days',
              height: 54,
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RegularDaysScreen())),
            ),
          ],
        ),
    };
    return Scaffold(
      body: body,
      bottomNavigationBar: DriverTabBar(current: _tab, onSelect: _select),
    );
  }
}

class _ComingSoon extends StatelessWidget {
  const _ComingSoon({super.key, required this.title, required this.flow, this.line, this.actions = const []});

  final String title;
  final String flow;
  final String? line;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: Text(title, style: AppText.display(28))),
            if (line != null) ...[
              const SizedBox(height: 8),
              Text(line!, style: AppText.body(15)),
            ],
            const SizedBox(height: 12),
            Text('This comes with flow $flow.', style: AppText.body(14, color: AppColors.muted)),
            if (actions.isNotEmpty) ...[const SizedBox(height: 20), ...actions],
          ],
        ),
      ),
    );
  }
}
