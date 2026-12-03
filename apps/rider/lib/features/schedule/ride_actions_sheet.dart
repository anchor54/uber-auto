import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'r3_copy.dart';

/// R3.2's day sheet: the date, one row per ride with its time, driver and
/// state, and per ride Skip or Undo skip and Change time, greyed with "Too
/// close to pickup" after the 1-hour cutoff. Past dates show the outcome and
/// the paid mark only.
///
/// Skip and Undo skip run here. [show] completes with true when something
/// changed, with the [ScheduleRide] whose time the rider wants to change
/// (the caller opens Change a time), or null.
///
/// Keys per ride, {leg} = outbound | return: `dayRide.{leg}` (the row),
/// `dayRide.{leg}.skip`, `dayRide.{leg}.undo`, `dayRide.{leg}.change`; the
/// buttons also carry their label keys (skip, undo_skip, change_time). The
/// undo warning's buttons: `unskip.confirm` ("Undo anyway"), `unskip.keep`.
class RideActionsSheet extends StatefulWidget {
  const RideActionsSheet({super.key, required this.series, required this.day});

  final Series series;
  final ScheduleDay day;

  static Future<Object?> show(BuildContext context, {required Series series, required ScheduleDay day}) =>
      showModalBottomSheet<Object>(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.surface,
        showDragHandle: true,
        builder: (_) => RideActionsSheet(series: series, day: day),
      );

  @override
  State<RideActionsSheet> createState() => _RideActionsSheetState();
}

String legKey(RideDirection d) => d == RideDirection.outbound ? 'outbound' : 'return';

class _RideActionsSheetState extends State<RideActionsSheet> {
  /// The ride with a call under way.
  ScheduleRide? _busy;

  Series get _series => widget.series;

  Future<void> _skip(ScheduleRide r) async {
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = r);
    try {
      if (r.id != null) {
        await api.skipRides([r.id!]);
      } else {
        await api.skipDate(_series.id, widget.day.date, {r.direction});
      }
      navigator.pop(true);
      toast(messenger, skippedToast(r.driver));
    } on ApiException catch (e) {
      navigator.pop(true);
      toast(messenger, e.code == 'too_close_to_pickup' ? tooCloseText : errorText(e));
    }
  }

  Future<void> _undo(ScheduleRide r) async {
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = r);
    try {
      final preview = await api.unskipPreview(r.id!);
      var confirm = false;
      if (preview.needsConfirmation) {
        if (!mounted) return;
        final name = driverFirst(preview.driver);
        final yes = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            key: const Key('unskip.warning'),
            content: Text(
              "$name can't make ${formatTime(r.pickupTime)} on ${formatDateCompact(r.date)} any more. "
              "We'll find another driver for that ride. $name stays your driver on other days.",
            ),
            actions: [
              TextButton(key: const Key('unskip.keep'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep skipped')),
              TextButton(key: const Key('unskip.confirm'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Undo anyway')),
            ],
          ),
        );
        if (yes != true) {
          if (mounted) setState(() => _busy = null);
          return;
        }
        confirm = true;
      }
      final ride = await api.unskip(r.id!, confirmDriverChange: confirm);
      navigator.pop(true);
      toast(
        messenger,
        ride.driver != null
            ? 'Back on. ${ride.driver!.firstName} has been told.'
            : "Back on. We're finding a driver for ${formatDateCompact(r.date)} at ${formatTime(r.pickupTime)}.",
      );
    } on ApiException catch (e) {
      navigator.pop(true);
      toast(messenger, e.code == 'too_close_to_pickup' ? tooCloseText : errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = AppScope.of(context).clock.now();
    final today = dateOnly(now);
    final past = widget.day.date.isBefore(today);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          key: const Key('dayRide.sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(formatDateCompact(widget.day.date), key: const Key('dayRide.date'), style: AppText.display(22, letterSpacing: 0)),
            if (widget.day.paused) ...[
              const SizedBox(height: 4),
              Text('Paused', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
            ],
            const SizedBox(height: 12),
            for (final r in widget.day.rides) ...[
              _row(r, now, past),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(ScheduleRide r, DateTime now, bool past) {
    final leg = legKey(r.direction);
    final finished = past ||
        r.status == RideStatus.completed ||
        r.status == RideStatus.riderNoShow ||
        r.status == RideStatus.failed ||
        r.status == RideStatus.cancelled ||
        r.status == RideStatus.onTheWay;
    final busy = _busy != null;
    final open = r.beforeCutoff(now);
    final from = r.direction == RideDirection.outbound ? _series.pickup : _series.drop;
    final to = r.direction == RideDirection.outbound ? _series.drop : _series.pickup;
    final pausedSkip = r.isSkipped && r.skipReason == SkipReason.pause;
    final state = pausedSkip ? 'Paused' : r.label;
    final orange = r.isSkipped || r.status == RideStatus.needsDriver || r.status == RideStatus.failed || r.status == RideStatus.riderNoShow;

    final actions = <Widget>[];
    if (!finished && !pausedSkip) {
      if (r.riderSkipped && r.id != null) {
        actions.add(_action(Key('dayRide.$leg.undo'), 'Undo skip', open && !busy ? () => _undo(r) : null));
      } else if (r.isOpen) {
        actions.add(_action(Key('dayRide.$leg.skip'), 'Skip', open && !busy ? () => _skip(r) : null));
        actions.add(_action(Key('dayRide.$leg.change'), 'Change time',
            open && !busy ? () => Navigator.of(context).pop(r) : null));
      }
    }

    return Container(
      key: Key('dayRide.$leg'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.inputFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${r.legLabel} · ${formatTime(r.pickupTime)}', style: AppText.body(16, weight: FontWeight.w600)),
              ),
              StatusChip(
                state,
                background: orange ? AppColors.orangeTint : (r.isSkipped ? AppColors.chip : AppColors.greenTint),
                foreground: orange ? AppColors.orangeText : (r.isSkipped ? AppColors.muted : AppColors.green),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('${from.title} → ${to.title}', style: AppText.body(13, color: AppColors.muted)),
          const SizedBox(height: 2),
          Text(
            r.driver == null ? 'No driver yet' : '${r.driver!.name}${r.driver!.plate.isEmpty ? '' : ' · ${r.driver!.plate}'}',
            style: AppText.body(13, color: AppColors.muted),
          ),
          if (finished && r.status == RideStatus.completed) ...[
            const SizedBox(height: 6),
            Text(_paidLine(r), key: Key('dayRide.$leg.paid'), style: AppText.body(13, weight: FontWeight.w600)),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (_busy == r) ...[
              const LinearProgressIndicator(color: AppColors.green, backgroundColor: AppColors.greenTint),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: actions[i]),
                ],
              ],
            ),
            if (!open) ...[
              const SizedBox(height: 6),
              Text(tooCloseText, key: Key('dayRide.$leg.tooClose'), style: AppText.body(13, color: AppColors.muted)),
            ],
          ],
        ],
      ),
    );
  }

  String _paidLine(ScheduleRide r) => switch (r.paidMark) {
        'upi' => 'Paid by UPI · ₹${r.fare}',
        'cash' => 'Paid in cash · ₹${r.fare}',
        'not_paid' => 'Not paid · ₹${r.fare}',
        _ => 'Not marked as paid · ₹${r.fare}',
      };

  /// An outline button, greyed when [onPressed] is null.
  Widget _action(Key key, String label, VoidCallback? onPressed) => Opacity(
        key: key,
        opacity: onPressed == null ? 0.45 : 1,
        child: OutlineButtonBox(label: label, onPressed: onPressed),
      );
}
