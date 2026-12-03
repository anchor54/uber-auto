import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// R2.1 Home's next-ride card for one series: "{Today / Tomorrow / weekday}
/// · {date}", the state chip, the pickup time large with "{pickup} →
/// {drop-off}", the driver line, and Track ride (from 60 minutes before
/// pickup) or Skip (until 1 hour before pickup).
///
/// [ride] is the series' entry in rides.next; null (no ride generated yet)
/// falls back to the series' next slot, shown as "Driver confirmed".
class NextRideCard extends StatelessWidget {
  const NextRideCard({
    super.key = const Key('home.nextRide'),
    required this.series,
    required this.ride,
    required this.now,
    this.etaMinutes,
    this.onTrack,
    this.onSkip,
    this.onPayRate,
    this.pauseStarts,
  });

  /// R3.5: a pause is scheduled from this date ("Pause starts {date}").
  final DateTime? pauseStarts;

  final Series series;
  final Ride? ride;
  final DateTime now;

  /// "{n} min away" on the on-the-way chip, from ride.live.
  final int? etaMinutes;
  final VoidCallback? onTrack;
  final VoidCallback? onSkip;

  /// Completed and not yet marked: open R2.4.
  final VoidCallback? onPayRate;

  /// The next pickup from the series' slots: (day, minutes, direction).
  (DateTime, int, RideDirection)? _fromSlots() {
    final today = dateOnly(now);
    var day = series.startDate.isAfter(today) ? series.startDate : today;
    for (var i = 0; i < 15; i++) {
      final legs = [for (final x in series.slots) if (x.weekday == day.weekday && x.active) x]
        ..sort((a, b) => a.pickupTime.compareTo(b.pickupTime));
      for (final x in legs) {
        final at = DateTime(day.year, day.month, day.day, x.pickupTime ~/ 60, x.pickupTime % 60);
        if (at.isAfter(now)) return (day, x.pickupTime, x.direction);
      }
      day = DateTime(day.year, day.month, day.day + 1);
    }
    return null;
  }

  /// The chip's text and colours for the ride's state.
  (String, Color, Color) _chip(Ride? r) {
    const green = (AppColors.greenTint, AppColors.green);
    const orange = (AppColors.orangeTint, AppColors.orangeText);
    const grey = (AppColors.chip, AppColors.muted);
    if (series.status == SeriesStatus.paused) return ('Paused', grey.$1, grey.$2);
    if (r == null) return ('Driver confirmed', green.$1, green.$2);
    final (bg, fg) = switch (r.phase) {
      RidePhase.findingDriver || RidePhase.noDriver || RidePhase.noShow => orange,
      RidePhase.skipped || RidePhase.cancelled => grey,
      _ => green,
    };
    return (r.chipLabel, bg, fg);
  }

  /// "Mon: Ravi · sedan KA 01 AB 1234 · 8:40 AM" (or "Mon: no driver yet").
  Widget _slotLine(int day) {
    final slot = series.slotFor(day, RideDirection.outbound);
    final d = slot?.driver;
    final text = d == null
        ? (slot?.findingDriver ?? false ? 'finding a driver' : 'no driver yet')
        : '${d.firstName} · ${series.rideType.noun} ${d.plate}';
    return Padding(
      key: Key('home.slot.${dayCode(day)}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text.rich(
        TextSpan(
          style: AppText.body(12, color: AppColors.muted),
          children: [
            TextSpan(text: '${weekdayShort(day)}: ', style: AppText.body(12, weight: FontWeight.w600, color: AppColors.ink)),
            TextSpan(text: '$text · ${formatTime(slot?.pickupTime ?? 0)}'),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = ride;
    final today = dateOnly(now);
    final slot = r == null ? _fromSlots() : null;
    final day = r?.date ?? slot?.$1;
    final minutes = r == null ? slot?.$2 : r.pickupAt.hour * 60 + r.pickupAt.minute;
    final outbound = (r?.direction ?? slot?.$3 ?? RideDirection.outbound) == RideDirection.outbound;
    final from = r?.pickup ?? (outbound ? series.pickup : series.drop);
    final to = r?.drop ?? (outbound ? series.drop : series.pickup);
    final (chip, chipBg, chipFg) = _chip(r);

    // The ride's driver, else the series' (the first slot with one).
    final driver = r == null
        ? series.slots.map((x) => x.driver).whereType<Driver>().firstOrNull
        : r.driver;
    final days = driver == null ? <int>{} : {for (final x in series.slots) if (x.driver?.id == driver.id) x.weekday};

    final track = r != null && r.canTrack(now) && onTrack != null;
    final payRate = r != null && r.phase == RidePhase.completed && onPayRate != null;
    final skip = !track && !payRate && onSkip != null && (r == null ? series.status == SeriesStatus.active : r.canSkip(now));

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
                child: Text(
                  day == null ? 'No rides in the next two weeks' : '${relativeDay(day, today)} · ${formatDayMonth(day)}',
                  key: const Key('home.nextDate'),
                  style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: StatusChip(chip, key: const Key('home.state'), background: chipBg, foreground: chipFg),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(minutes == null ? '–' : formatTime(minutes), key: const Key('home.nextTime'), style: AppText.display(36, letterSpacing: -1)),
          const SizedBox(height: 2),
          Text(
            '${from.title} → ${to.title}',
            key: const Key('home.nextRoute'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.body(15, weight: FontWeight.w600),
          ),
          if (r != null && r.phase == RidePhase.onTheWay && etaMinutes != null) ...[
            const SizedBox(height: 4),
            Text('$etaMinutes min away', key: const Key('home.eta'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.green)),
          ],
          if (driver != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Avatar(driver.initials, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${driver.name} · ${(r?.rideType ?? series.rideType).label}',
                          key: const Key('home.driver'), style: AppText.body(14, weight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        [driver.car, driver.plate, if (days.isNotEmpty) 'your driver ${daysLabel(days)}'].join(' · '),
                        style: AppText.body(13, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          // R1.6: each weekday's driver, one line per day.
          for (final d in (series.weekdays.toList()..sort())) _slotLine(d),
          // R3.3: weekdays a slot offer is finding a new regular driver for.
          for (final x in series.findingSlots)
            Padding(
              key: Key('home.findingSlot.${dayCode(x.weekday)}${x.direction == RideDirection.outbound ? '' : '.return'}'),
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                "We're finding a driver for ${weekdayLong(x.weekday)}s${x.direction == RideDirection.outbound ? '' : ' (return)'} at ${formatTime(x.pickupTime)}.",
                style: AppText.body(13, weight: FontWeight.w600, color: AppColors.orangeText),
              ),
            ),
          if (pauseStarts != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Pause starts ${formatDateCompact(pauseStarts!)}',
                  key: const Key('home.pauseStarts'), style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
            ),
          if (track || skip || payRate) const SizedBox(height: 14),
          if (track)
            PrimaryButton(key: const Key('home.track'), label: 'Track ride', height: 48, onPressed: onTrack)
          else if (payRate)
            PrimaryButton(key: const Key('home.payRate'), label: 'Pay and rate', height: 48, onPressed: onPayRate)
          else if (skip)
            OutlineButtonBox(key: const Key('home.skip'), label: 'Skip', onPressed: onSkip),
        ],
      ),
    );
  }
}
