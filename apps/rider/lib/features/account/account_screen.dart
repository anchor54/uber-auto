import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/tab_bar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../auth/welcome_screen.dart';
import '../commute_setup/setup_screen.dart';
import '../schedule/change_time_screen.dart';
import '../schedule/pause_screen.dart';
import '../schedule/r3_copy.dart';
import '../schedule/schedule_screen.dart';
import 'end_commute_screen.dart';
import 'ending_notice.dart';
import 'ride_history_screen.dart';
import 'usual_payment_sheet.dart';

/// R5.1 Account: the rider's name and phone; "Your regular rides", one card
/// per series (newest first) with its status chip, "{pickup} ⇄ {drop-off} ·
/// {days}" and "Per ride, paid to {driver}" ₹{fare} (R5.4: the last-ride
/// line and Keep my commute while an end is scheduled); tapping a card opens
/// its sheet (Change times, Pause commute, End commute). "Payments": the
/// usual method with Change ([UsualPaymentSheet]) and "Ride history ·
/// {month}" with View ([RideHistoryScreen]). "Past": ended series of the
/// last 30 days, greyed. "Sign out", after a confirmation. The bottom bar.
///
/// Opens from the Account tab; Home on the tab bar goes back. Reads
/// account.get whenever it opens and after every change.
///
/// Keys: `account.list`, `account.name`, `account.phone`, `account.empty`,
/// per series `account.series.{id}` (the card), `account.chip.{id}`,
/// `account.fare.{id}`, `account.lastRide.{id}`, `account.keep.{id}`
/// (also `keep_my_commute`), per past series `account.past.{id}`;
/// `account.payment` (UPI / Cash), `account.changePayment` (also `change`),
/// `account.historyLine`, `account.viewHistory` (also `view`),
/// `account.signOut` (also `sign_out`); the sheet's `seriesSheet`,
/// `change_times`, `pause_commute`, `end_commute`, `keep_my_commute`; the
/// sign-out dialog's `signOut.cancel` and `sign_out`.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  Future<AccountSummary>? _data;
  bool _busy = false;
  bool _signingOut = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_data == null) _load();
  }

  void _load() {
    _data = AppScope.of(context).api.account();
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

  Future<void> _push(Widget screen) async {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => screen));
    _reload();
  }

  // ---------------------------------------------------------------- actions

  Future<void> _openSheet(SeriesCard c) async {
    final s = c.series;
    final live = s.status == SeriesStatus.active || s.status == SeriesStatus.paused;
    final options = <(String, String)>[
      if (live) ('change', 'Change times'),
      if (live && s.pause == null && s.status == SeriesStatus.active && !s.endScheduled) ('pause', 'Pause commute'),
      if (c.canEnd) ('end', 'End commute'),
      if (c.canKeep) ('keep', 'Keep my commute'),
    ];
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          key: const Key('seriesSheet'),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text(c.route, style: AppText.display(20, letterSpacing: 0))),
              const SizedBox(height: 4),
              Text('${c.days} · ${s.rideType.label}', style: AppText.body(14, color: AppColors.muted)),
              const SizedBox(height: 8),
              if (options.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    s.status == SeriesStatus.findingDriver
                        ? "We're still finding your driver. You can cancel the request from Home."
                        : 'Nothing to change here.',
                    style: AppText.body(14, height: 1.4),
                  ),
                ),
              for (final (value, label) in options) _SheetRow(label: label, onTap: () => Navigator.of(context).pop(value)),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'change':
        await _push(ChangeWeekdayScreen(series: s));
      case 'pause':
        await _push(PauseScreen(series: s));
      case 'end':
        await _push(EndCommuteScreen(series: s));
      case 'keep':
        await _keep(s);
    }
  }

  Future<void> _keep(Series s) async {
    if (_busy) return;
    setState(() => _busy = true);
    await keepCommute(context, s);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _load();
    });
  }

  Future<void> _changePayment(AccountSummary a) async {
    final method = await UsualPaymentSheet.show(context, current: a.usualPayment);
    if (method == null || !mounted || method == a.usualPayment || _busy) return;
    setState(() => _busy = true);
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Stored on each series: every live one changes.
      for (final c in a.series) {
        await api.setUsualPayment(c.id, method);
      }
      toast(messenger, method == PaymentMethod.upi ? 'You usually pay by UPI.' : 'You usually pay in cash.');
    } on ApiException catch (e) {
      toast(messenger, errorText(e));
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _load();
    });
  }

  Future<void> _signOut() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text("Your rides stay booked. You won't get notifications until you sign in again."),
        actions: [
          TextButton(key: const Key('signOut.cancel'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(key: labelKey('Sign out'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Sign out')),
        ],
      ),
    );
    if (yes != true || !mounted || _signingOut) return;
    setState(() => _signingOut = true);
    final scope = AppScope.of(context);
    final navigator = Navigator.of(context);
    String? token;
    try {
      token = await scope.push.token();
    } catch (_) {
      token = null;
    }
    try {
      await scope.api.signOut(pushToken: token);
    } on ApiException {
      // Signed out on this device either way.
    }
    navigator.pushAndRemoveUntil(MaterialPageRoute<void>(builder: (_) => const WelcomeScreen()), (_) => false);
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The header stays put; the rest scrolls.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Semantics(header: true, child: Text('Account', style: AppText.display(28))),
            ),
            Expanded(
              child: FutureBuilder<AccountSummary>(
                future: _data,
                builder: (context, snap) {
                  if (snap.hasError) return _error(snap.error);
                  if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.green));
                  return RefreshIndicator(color: AppColors.green, onRefresh: _refresh, child: _content(snap.data!));
                },
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: RiderTabBar(
        current: RiderTab.account,
        onSelect: (tab) {
          switch (tab) {
            case RiderTab.home:
              Navigator.of(context).maybePop();
            case RiderTab.schedule:
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const ScheduleScreen()));
            case RiderTab.account:
              _reload();
          }
        },
      ),
    );
  }

  Widget _error(Object? e) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const Key('account.error'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(errorText(e ?? ''), textAlign: TextAlign.center, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
              const SizedBox(height: 16),
              PrimaryButton(key: const Key('account.retry'), label: 'Try again', onPressed: _reload),
            ],
          ),
        ),
      );

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
        child: Semantics(header: true, child: Text(text, style: AppText.body(15, weight: FontWeight.w600))),
      );

  Widget _content(AccountSummary a) {
    final month = a.month;
    final monthName = formatMonth(month.month).split(' ').first;
    return ListView(
      key: const Key('account.list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        CardBox(
          child: Row(
            children: [
              Avatar(_initials(a.name), size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a.name ?? 'Rider', key: const Key('account.name'), style: AppText.body(16, weight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(a.phone, key: const Key('account.phone'), style: AppText.body(14, color: AppColors.muted)),
                  ],
                ),
              ),
            ],
          ),
        ),
        _heading('Your regular rides'),
        if (a.series.isEmpty)
          CardBox(
            key: const Key('account.empty'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('No regular rides yet.', style: AppText.body(14, color: AppColors.muted)),
                const SizedBox(height: 12),
                PrimaryButton(
                  label: 'Set up a daily or weekly ride',
                  height: 48,
                  onPressed: () => _push(const NewCommuteScreen()),
                ),
              ],
            ),
          ),
        for (final c in a.series) ...[_seriesCard(c), const SizedBox(height: 12)],
        _heading('Payments'),
        CardBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('You usually pay drivers by', style: AppText.body(13, color: AppColors.muted)),
                        const SizedBox(height: 2),
                        Text(a.usualPayment.label, key: const Key('account.payment'), style: AppText.body(15, weight: FontWeight.w600)),
                      ],
                    ),
                  ),
                  if (a.series.isNotEmpty)
                    LinkButton(key: const Key('account.changePayment'), label: 'Change', onPressed: _busy ? null : () => _changePayment(a)),
                ],
              ),
              const SizedBox(height: 10),
              const Hairline(),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Ride history · $monthName', style: AppText.body(13, color: AppColors.muted)),
                        const SizedBox(height: 2),
                        Text(
                          '${month.rides} rides · ${month.notMarked} not marked paid',
                          key: const Key('account.historyLine'),
                          style: AppText.body(15,
                              weight: FontWeight.w600, color: month.notMarked > 0 ? AppColors.orangeText : AppColors.ink),
                        ),
                      ],
                    ),
                  ),
                  LinkButton(key: const Key('account.viewHistory'), label: 'View', onPressed: () => _push(const RideHistoryScreen())),
                ],
              ),
            ],
          ),
        ),
        if (a.past.isNotEmpty) ...[
          _heading('Past'),
          for (final c in a.past) ...[_pastCard(c), const SizedBox(height: 12)],
        ],
        const SizedBox(height: 20),
        OutlineButtonBox(
          key: const Key('account.signOut'),
          label: 'Sign out',
          height: 48,
          onPressed: _signingOut ? null : _signOut,
        ),
      ],
    );
  }

  static String _initials(String? name) {
    final parts = (name ?? '').split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }

  Widget _seriesCard(SeriesCard c) {
    final s = c.series;
    final (bg, fg) = chipColors(c.chip);
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        key: Key('account.series.${c.id}'),
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openSheet(c),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(s.rideType.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(15, weight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 8),
                  Flexible(child: StatusChip(c.chip, key: Key('account.chip.${c.id}'), background: bg, foreground: fg)),
                ],
              ),
              const SizedBox(height: 8),
              Text('${c.route} · ${c.days}', style: AppText.body(14, color: AppColors.ink, height: 1.35)),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(child: Text(c.fareLine, style: AppText.body(13, color: AppColors.muted))),
                  const SizedBox(width: 8),
                  Text('₹${c.fare}', key: Key('account.fare.${c.id}'), style: AppText.display(20, letterSpacing: 0)),
                ],
              ),
              if (c.canKeep) ...[
                const SizedBox(height: 10),
                if (c.lastRideLine != null)
                  Text(
                    c.lastRideLine!,
                    key: Key('account.lastRide.${c.id}'),
                    style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orangeText, height: 1.4),
                  ),
                const SizedBox(height: 8),
                OutlineButtonBox(
                  key: Key('account.keep.${c.id}'),
                  label: 'Keep my commute',
                  onPressed: _busy ? null : () => _keep(s),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _pastCard(SeriesCard c) {
    final s = c.series;
    return Opacity(
      opacity: 0.6,
      child: CardBox(
        key: Key('account.past.${c.id}'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(s.rideType.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(15, weight: FontWeight.w600))),
                const SizedBox(width: 8),
                Flexible(child: StatusChip(c.chip, background: AppColors.chip, foreground: AppColors.muted)),
              ],
            ),
            const SizedBox(height: 8),
            Text('${c.route} · ${c.days}', style: AppText.body(14, color: AppColors.muted, height: 1.35)),
          ],
        ),
      ),
    );
  }
}

/// One action of the series sheet, keyed by its label (`change_times`, …).
class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          key: labelKey(label),
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            height: 52,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: AppText.body(16,
                        weight: FontWeight.w600, color: label == 'End commute' ? AppColors.orangeText : AppColors.ink),
                  ),
                ),
                const AppIcon(AppIcons.chevronRight, size: 20, color: AppColors.muted),
              ],
            ),
          ),
        ),
      );
}
