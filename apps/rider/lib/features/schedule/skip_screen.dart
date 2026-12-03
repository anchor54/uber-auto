import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/api_json.dart' show monthKey;
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'pause_screen.dart';
import 'r3_copy.dart';

/// R3.1 Skip a ride: pick a day (Today, Tomorrow or a date that has rides),
/// tick the morning and/or return ride, "Skip {n} ride(s) on {day} {date}".
/// Rides past the 1-hour cutoff are greyed with "Too close to pickup".
/// Success goes back with the toast "Skipped. {driver} has been told."
///
/// Keys: `skip.today`, `skip.tomorrow`, `skip.pickDate` (the day chips; the
/// calendar's days are `date.YYYY-MM-DD`), `skip.ride.outbound` /
/// `skip.ride.return` (the tick rows), `skip.confirm` (the button),
/// `skip.pause` ("Away for longer? Pause instead").
class SkipScreen extends StatefulWidget {
  const SkipScreen({super.key, required this.series, this.date});

  final Series series;

  /// The day to start on (default today).
  final DateTime? date;

  @override
  State<SkipScreen> createState() => _SkipScreenState();
}

class _SkipScreenState extends State<SkipScreen> {
  DateTime? _date;
  final Map<String, Future<ScheduleMonth>> _months = {};
  final Set<RideDirection> _ticked = {};
  bool _busy = false;
  String? _error;

