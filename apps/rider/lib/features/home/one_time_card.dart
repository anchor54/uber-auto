import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// R6.7 Home's card for a one-time ride: "One-time ride · {day} {date}
/// {time}", "{from} → {to} · {type}", and its state: "Finding a driver",
/// "{driver} will pick you up" with vehicle and plate, "{driver} is on the
/// way" (Track ride), or "No driver found" with Try again. Cancel (while the
/// server allows it: until 1 hour before a later pickup) and Details.
class OneTimeRideCard extends StatelessWidget {
  const OneTimeRideCard({
    super.key,
    required this.ride,
    this.busy = false,
    this.onCancel,
    this.onDetails,
    this.onTrack,
    this.onTryAgain,
    this.onPayRate,
  });

  final Ride ride;

  /// A call for this ride is under way: buttons wait.
  final bool busy;
  final VoidCallback? onCancel;
  final VoidCallback? onDetails;
  final VoidCallback? onTrack;
  final VoidCallback? onTryAgain;
  final VoidCallback? onPayRate;

  (String, Color, Color) get _chip {
    const green = (AppColors.greenTint, AppColors.green);
    const orange = (AppColors.orangeTint, AppColors.orangeText);
    const grey = (AppColors.chip, AppColors.muted);
    final first = ride.driverFirstName;
    return switch (ride.phase) {
      RidePhase.findingDriver => ('Finding a driver', grey.$1, grey.$2),
      RidePhase.confirmed => ('$first will pick you up', green.$1, green.$2),
      RidePhase.onTheWay => ('$first is on the way', green.$1, green.$2),
      RidePhase.arrived => ('$first has arrived', green.$1, green.$2),
      RidePhase.inRide => ('In the ride', green.$1, green.$2),
      RidePhase.completed => ('Completed', grey.$1, grey.$2),
      RidePhase.noShow => ('Missed', orange.$1, orange.$2),
      RidePhase.noDriver => ('No driver found', orange.$1, orange.$2),
      RidePhase.skipped || RidePhase.cancelled => ('Cancelled', grey.$1, grey.$2),
    };
  }

  @override
  Widget build(BuildContext context) {
    final r = ride;
    final at = formatTime(r.pickupAt.hour * 60 + r.pickupAt.minute);
    final (chip, chipBg, chipFg) = _chip;
    final d = r.driver;
    final phase = r.phase;
    final waiting = phase == RidePhase.findingDriver || phase == RidePhase.confirmed;
    return Container(
      key: Key('home.oneTime.${r.id}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [BoxShadow(color: Color(0x0F12161A), blurRadius: 2, offset: Offset(0, 1))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'One-time ride · ${formatDateCompact(r.pickupAt)}, $at',
            key: const Key('home.oneTime.when'),
            style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted),
          ),
          const SizedBox(height: 8),
          StatusChip(chip, key: const Key('home.oneTime.state'), background: chipBg, foreground: chipFg),
          const SizedBox(height: 10),
          Text(
            '${r.pickup.title} → ${r.drop.title} · ${r.rideType.label}',
            key: const Key('home.oneTime.route'),
            style: AppText.body(15, weight: FontWeight.w600),
          ),
          if (d != null && !phase.isOver) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Avatar(d.initials, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(d.name, style: AppText.body(14, weight: FontWeight.w600)),
                      Text('${d.car} · ${d.plate}', key: const Key('home.oneTime.vehicle'), style: AppText.body(13, color: AppColors.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ],
          if (r.noDriverFound) ...[
            const SizedBox(height: 10),
            Text(
              "We couldn't find a ${r.rideType.noun} driver for ${weekdayShort(r.pickupAt.weekday)} $at. Nothing was booked.",
              style: AppText.body(13, color: AppColors.ink, height: 1.45),
            ),
          ],
          const SizedBox(height: 14),
          if (busy) ...[
            const LinearProgressIndicator(color: AppColors.green, backgroundColor: AppColors.greenTint),
            const SizedBox(height: 10),
          ],
          if (r.noDriverFound)
            PrimaryButton(label: 'Try again', height: 48, loading: busy, onPressed: onTryAgain)
          else if (phase.isLive)
            PrimaryButton(label: 'Track ride', height: 48, onPressed: onTrack)
          else if (phase == RidePhase.completed && onPayRate != null)
            PrimaryButton(label: 'Pay and rate', height: 48, onPressed: onPayRate)
          else if (waiting)
            Row(
              children: [
                Expanded(child: OutlineButtonBox(label: 'Cancel', onPressed: busy || !r.canCancel ? null : onCancel)),
                const SizedBox(width: 10),
                Expanded(child: OutlineButtonBox(label: 'Details', onPressed: onDetails)),
              ],
            ),
          if (waiting && r.bookedForLater && r.canCancel && r.cancelUntil != null) ...[
            const SizedBox(height: 8),
            Text('Free to cancel until ${formatDateCompact(r.cancelUntil!)}, ${formatTime(r.cancelUntil!.hour * 60 + r.cancelUntil!.minute)}',
                style: AppText.body(12, color: AppColors.muted)),
          ],
        ],
      ),
    );
  }
}
