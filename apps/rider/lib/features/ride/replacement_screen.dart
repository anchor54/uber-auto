import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// R4.2 Replacement found: shown only once a cover driver is actually
/// picked, one screen per ride. "{regular} is off on {day}. {cover} will
/// drive you.", "Same time, same vehicle type. {regular} is back on {next
/// date}.", the cover's card (initials, name, vehicle and plate, rating, the
/// ride's time), "Same fare, paid to {cover}.", then Okay (back) and "Skip
/// that ride instead" (skips this ride; the 1-hour cutoff applies).
///
/// Also the "Details" of R4.1 (still finding) and R4.3 (no driver found).
class ReplacementScreen extends StatefulWidget {
  const ReplacementScreen({super.key, required this.ride});

  final Ride ride;

  @override
  State<ReplacementScreen> createState() => _ReplacementScreenState();
}

class _ReplacementScreenState extends State<ReplacementScreen> {
  bool _busy = false;

  Future<void> _skip() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).api.skipRides([widget.ride.id]);
      if (!mounted) return;
      showInfo(context, 'Skipped. There is nothing to pay for that ride.');
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showInfo(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.ride;
    final now = AppScope.of(context).clock.now();
    final today = dateOnly(now);
    final regular = r.regularFirstName;
    final day = weekdayLong(r.date.weekday);
    final cover = r.driver;
    final back = r.regularDriverNextDate;
    final time = formatTime(r.pickupAt.hour * 60 + r.pickupAt.minute);

    final String title;
    final List<String> lines;
    if (r.phase == RidePhase.findingDriver) {
      title = 'Finding another driver';
      lines = [
        if (r.reasonLine != null) '${r.reasonLine}.',
        "We're finding you another driver. We'll tell you as soon as someone is confirmed.",
      ];
    } else if (r.phase == RidePhase.noDriver) {
      title = 'No driver found';
      lines = ["We couldn't find a driver for ${weekdayShort(r.date.weekday)} $time. Please make your own way. Nothing is owed."];
    } else {
      final why = r.needsDriverReason == 'leave' ? '$regular is off on $day.' : "$regular can't make this ride.";
      title = '$why ${cover?.firstName ?? 'Another driver'} will drive you.';
      lines = ['Same time, same vehicle type.${back == null ? '' : ' $regular is back on ${formatDateCompact(back)}.'}'];
    }
    final canSkip = r.canSkip(now);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            FlowHeader(label: '${relativeDay(r.date, today)} · ${formatDayMonth(r.date)}'),
            Expanded(
              child: ListView(
                key: const Key('replacement.list'),
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                children: [
                  Semantics(header: true, child: Text(title, key: const Key('replacement.title'), style: AppText.display(26))),
                  for (final l in lines) ...[
                    const SizedBox(height: 8),
                    Text(l, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
                  ],
                  if (cover != null && r.phase != RidePhase.findingDriver && r.phase != RidePhase.noDriver) ...[
                    const SizedBox(height: 16),
                    CardBox(
                      key: const Key('replacement.driver'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Avatar(cover.initials, size: 48),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(cover.name, style: AppText.body(16, weight: FontWeight.w600)),
                                    const SizedBox(height: 2),
                                    Text([if (cover.car.isNotEmpty) cover.car, if (cover.plate.isNotEmpty) cover.plate].join(' · '),
                                        style: AppText.body(13, color: AppColors.muted)),
                                    const SizedBox(height: 2),
                                    Text('${cover.rating.toStringAsFixed(1)} rating', style: AppText.body(13, color: AppColors.muted)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const Hairline(),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(r.direction == RideDirection.outbound ? 'Morning' : 'Return',
                                    style: AppText.body(14, color: AppColors.muted)),
                              ),
                              Text(time, style: AppText.body(14, weight: FontWeight.w600)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text('Same fare, paid to ${cover.firstName}.', style: AppText.body(14, height: 1.4)),
                  ],
                ],
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(label: 'Okay', onPressed: _busy ? null : () => Navigator.of(context).pop()),
                if (canSkip && r.phase != RidePhase.noDriver) ...[
                  const SizedBox(height: 8),
                  OutlineButtonBox(
                    label: r.phase == RidePhase.findingDriver ? 'Skip this ride' : 'Skip that ride instead',
                    height: 48,
                    onPressed: _busy ? null : _skip,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