  Series get _series => widget.series;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _date ??= dateOnly(widget.date ?? AppScope.of(context).clock.now());
  }

  DateTime get _today => dateOnly(AppScope.of(context).clock.now());

  Future<ScheduleMonth> _month(DateTime d, {bool fresh = false}) {
    final k = monthKey(d);
    if (fresh) _months.remove(k);
    return _months[k] ??= AppScope.of(context).api.schedule(_series.id, monthOf(d));
  }

  void _choose(DateTime d) => setState(() {
        _date = dateOnly(d);
        _ticked.clear();
        _error = null;
      });

  /// Whether the series has a ride on [d] (by its weekdays).
  bool _rideDay(DateTime d) =>
      !d.isBefore(_series.startDate) && _series.slots.any((s) => s.active && s.weekday == d.weekday);

  Future<void> _pickDate() async {
    final today = _today;
    final picked = await showCalendarPicker(
      context,
      title: 'Pick a date',
      first: today,
      last: addDays(monthOf(today, 3), -1),
      initial: _date,
      selectable: _rideDay,
    );
    if (picked != null && mounted) _choose(picked);
  }

  Future<void> _submit(List<ScheduleRide> rides) async {
    final chosen = [for (final r in rides) if (_ticked.contains(r.direction)) r];
    if (chosen.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      if (chosen.every((r) => r.id != null)) {
        await api.skipRides([for (final r in chosen) r.id!]);
      } else {
        await api.skipDate(_series.id, _date!, {for (final r in chosen) r.direction});
      }
      navigator.pop(true);
      toast(messenger, skippedToast(chosen.first.driver ?? _series.mainDriver));
    } on ApiException catch (e) {
      if (!mounted) return;
      // The server's clock decided: show why and read the day again.
      setState(() {
        _busy = false;
        _ticked.clear();
        _error = e.code == 'too_close_to_pickup' ? tooCloseText : errorText(e);
        _month(_date!, fresh: true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final date = _date!;
    final driver = driverFirst(_series.mainDriver);
    return Scaffold(
      body: SafeArea(
        child: FutureBuilder<ScheduleMonth>(
          future: _month(date),
          builder: (context, snap) {
            final rides = snap.data?.day(date)?.rides ?? const <ScheduleRide>[];
            final n = rides.where((r) => _ticked.contains(r.direction)).length;
            final label = n == 0
                ? 'Skip rides on ${formatDateCompact(date)}'
                : 'Skip $n ride${n == 1 ? '' : 's'} on ${formatDateCompact(date)}';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const FlowHeader(),
                ScreenTitle('Skip a ride', subtitle: '$driver will be told straight away so he can plan his day.'),
                Expanded(
                  child: ListView(
                    key: const Key('skip.list'),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      _sectionLabel('Day'),
                      _dayChips(date),
                      const SizedBox(height: 18),
                      _sectionLabel('Which rides'),
                      if (snap.hasError)
                        Text(errorText(snap.error!), style: AppText.body(14, color: AppColors.red))
                      else if (!snap.hasData)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator(color: AppColors.green)),
                        )
                      else if (rides.isEmpty)
                        CardBox(
                          key: const Key('skip.noRides'),
                          child: Text('No rides on ${formatDateCompact(date)}.', style: AppText.body(14, color: AppColors.muted)),
                        )
                      else
                        for (final r in rides) ...[_rideRow(r), const SizedBox(height: 8)],
                      if (_error != null) ...[
                        const SizedBox(height: 4),
                        Text(_error!, key: const Key('skip.error'), style: AppText.body(14, color: AppColors.red, weight: FontWeight.w600)),
                      ],
                      const SizedBox(height: 14),
                      CardBox(
                        color: AppColors.greenTint,
                        child: Text(
                          'You can skip until 1 hour before pickup. Skipped rides cost nothing.',
                          style: AppText.body(14, color: AppColors.greenDark, height: 1.4),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: LinkButton(
                          key: const Key('skip.pause'),
                          label: 'Away for longer? Pause instead',
                          onPressed: () => Navigator.of(context)
                              .pushReplacement(MaterialPageRoute<bool>(builder: (_) => PauseScreen(series: _series))),
                        ),
                      ),
                    ],
                  ),
                ),
                BottomActions(
                  children: [
                    PrimaryButton(
                      key: const Key('skip.confirm'),
                      label: label,
                      loading: _busy,
                      onPressed: n == 0 ? null : () => _submit(rides),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(text, style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
      );

  Widget _dayChips(DateTime date) {
    final today = _today;
    final tomorrow = addDays(today, 1);
    final other = !sameDay(date, today) && !sameDay(date, tomorrow);
    Widget chip(String key, String text, bool selected, VoidCallback onTap) => Semantics(
          button: true,
          selected: selected,
          label: text,
          excludeSemantics: true,
          child: Material(
            color: selected ? AppColors.ink : AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
              side: BorderSide(color: selected ? AppColors.ink : AppColors.line),
            ),
            child: InkWell(
              key: Key(key),
              borderRadius: BorderRadius.circular(999),
              onTap: onTap,
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                child: Text(text, style: AppText.body(14, weight: FontWeight.w600, color: selected ? Colors.white : AppColors.ink)),
              ),
            ),
          ),
        );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        chip('skip.today', 'Today ${formatDayMonth(today)}', sameDay(date, today), () => _choose(today)),
        chip('skip.tomorrow', 'Tomorrow ${formatDayMonth(tomorrow)}', sameDay(date, tomorrow), () => _choose(tomorrow)),
        chip('skip.pickDate', other ? formatDateCompact(date) : 'Pick date', other, _pickDate),
      ],
    );
  }

  Widget _rideRow(ScheduleRide r) {
    final now = AppScope.of(context).clock.now();
    final out = r.direction == RideDirection.outbound;
    final from = out ? _series.pickup.title : _series.drop.title;
    final to = out ? _series.drop.title : _series.pickup.title;
    final can = r.isOpen && r.beforeCutoff(now) && !_busy;
    final ticked = _ticked.contains(r.direction);
    final note = !r.isOpen ? (r.isSkipped && r.skipReason == SkipReason.pause ? 'Paused' : r.label) : (r.beforeCutoff(now) ? null : tooCloseText);
    return Semantics(
      checked: ticked,
      enabled: can,
      label: '${r.legLabel} · ${formatTime(r.pickupTime)}',
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: ticked ? AppColors.green : AppColors.cardBorder, width: ticked ? 1.6 : 1),
        ),
        child: InkWell(
          key: Key('skip.ride.${out ? 'outbound' : 'return'}'),
          borderRadius: BorderRadius.circular(14),
          onTap: can
              ? () => setState(() {
                    _error = null;
                    ticked ? _ticked.remove(r.direction) : _ticked.add(r.direction);
                  })
              : null,
          child: Opacity(
            opacity: can || _busy ? 1 : 0.5,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: ticked ? AppColors.green : AppColors.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: ticked ? AppColors.green : AppColors.outline, width: 1.6),
                    ),
                    alignment: Alignment.center,
                    child: ticked ? const AppIcon(AppIcons.check, size: 16, color: Colors.white) : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${r.legLabel} · ${formatTime(r.pickupTime)} · $from → $to',
                            style: AppText.body(14, weight: FontWeight.w600, height: 1.35)),
                        if (note != null) ...[
                          const SizedBox(height: 2),
                          Text(note, style: AppText.body(13, color: AppColors.muted)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
