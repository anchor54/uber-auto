import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// R3.5 Home's series card while a pause is running: a grey "Paused" chip,
/// "Back on {weekday} {date} with {driver}", End pause early (a date picker
/// for the new back-on date) and View schedule.
class PausedCard extends StatelessWidget {
  const PausedCard({
    super.key = const Key('home.paused'),
    required this.series,
    this.onEndEarly,
    this.onViewSchedule,
    this.busy = false,
    this.ending,
  });

  /// R5.4: the scheduled end ("Ends {date}", Keep my commute), if any.
  final Widget? ending;

  final Series series;
  final VoidCallback? onEndEarly;
  final VoidCallback? onViewSchedule;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final pause = series.pause;
    final driver = series.mainDriver;
    final route = series.returnTrip ? '${series.pickup.title} ⇄ ${series.drop.title}' : '${series.pickup.title} → ${series.drop.title}';
    return Container(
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
                child: Text('${daysLabel(series.weekdays)} · $route',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
              ),
              const SizedBox(width: 8),
              const StatusChip('Paused', key: Key('home.pausedChip'), background: AppColors.chip, foreground: AppColors.muted),
            ],
          ),
          if (ending != null) ...[const SizedBox(height: 12), ending!],
          const SizedBox(height: 12),
          Text(
            pause == null
                ? 'Your commute is paused'
                : 'Back on ${formatDateCompact(pause.backOn)}${driver == null ? '' : ' with ${driver.firstName}'}',
            key: const Key('home.backOn'),
            style: AppText.display(24, letterSpacing: 0),
          ),
          if (driver != null) ...[
            const SizedBox(height: 6),
            Text("${driver.firstName} keeps your days while you're paused.", style: AppText.body(13, color: AppColors.muted)),
          ],
          const SizedBox(height: 14),
          if (busy) ...[
            const LinearProgressIndicator(key: Key('home.pausedBusy'), color: AppColors.green, backgroundColor: AppColors.greenTint),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: OutlineButtonBox(
                  key: const Key('home.endPause'),
                  label: 'End pause early',
                  onPressed: busy || pause == null ? null : onEndEarly,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlineButtonBox(key: const Key('home.viewSchedule'), label: 'View schedule', onPressed: onViewSchedule),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
