import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../onboarding/onboarding_common.dart';
import '../renewal/plan_card.dart';

/// D5.1 Earnings: the month (arrows for earlier months), fares received as
/// the driver marked them (UPI · cash), commission ₹0, "Not paid yet" (tap:
/// the rides, each with "Mark paid"), the regular riders with their fare,
/// and the plan card ([PlanCard]). Reads earnings.month and the plan each
/// time it opens and when the month changes.
class EarningsScreen extends StatefulWidget {
  const EarningsScreen({super.key});

  @override
  State<EarningsScreen> createState() => _EarningsScreenState();
}

class _EarningsScreenState extends State<EarningsScreen> {
  DateTime? _month;
  Earnings? _earnings;
  Plan? _plan;
  Object? _error;
  bool _loading = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_month == null) {
      final now = AppScope.of(context).clock.now();
      _month = DateTime(now.year, now.month);
      _load();
    }
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    final api = AppScope.of(context).api;
    final month = _month!;
    try {
      final e = await api.earnings(month);
      Plan? p;
      try {
        p = await api.plan();
      } on ApiException {
        p = null;
      }
      if (!mounted) return;
      setState(() {
        _earnings = e;
        _plan = p;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      _loading = false;
    }
  }

  void _moveMonth(int by) {
    final m = _month!;
    setState(() {
      _month = DateTime(m.year, m.month + by);
      _earnings = null;
      _error = null;
    });
    _load();
  }

  bool _isCurrent(DateTime now) => _month!.year == now.year && _month!.month == now.month;

  Future<void> _openUnpaid(Earnings e) async {
    var changed = false;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _UnpaidSheet(rides: e.unpaidRides, onMarked: () => changed = true),
    );
    if (changed && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    final month = _month!;
    final e = _earnings;
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Outside the list, so they never scroll away.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 8, 0),
            child: Row(
              children: [
                Expanded(child: Semantics(header: true, child: Text('Earnings', style: AppText.display(28)))),
                IconButton(
                  key: const Key('earnings.prev'),
                  tooltip: 'Earlier month',
                  icon: const Icon(Icons.chevron_left, color: AppColors.ink),
                  onPressed: () => _moveMonth(-1),
                ),
                IconButton(
                  key: const Key('earnings.next'),
                  tooltip: 'Later month',
                  icon: Icon(Icons.chevron_right, color: _isCurrent(now) ? AppColors.line : AppColors.ink),
                  onPressed: _isCurrent(now) ? null : () => _moveMonth(1),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(formatMonth(month), key: const Key('earnings.month'), style: AppText.body(15, color: AppColors.muted)),
          ),
          Expanded(
            child: RefreshIndicator(
              color: AppColors.yellow,
              onRefresh: _load,
              child: SingleChildScrollView(
                key: const Key('earnings.list'),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (e == null && _error != null) ...[
                      Text(
                        _error is ApiException ? (_error as ApiException).message : 'Something went wrong loading earnings.',
                        key: const Key('earnings.error'),
                        style: AppText.body(14, color: AppColors.muted, height: 1.45),
                      ),
                      const SizedBox(height: 12),
                      PrimaryButton(label: 'Try again', height: 48, onPressed: _load),
                    ]
                    else if (e == null)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                      )
                    else
                      ..._content(e),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _content(Earnings e) {
    final plan = _plan;
    return [
      CardBox(
        key: const Key('earnings.fares'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Fares received this month · as you marked', style: AppText.body(13, color: AppColors.muted)),
            const SizedBox(height: 4),
            Text(rupees(e.total), key: const Key('earnings.total'), style: AppText.display(32, letterSpacing: 0)),
            const SizedBox(height: 10),
            _row('Received by UPI · cash', '${rupees(e.upi)} · ${rupees(e.cash)}', key: const Key('earnings.upiCash')),
            _row('Commission', rupees(e.commission), color: AppColors.green, key: const Key('earnings.commission')),
            InkWell(
              key: const Key('earnings.notPaid'),
              borderRadius: BorderRadius.circular(8),
              onTap: e.unpaidRides.isEmpty ? null : () => _openUnpaid(e),
              child: _row(
                'Not paid yet · ${e.notPaidCount} ${e.notPaidCount == 1 ? 'ride' : 'rides'}',
                rupees(e.notPaid),
                color: AppColors.orange,
                chevron: e.unpaidRides.isNotEmpty,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 20),
      Text('Regular riders', style: AppText.body(15, weight: FontWeight.w600)),
      const SizedBox(height: 8),
      if (e.regularRiders.isEmpty)
        Text('No regular riders yet. New requests show up in Requests.', style: AppText.body(14, color: AppColors.muted, height: 1.4))
      else
        CardBox(
          key: const Key('earnings.riders'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: [
              for (final (i, r) in e.regularRiders.indexed) ...[
                if (i > 0) const Hairline(),
                Padding(
                  key: Key('earnings.rider.${r.seriesId ?? r.riderId}'),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Avatar(r.initials, size: 36),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(14, weight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            Text(r.line, style: AppText.body(12, color: AppColors.muted, height: 1.35)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(rupees(r.fare), style: AppText.body(14, weight: FontWeight.w600)),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      if (plan != null && plan.renewal != null) ...[
        const SizedBox(height: 20),
        PlanCard(plan: plan, onReturn: _load),
      ],
    ];
  }

  Widget _row(String label, String value, {Color? color, Key? key, bool chevron = false}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(14, color: AppColors.muted))),
            const SizedBox(width: 12),
            Text(value, style: AppText.body(14, weight: FontWeight.w600, color: color ?? AppColors.ink)),
            if (chevron) const Icon(Icons.chevron_right, size: 18, color: AppColors.muted),
          ],
        ),
      );
}

/// The rides not paid yet, each with "Mark paid" (UPI or cash);
/// [onMarked] runs for each one marked.
class _UnpaidSheet extends StatefulWidget {
  const _UnpaidSheet({required this.rides, required this.onMarked});

  final List<UnpaidRide> rides;
  final VoidCallback onMarked;

  @override
  State<_UnpaidSheet> createState() => _UnpaidSheetState();
}

class _UnpaidSheetState extends State<_UnpaidSheet> {
  late final List<UnpaidRide> _rides = [...widget.rides];
  String? _busy;

  Future<void> _mark(UnpaidRide r) async {
    final mark = await showModalBottomSheet<PaymentMark>(
      context: context,
      backgroundColor: AppColors.cardRaised,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in const [PaymentMark.upi, PaymentMark.cash])
              ListTile(
                key: labelKey(m.label),
                title: Text(m.label, style: AppText.body(15)),
                onTap: () => Navigator.of(sheet).pop(m),
              ),
          ],
        ),
      ),
    );
    if (mark == null || !mounted) return;
    setState(() => _busy = r.rideId);
    try {
      await AppScope.of(context).api.markPayment(r.rideId, mark);
      if (!mounted) return;
      widget.onMarked();
      setState(() => _rides.remove(r));
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            key: const Key('earnings.unpaid'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Not paid yet', style: AppText.display(20)),
              const SizedBox(height: 8),
              if (_rides.isEmpty) Text('Every ride is marked paid.', style: AppText.body(14, color: AppColors.muted)),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final r in _rides)
                        Padding(
                          key: Key('earnings.unpaid.${r.rideId}'),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${r.riderName.split(' ').first} · ${rupees(r.fare)}',
                                        maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(14, weight: FontWeight.w600)),
                                    Text('${formatDate(r.date)}, ${formatTime(r.pickupTime)}', style: AppText.body(12, color: AppColors.muted)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              _busy == r.rideId
                                  ? const SizedBox(
                                      width: 72, height: 44, child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.yellow)))
                                  : SmallButton(label: 'Mark paid', onPressed: _busy == null ? () => _mark(r) : null),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
    );
  }
}
