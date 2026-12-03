import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../onboarding/onboarding_common.dart';

/// D5.3 Account paused, the top of the screen: the grey "Paused since
/// {date}" chip, "Off duty", "Your account is paused", why, the riders
/// with how many of their rides are covered and until when they are held,
/// and the warning about the hold. Shown on Today instead of the run while
/// paused, and on the renewal screen opened by "Pay and reactivate".
class PausedBanner extends StatelessWidget {
  const PausedBanner({super.key, required this.plan});

  final Plan plan;

  @override
  Widget build(BuildContext context) {
    final r = plan.renewal;
    final since = r?.pausedSince;
    final chip = r?.chip ?? (since == null ? 'Paused' : 'Paused since ${formatDayMonth(since)}');
    final month = r?.month ?? '';
    final hold = r?.holdUntil ?? plan.holdUntil;
    final passed = r?.holdPassed ?? false;
    final riders = r?.riders ?? const <PausedRider>[];
    final warning = r?.warning;
    return Column(
      key: const Key('paused.banner'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Container(
                key: const Key('paused.chip'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: AppColors.cardRaised, borderRadius: BorderRadius.circular(999)),
                child: Text(chip,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(12, weight: FontWeight.w600, color: AppColors.muted)),
              ),
            ),
            const SizedBox(width: 10),
            Text('Off duty', key: const Key('paused.offDuty'), style: AppText.body(13, weight: FontWeight.w600, color: AppColors.orange)),
          ],
        ),
        const SizedBox(height: 10),
        Semantics(header: true, child: Text('Your account is paused', style: AppText.display(28))),
        const SizedBox(height: 8),
        Text(
          "We haven't received ${month.isEmpty ? 'this month' : month}'s plan fee, so you can't take rides. "
          'Pay and tell us to get your riders back.',
          key: const Key('paused.why'),
          style: AppText.body(15, color: AppColors.muted, height: 1.45),
        ),
        const SizedBox(height: 16),
        CardBox(
          key: const Key('paused.riders'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Your riders', style: AppText.body(15, weight: FontWeight.w600)),
              if (hold != null && !passed) ...[
                const SizedBox(height: 2),
                Text('Held for you until ${formatDate(hold)}',
                    key: const Key('paused.holdUntil'), style: AppText.body(13, color: AppColors.yellow)),
              ],
              if (riders.isEmpty) ...[
                const SizedBox(height: 8),
                Text('No regular riders right now.', style: AppText.body(13, color: AppColors.muted)),
              ],
              for (final p in riders) ...[
                const SizedBox(height: 10),
                Row(
                  key: Key('paused.rider.${p.riderId}'),
                  children: [
                    Avatar(_initials(p.name), size: 36),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(14, weight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(p.coverLine,
                              style: AppText.body(13, color: p.rides > 0 && p.covered >= p.rides ? AppColors.green : AppColors.muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (warning != null) ...[
          const SizedBox(height: 12),
          NoteBox(key: const Key('paused.warning'), icon: Icons.warning_amber_rounded, color: AppColors.orange, text: warning),
        ],
      ],
    );
  }

  static String _initials(String name) {
    final parts = name.replaceAll('.', '').split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }
}
