import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'one_time_controller.dart';

/// D6.0 on Today's free stretch: "{from} – {to} · Free", the switch "Take
/// one-time rides", and when on "Requests stop at {time} so you're on time
/// for {rider} at {next pickup}." The stop time is the server's.
class OneTimeSwitch extends StatelessWidget {
  const OneTimeSwitch({super.key, required this.controller, required this.from, this.to});

  final OneTimeController controller;

  /// The free stretch: from now (or the last drop-off) …
  final DateTime from;

  /// … to when the driver must leave for the next ride; null: the rest of the day.
  final DateTime? to;

  Future<void> _flip(BuildContext context, bool on) async {
    try {
      await controller.set(on);
    } on ApiException catch (e) {
      if (context.mounted) showInfo(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.status;
        final on = controller.open;
        final stretch = to == null ? 'From ${formatClock(from)} · Free' : '${formatClock(from)} – ${formatClock(to!)} · Free';
        return CardBox(
          key: const Key('today.oneTime'),
          color: AppColors.card,
          border: Border.all(color: on ? AppColors.green : AppColors.line),
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(stretch, key: const Key('today.oneTime.stretch'), style: AppText.body(13, color: AppColors.muted)),
              const SizedBox(height: 4),
              Semantics(
                toggled: on,
                label: 'Take one-time rides',
                child: Row(
                  children: [
                    Expanded(child: Text('Take one-time rides', style: AppText.body(15, weight: FontWeight.w600))),
                    Switch(
                      key: const Key('today.oneTime.switch'),
                      value: on,
                      activeTrackColor: AppColors.green,
                      onChanged: controller.busy ? null : (v) => _flip(context, v),
                    ),
                  ],
                ),
              ),
              if (on) ...[
                const SizedBox(height: 4),
                Text(_stopLine(s), key: const Key('today.oneTime.stop'), style: AppText.body(13, color: AppColors.green, height: 1.4)),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// "Requests stop at 7:50 AM so you're on time for Priya at 8:30 AM."
String _stopLine(OneTimeStatus? s) {
  final stop = s?.requestsStopAt;
  final next = s?.nextRegular;
  if (stop == null || next == null) return 'No more regular rides today: requests come until you switch this off.';
  return "Requests stop at ${formatClock(stop)} so you're on time for ${next.rider} at ${formatClock(next.pickupAt)}.";
}
