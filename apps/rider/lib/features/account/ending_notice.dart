import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../schedule/r3_copy.dart';

/// "Your last ride is Fri 27 Nov, 18:30." for a series whose end is scheduled.
String lastRideLine(Series s) {
  final last = s.lastRide;
  if (last != null) return 'Your last ride is ${last.label}.';
  final endsOn = s.endsOn;
  return endsOn == null ? 'Your commute is ending.' : 'Your last ride is on ${formatDateCompact(endsOn)}.';
}

/// The colours of an R5.1 status chip: orange for "Ends …" and "No driver
/// yet", grey for paused and ended, green for active.
(Color, Color) chipColors(String chip) {
  if (chip.startsWith('Ends') || chip.startsWith('No driver')) return (AppColors.orangeTint, AppColors.orangeText);
  if (chip.startsWith('Active')) return (AppColors.greenTint, AppColors.green);
  if (chip.startsWith('Finding')) return (AppColors.chip, AppColors.ink);
  return (AppColors.chip, AppColors.muted);
}

/// R5.4 on Home's series card: the orange "Ends {date}" chip, "Your last
/// ride is {day} {date}, {time}." and Keep my commute.
///
/// Keys: `{keyPrefix}.endsChip`, `{keyPrefix}.lastRideLine`, `{keyPrefix}.keep`.
class EndingNotice extends StatelessWidget {
  const EndingNotice({super.key, required this.series, this.onKeep, this.busy = false, this.keyPrefix = 'home'});

  final Series series;
  final VoidCallback? onKeep;
  final bool busy;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppColors.orangeTint, borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StatusChip(
            seriesChipLabel(series),
            key: Key('$keyPrefix.endsChip'),
            background: AppColors.surface,
            foreground: AppColors.orangeText,
          ),
          const SizedBox(height: 8),
          Text(
            lastRideLine(series),
            key: Key('$keyPrefix.lastRideLine'),
            style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orangeText, height: 1.4),
          ),
          if (onKeep != null) ...[
            const SizedBox(height: 10),
            OutlineButtonBox(key: Key('$keyPrefix.keep'), label: 'Keep my commute', onPressed: busy ? null : onKeep),
          ],
        ],
      ),
    );
  }
}

/// "Keep my commute": series.keep, then a toast saying what happened.
/// True when the end was undone.
Future<bool> keepCommute(BuildContext context, Series s) async {
  final api = AppScope.of(context).api;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await api.keepSeries(s.id);
    final who = r.series.mainDriver?.firstName ?? s.mainDriver?.firstName;
    final offered = r.ridesOffered.length;
    toast(
      messenger,
      offered > 0
          ? "You're keeping your commute. We're finding a driver for $offered ${offered == 1 ? 'ride' : 'rides'}."
          : "You're keeping your commute.${who == null ? '' : ' $who has been told.'}",
    );
    return true;
  } on ApiException catch (e) {
    toast(messenger, errorText(e));
    return false;
  }
}
