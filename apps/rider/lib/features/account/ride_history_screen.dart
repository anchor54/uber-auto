import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../schedule/r3_copy.dart';

/// R5.2 Ride history: a month (this one and the 5 before), the summary
/// "{n} rides · ₹{amount} marked paid · {m} not marked", and one row per
/// ride, newest first, with its outcome, fare and paid chip. A completed
/// ride can be marked "Paid by UPI" / "Paid in cash" (or the mark changed)
/// for 7 days after it.
///
/// Keys: `history.prevMonth`, `history.month`, `history.nextMonth`,
/// `history.summary`, `history.list`, `history.empty`, per ride
/// `history.ride.{id}`, `history.outcome.{id}`, `history.paid.{id}` (the
/// chip: UPI, Cash or Not marked) and `history.markPaid.{id}` ("Mark paid",
/// or "Change" once marked); the sheet's `paid_by_upi` and `paid_in_cash`.
class RideHistoryScreen extends StatefulWidget {
  const RideHistoryScreen({super.key, this.month});

  /// The month to open on; null: this month.
  final DateTime? month;

  @override
  State<RideHistoryScreen> createState() => _RideHistoryScreenState();
}

class _RideHistoryScreenState extends State<RideHistoryScreen> {
  DateTime? _month;
  Future<HistoryMonth>? _data;
  final Set<String> _busy = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _month ??= monthOf(widget.month ?? AppScope.of(context).clock.now());
    if (_data == null) _load();
  }

  void _load() {
    _data = AppScope.of(context).api.history(_month);
  }

  void _reload() {
    if (!mounted) return;
    setState(_load);
  }

  void _goMonth(int by) {
    setState(() {
      _month = monthOf(_month!, by);
      _load();
    });
  }

  Future<void> _markPaid(HistoryRide r) async {
    final mark = await showModalBottomSheet<PaymentMethod>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          key: const Key('markPaidSheet'),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text('How did you pay?', style: AppText.display(22, letterSpacing: 0))),
              const SizedBox(height: 6),
              Text(
                '${formatDateCompact(r.date)} · ${formatTime(r.pickupTime)} · ₹${r.fare}',
                style: AppText.body(14, color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              PrimaryButton(label: 'Paid by UPI', height: 48, onPressed: () => Navigator.of(context).pop(PaymentMethod.upi)),
              const SizedBox(height: 8),
              OutlineButtonBox(label: 'Paid in cash', height: 48, onPressed: () => Navigator.of(context).pop(PaymentMethod.cash)),
            ],
          ),
        ),
      ),
    );
    if (mark == null || !mounted || !_busy.add(r.id)) return;
    setState(() {});
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AppScope.of(context).api.markPaid(r.id, mark);
      toast(messenger, mark == PaymentMethod.upi ? 'Marked paid by UPI.' : 'Marked paid in cash.');
    } on ApiException catch (e) {
      toast(messenger, errorText(e));
    } finally {
      _busy.remove(r.id);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final thisMonth = monthOf(AppScope.of(context).clock.now());
    final firstMonth = monthOf(thisMonth, -5);
    final month = _month!;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The header stays put; the rides below scroll.
            const FlowHeader(),
            const ScreenTitle('Ride history', padding: EdgeInsets.fromLTRB(20, 0, 20, 4)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: MonthSwitcher(
                keyPrefix: 'history',
                month: month,
                onPrevious: firstMonth.isBefore(month) ? () => _goMonth(-1) : null,
                onNext: month.isBefore(thisMonth) ? () => _goMonth(1) : null,
              ),
            ),
            Expanded(
              child: FutureBuilder<HistoryMonth>(
                future: _data,
                builder: (context, snap) {
                  if (snap.hasError) return _error(snap.error);
                  if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.green));
                  return _content(snap.data!);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _error(Object? e) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const Key('history.error'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(errorText(e ?? ''), textAlign: TextAlign.center, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
              const SizedBox(height: 16),
              PrimaryButton(key: const Key('history.retry'), label: 'Try again', onPressed: _reload),
            ],
          ),
        ),
      );

  Widget _content(HistoryMonth h) {
    // Not lazy: every row of the month is built (a month has at most ~60).
    return SingleChildScrollView(
      key: const Key('history.list'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        CardBox(
          child: Text(h.summary.summaryLine, key: const Key('history.summary'), style: AppText.body(14, weight: FontWeight.w600)),
        ),
        const SizedBox(height: 12),
        if (h.rides.isEmpty)
          Padding(
            key: const Key('history.empty'),
            padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
            child: Text('No rides in ${formatMonth(h.month)}.',
                textAlign: TextAlign.center, style: AppText.body(14, color: AppColors.muted)),
          ),
        for (final r in h.rides) ...[_row(r), const SizedBox(height: 10)],
        if (h.rides.any((r) => r.outcome == HistoryOutcome.completed))
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text(
              'You can mark a ride paid, or change the mark, for 7 days after it.',
              style: AppText.body(12, color: AppColors.muted, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(HistoryRide r) {
    final paid = r.paidLabel;
    final notMarked = paid != null && r.paidMark == null;
    final busy = _busy.contains(r.id);
    return CardBox(
      key: Key('history.ride.${r.id}'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${formatDateCompact(r.date)} · ${formatTime(r.pickupTime)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.body(14, weight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Text('₹${r.fare}', style: AppText.body(14, weight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 4),
          Text('${r.from} → ${r.to}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(13, color: AppColors.ink)),
          const SizedBox(height: 2),
          Row(
            children: [
              if (r.driverName != null)
                Flexible(
                  child: Text('${r.driverName} · ', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(13, color: AppColors.muted)),
                ),
              Text(r.outcome.label, key: Key('history.outcome.${r.id}'), style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
            ],
          ),
          if (paid != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                StatusChip(
                  paid,
                  key: Key('history.paid.${r.id}'),
                  background: notMarked ? AppColors.orangeTint : AppColors.greenTint,
                  foreground: notMarked ? AppColors.orangeText : AppColors.green,
                ),
                const Spacer(),
                if (busy)
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green))
                else if (r.canMarkPaid)
                  LinkButton(
                    key: Key('history.markPaid.${r.id}'),
                    label: notMarked ? 'Mark paid' : 'Change',
                    height: 36,
                    size: 13,
                    onPressed: () => _markPaid(r),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
