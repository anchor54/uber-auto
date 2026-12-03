import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../onboarding/onboarding_common.dart';
import 'paused_banner.dart';

/// Where to send a bank transfer (shown by "Bank transfer details").
/// Placeholder account details until the company account is final.
const bankTransferDetails = <(String, String)>[
  ('Account name', 'Commute Rides Pvt Ltd'),
  ('Account number', '50200012345678'),
  ('IFSC', 'HDFC0001234'),
  ('Bank', 'HDFC Bank, Koramangala'),
];

/// D5.2 Renewal due and D5.3 Account paused, as a pushed screen (from the
/// plan card's "Pay now", "Pay and reactivate" or "Manage", Today's chip and
/// Requests). The content is [RenewalView].
class RenewalScreen extends StatelessWidget {
  const RenewalScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: SafeArea(child: RenewalView()),
    );
  }
}

/// The renewal's content by the plan's state (subscription.get):
///
/// * due: the "Due · {n} days left" chip, "Your {month} plan fee is due",
///   the amount, pay-by date, UPI ID and reference with Copy, the warning,
///   "I've paid ₹{price}" and "Bank transfer details" (D5.2);
/// * claimed: "Checking your payment", "Paid on {date}. We'll confirm soon.";
///   a rejected claim shows why and the button is active again;
/// * paused: [PausedBanner], the amount and "I've paid ₹{price}, reactivate"
///   (D5.3), then the checking state;
/// * paid ("Manage"): the plan, paid till and the next fee, the payment
///   details; "I've paid" from 4 days before the month.
///
/// Read again on pushes, on resume, on pull-down and, while a claim waits,
/// every [AppScope.refreshEvery]. With [embedded] (Today while paused) there
/// is no back button and [onReactivated] runs once the driver is live again.
class RenewalView extends StatefulWidget {
  const RenewalView({super.key, this.initial, this.embedded = false, this.onReactivated});

  /// The plan already read (Today), so the first frame isn't a spinner.
  final Plan? initial;
  final bool embedded;
  final VoidCallback? onReactivated;

  @override
  State<RenewalView> createState() => _RenewalViewState();
}

class _RenewalViewState extends State<RenewalView> with DriverRefresh<RenewalView> {
  Plan? _plan;
  Object? _loadError;
  bool _claiming = false;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _plan = widget.initial;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
    startRefreshing();
  }

  bool _started = false;

  @override
  void refresh() => _load();

  @override
  bool get keepRefreshing => _waiting(_plan);

  static bool _waiting(Plan? p) => p != null && (p.state == RenewalState.claimed || (p.renewal?.claimOpen ?? false));

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    final api = AppScope.of(context).api;
    try {
      final p = await api.plan();
      if (!mounted) return;
      final before = _plan;
      setState(() {
        _plan = p;
        _loadError = null;
      });
      if (before != null && before.state == RenewalState.paused && p.state != RenewalState.paused) {
        showInfo(context, 'Your account is active again.');
        widget.onReactivated?.call();
      } else if (before != null && _waiting(before) && p.state == RenewalState.paid) {
        final till = p.subscriptionUntil ?? p.renewal?.paidTill;
        showInfo(context, till == null ? 'Payment received.' : "Payment received. You're paid till ${formatDayMonth(till)}.");
      }
    } on ApiException catch (e) {
      if (mounted && _plan == null) setState(() => _loadError = e);
    } finally {
      _loading = false;
    }
  }

  Future<void> _pullDown() => _load();

  Future<void> _paid() async {
    final p = _plan;
    if (p == null || _claiming) return;
    setState(() {
      _claiming = true;
      _error = null;
    });
    final api = AppScope.of(context).api;
    try {
      await api.claimPayment(periodStart: p.renewal?.monthStart);
    } on ApiException catch (e) {
      if (!mounted) return;
      // Already claimed: the reload below shows it waiting.
      if (e.code != 'already_claimed') setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _claiming = false);
    }
    if (mounted) await _load();
  }

  Future<void> _copy(String text, String what) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      // No clipboard (tests, some browsers): the text is on screen anyway.
    }
    if (mounted) showInfo(context, '$what copied');
  }

  void _bankDetails(Plan p) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            key: const Key('renewal.bankDetails'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Bank transfer details', style: AppText.display(20)),
              const SizedBox(height: 12),
              for (final (label, value) in bankTransferDetails) SummaryRow(label, value),
              SummaryRow('Reference', p.reference),
              const SizedBox(height: 10),
              Text('Add your reference so we can match the payment, then tap "I\'ve paid".',
                  style: AppText.body(13, color: AppColors.muted, height: 1.45)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _plan;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.embedded) const FlowHeader(),
        Expanded(
          child: p == null
              ? LoadingBody(
                  error: _loadError,
                  onRetry: () {
                    setState(() => _loadError = null);
                    _load();
                  },
                )
              : RefreshIndicator(
                  color: AppColors.yellow,
                  onRefresh: _pullDown,
                  child: SingleChildScrollView(
                    key: const Key('renewal.list'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(20, widget.embedded ? 20 : 4, 20, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: _content(p),
                    ),
                  ),
                ),
        ),
        if (p != null) _bottom(p),
      ],
    );
  }

  List<Widget> _content(Plan p) {
    final r = p.renewal;
    final month = r?.month ?? '';
    final rejected = _rejected(p);
    final notes = <Widget>[
      if (rejected != null) ...[
        const SizedBox(height: 12),
        NoteBox(
          key: const Key('renewal.rejected'),
          icon: Icons.error_outline,
          color: AppColors.orange,
          text: "We couldn't find your payment: ${rejected.rejectReason ?? 'not received'}",
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!, key: const Key('renewal.error'), style: AppText.body(14, color: AppColors.orange, height: 1.4)),
      ],
    ];
    switch (p.state) {
      case RenewalState.paused:
        return [
          PausedBanner(plan: p),
          const SizedBox(height: 16),
          _amountCard(p),
          ...notes,
        ];
      case RenewalState.paid:
        final till = p.subscriptionUntil ?? r?.paidTill;
        return [
          if (till != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Chip2('Paid till ${formatDayMonth(till)}',
                  key: const Key('renewal.chip'), background: AppColors.greenDark, foreground: AppColors.green),
            ),
          const SizedBox(height: 10),
          Semantics(header: true, child: Text(p.label, style: AppText.display(28))),
          const SizedBox(height: 8),
          Text(r?.label ?? '', key: const Key('renewal.label'), style: AppText.body(15, color: AppColors.muted, height: 1.45)),
          const SizedBox(height: 6),
          Text('One flat monthly fee. Keep every fare.', style: AppText.body(14, color: AppColors.muted, height: 1.45)),
          const SizedBox(height: 16),
          _amountCard(p),
          const SizedBox(height: 12),
          const NoteBox(
            icon: Icons.calendar_month_outlined,
            text: "Pay by the 1st of each month by UPI or bank transfer. If it isn't received by the 4th, your account pauses until you pay.",
          ),
          ...notes,
        ];
      case RenewalState.due:
      case RenewalState.claimed:
        final chip = p.state == RenewalState.claimed ? 'Checking your payment' : (r?.chip ?? 'Due');
        return [
          Align(
            alignment: Alignment.centerLeft,
            child: Chip2(
              chip,
              key: const Key('renewal.chip'),
              background: p.state == RenewalState.claimed ? AppColors.cardRaised : AppColors.yellow,
              foreground: p.state == RenewalState.claimed ? AppColors.muted : AppColors.onYellow,
            ),
          ),
          const SizedBox(height: 10),
          Semantics(
            header: true,
            child: Text(month.isEmpty ? 'Your plan fee is due' : 'Your $month plan fee is due', style: AppText.display(28)),
          ),
          const SizedBox(height: 8),
          Text('Your rides go ahead. New requests pause until you pay.',
              key: const Key('renewal.line'), style: AppText.body(15, color: AppColors.muted, height: 1.45)),
          const SizedBox(height: 16),
          _amountCard(p),
          if (p.state == RenewalState.due && r?.warning != null) ...[
            const SizedBox(height: 12),
            NoteBox(key: const Key('renewal.warning'), icon: Icons.warning_amber_rounded, color: AppColors.yellow, text: r!.warning!),
          ],
          ...notes,
        ];
    }
  }

  /// The newest claim, if the admin turned it down and nothing waits since.
  SubscriptionPayment? _rejected(Plan p) {
    final c = p.renewal?.latestClaim ?? p.latestClaim;
    if (c == null || c.status != PaymentStatus.rejected || _waiting(p)) return null;
    return c;
  }

  /// "{vehicle type} plan · {month}" ₹{price}; Pay by; UPI ID · reference with Copy.
  Widget _amountCard(Plan p) {
    final r = p.renewal;
    final month = r?.month ?? '';
    return CardBox(
      key: const Key('renewal.amount'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(month.isEmpty ? p.label : '${p.label} · $month',
                    key: const Key('renewal.planMonth'), style: AppText.body(14, color: AppColors.muted)),
              ),
              const SizedBox(width: 12),
              Text(rupees(p.price), key: const Key('renewal.price'), style: AppText.display(22, letterSpacing: 0)),
            ],
          ),
          if (r != null && r.payByLabel.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text('Pay by', style: AppText.body(14, color: AppColors.muted))),
                const SizedBox(width: 12),
                Flexible(
                  flex: 2,
                  child: Text(r.payByLabel,
                      key: const Key('renewal.payBy'), textAlign: TextAlign.right, style: AppText.body(14, weight: FontWeight.w600)),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          const Hairline(),
          const SizedBox(height: 10),
          Text('UPI ID · reference', style: AppText.body(13, color: AppColors.muted)),
          const SizedBox(height: 2),
          Text('${p.payeeUpi} · ${p.reference}', key: const Key('renewal.upiReference'), style: AppText.body(16, weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              // Both read "Copy" as in the spec; KeyedSubtree keeps their
              // label keys from clashing as siblings.
              KeyedSubtree(
                key: const Key('renewal.copyUpi'),
                child: LinkButton(label: 'Copy', onPressed: () => _copy(p.payeeUpi, 'UPI ID')),
              ),
              KeyedSubtree(
                key: const Key('renewal.copyReference'),
                child: LinkButton(label: 'Copy', onPressed: () => _copy(p.reference, 'Reference')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bottom(Plan p) {
    final waiting = _waiting(p);
    final r = p.renewal;
    final paused = p.state == RenewalState.paused;
    final canClaim = r?.canClaim ?? true;
    final price = rupees(p.price);
    final claimedAt = (r?.latestClaim ?? p.latestClaim)?.claimedAt;
    final Widget button;
    if (waiting) {
      button = const PrimaryButton(label: 'Checking your payment', height: 52, onPressed: null);
    } else if (paused) {
      button = PrimaryButton(label: "I've paid $price, reactivate", height: 52, loading: _claiming, onPressed: _paid);
    } else if (p.state == RenewalState.due || canClaim) {
      button = PrimaryButton(label: "I've paid $price", height: 52, loading: _claiming, onPressed: canClaim ? _paid : null);
    } else {
      button = const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          button,
          if (waiting) ...[
            const SizedBox(height: 8),
            Text(
              "Paid on ${formatDayMonth(claimedAt ?? AppScope.of(context).clock.now())}. We'll confirm soon.",
              key: const Key('renewal.checking'),
              textAlign: TextAlign.center,
              style: AppText.body(13, color: AppColors.muted, height: 1.4),
            ),
          ] else
            LinkButton(label: 'Bank transfer details', onPressed: () => _bankDetails(p)),
        ],
      ),
    );
  }
}
