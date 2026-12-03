import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/api_json.dart' show dateKey;
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/tab_bar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../account/account_screen.dart';
import 'change_time_screen.dart';
import 'pause_screen.dart';
import 'r3_copy.dart';
import 'ride_actions_sheet.dart';

/// R3.2 Schedule: the month (this one and the next two) as a grid with each
/// date's state, the legend, "This month", Pause commute and Change times.
/// Tapping a date opens its day sheet ([RideActionsSheet]). A scheduled or
/// running pause shows as a banner with Change and End early (or Cancel
/// pause before it starts).
///
/// Opens from the Schedule tab and from Home's "Full schedule"; Home on the
/// tab bar goes back. Reads the series and the month whenever it opens and
/// after every change.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({super.key, this.seriesId});

  /// The series to show; null: the rider's active or paused one.
  final String? seriesId;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleData {
  const _ScheduleData(this.series, this.month);
  final Series? series;
  final ScheduleMonth? month;
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  DateTime? _month;
  Future<_ScheduleData>? _data;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _month ??= monthOf(AppScope.of(context).clock.now());
    if (_data == null) _load();
  }

  void _load() {
    final api = AppScope.of(context).api;
    final month = _month!;
    _data = () async {
      final home = await api.home();
      final id = widget.seriesId;
      final series = home.series
          .where((s) => id != null
              ? s.id == id
              : (s.status == SeriesStatus.active || s.status == SeriesStatus.paused))
          .firstOrNull;
      if (series == null || (series.status != SeriesStatus.active && series.status != SeriesStatus.paused)) {
        return _ScheduleData(series, null);
      }
      return _ScheduleData(series, await api.schedule(series.id, month));
    }();
  }

  void _reload() {
    if (!mounted) return;
    setState(_load);
  }

  DateTime get _today => dateOnly(AppScope.of(context).clock.now());

  void _goMonth(int by) {
    setState(() {
      _month = monthOf(_month!, by);
      _load();
    });
  }

  Future<void> _push(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => screen));
    _reload();
  }

  Future<void> _openDay(Series s, ScheduleDay day) async {
    final result = await RideActionsSheet.show(context, series: s, day: day);
    if (!mounted) return;
    if (result is ScheduleRide) {
      await _push(ChangeTimeScreen(
        series: s,
        date: day.date,
        direction: result.direction,
        rideId: result.id,
        currentTime: result.pickupTime,
      ));
    } else if (result == true) {
      _reload();
    }
  }

  Future<void> _endEarly(Series s, SeriesPause p) async {
    final today = _today;
    final first = [addDays(today, 1), addDays(p.from, 1)].reduce((a, b) => a.isAfter(b) ? a : b);
    final last = addDays(p.backOn, -1);
    if (last.isBefore(first)) {
      showInfo(context, 'Your pause ends tomorrow already.');
      return;
    }
    final picked = await showCalendarPicker(context, title: 'Back on', first: first, last: last, initial: first);
    if (picked == null || !mounted) return;
    await _run(() async {
      await AppScope.of(context).api.endPause(s.id, backOn: picked);
      return 'Welcome back. Rides start again on ${formatDateCompact(picked)}.';
    });
  }

  Future<void> _cancelPause(Series s) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel this pause?'),
        content: const Text('Your rides in those days are booked again.'),
        actions: [
          TextButton(key: const Key('cancelPause.keep'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep pause')),
          TextButton(key: labelKey('Cancel pause'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Cancel pause')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _run(() async {
      await AppScope.of(context).api.cancelPause(s.id);
      return 'Pause cancelled. Your rides are booked again.';
    });
  }

  /// Runs a pause call with progress, then shows its message and reads again.
  Future<void> _run(Future<String> Function() call) async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      toast(messenger, await call());
    } on ApiException catch (e) {
      toast(messenger, errorText(e));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _reload();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = _today;
    final month = _month!;
    final firstMonth = monthOf(today);
    final lastMonth = monthOf(today, 2);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The header stays put; the month below scrolls.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Semantics(header: true, child: Text('Schedule', style: AppText.display(28))),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: MonthSwitcher(
                month: month,
                onPrevious: firstMonth.isBefore(month) ? () => _goMonth(-1) : null,
                onNext: month.isBefore(lastMonth) ? () => _goMonth(1) : null,
              ),
            ),
            Expanded(
              child: FutureBuilder<_ScheduleData>(
                future: _data,
                builder: (context, snap) {
                  if (snap.hasError) return _error(snap.error);
                  if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.green));
                  final data = snap.data!;
                  final series = data.series;
                  final m = data.month;
                  if (series == null || m == null) return _empty(series);
                  return _content(series, m, today);
                },
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: RiderTabBar(
        current: RiderTab.schedule,
        onSelect: (tab) {
          switch (tab) {
            case RiderTab.home:
              Navigator.of(context).maybePop();
            case RiderTab.schedule:
              _reload();
            case RiderTab.account:
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const AccountScreen()));
          }
        },
      ),
    );
  }

  Widget _error(Object? e) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const Key('schedule.error'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(errorText(e ?? ''), textAlign: TextAlign.center, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
              const SizedBox(height: 16),
              PrimaryButton(key: const Key('schedule.retry'), label: 'Try again', onPressed: _reload),
            ],
          ),
        ),
      );

  Widget _empty(Series? s) => ListView(
        key: const Key('schedule.empty'),
        padding: const EdgeInsets.all(16),
        children: [
          CardBox(
            child: Text(
              s?.status == SeriesStatus.findingDriver
                  ? 'Your schedule shows here once your driver is confirmed.'
                  : 'No regular rides yet. Set one up from Home and your rides show here.',
              style: AppText.body(14, color: AppColors.muted, height: 1.45),
            ),
          ),
        ],
      );

  Widget _content(Series s, ScheduleMonth m, DateTime today) {
    final pause = s.pause ?? m.pauses.where((p) => p.isLive).firstOrNull;
    return ListView(
      key: const Key('schedule.list'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        if (pause != null && pause.isLive) ...[
          _pauseBanner(s, pause),
          const SizedBox(height: 12),
        ],
        CardBox(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
          child: MonthGrid(
            key: const Key('schedule.grid'),
            month: m.month,
            cellBuilder: (d) {
              final day = m.day(d);
              return ScheduleDayCell(
                key: Key('schedule.day.${dateKey(d)}'),
                date: d,
                state: day == null ? null : scheduleDayState(day),
                today: sameDay(d, today),
                onTap: day == null ? null : () => _openDay(s, day),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        const _Legend(),
        const SizedBox(height: 14),
        _thisMonth(m.summary),
        const SizedBox(height: 14),
        if (_busy) ...[
          const LinearProgressIndicator(key: Key('schedule.busy'), color: AppColors.green, backgroundColor: AppColors.greenTint),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Expanded(
              child: OutlineButtonBox(
                key: const Key('schedule.pause'),
                label: 'Pause commute',
                onPressed: () => _push(PauseScreen(series: s)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlineButtonBox(
                key: const Key('schedule.changeTimes'),
                label: 'Change times',
                onPressed: () => _push(ChangeWeekdayScreen(series: s)),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _pauseBanner(Series s, SeriesPause p) {
    return CardBox(
      key: const Key('schedule.pauseBanner'),
      color: AppColors.chip,
      border: Border.all(color: AppColors.line),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paused ${formatDateCompact(p.from)} – ${formatDateCompact(p.lastDay)}',
            key: const Key('schedule.pausedRange'),
            style: AppText.body(15, weight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            '${driverFirst(s.mainDriver)} keeps your days while you\'re paused.',
            style: AppText.body(13, color: AppColors.muted),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlineButtonBox(
                  key: const Key('schedule.pause.change'),
                  label: 'Change',
                  onPressed: _busy ? null : () => _push(PauseScreen(series: s, editing: p)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: p.isScheduled
                    ? OutlineButtonBox(
                        key: const Key('schedule.pause.cancel'),
                        label: 'Cancel pause',
                        onPressed: _busy ? null : () => _cancelPause(s),
                      )
                    : OutlineButtonBox(
                        key: const Key('schedule.pause.endEarly'),
                        label: 'End early',
                        onPressed: _busy ? null : () => _endEarly(s, p),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _thisMonth(ScheduleSummary sum) {
    Widget line(String text, String key) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Text(text, key: Key(key), style: AppText.body(14, height: 1.4)),
        );
    return CardBox(
      key: const Key('schedule.thisMonth'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('This month', style: AppText.body(15, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          line('Rides taken ${sum.ridesTaken} of ${sum.ridesTotal}', 'schedule.ridesTaken'),
          line('Rides skipped ${sum.ridesSkipped}', 'schedule.ridesSkipped'),
          line('Paid to your driver ₹${sum.paidAmount}, as you marked', 'schedule.paid'),
        ],
      ),
    );
  }
}

/// How a date looks on the Schedule (R3.2's legend).
enum ScheduleDayState { ridden, booked, skipped, paused, needsDriver, missed }

extension ScheduleDayStateInfo on ScheduleDayState {
  String get label => switch (this) {
        ScheduleDayState.ridden => 'Ridden',
        ScheduleDayState.booked => 'Booked',
        ScheduleDayState.skipped => 'Skipped',
        ScheduleDayState.paused => 'Paused',
        ScheduleDayState.needsDriver => 'Needs driver',
        ScheduleDayState.missed => 'Missed',
      };
}

/// A date's state from its rides: Paused inside a pause; Missed if a ride
/// failed or was a no-show; Ridden once every ride that went ahead is done;
/// Needs driver while a ride waits for one; Skipped when every ride is
/// skipped; else Booked.
ScheduleDayState scheduleDayState(ScheduleDay day) {
  final rides = day.rides;
  bool all(bool Function(ScheduleRide r) f) => rides.isNotEmpty && rides.every(f);
  bool any(bool Function(ScheduleRide r) f) => rides.any(f);
  if (day.paused && all((r) => r.isSkipped && r.skipReason == SkipReason.pause)) return ScheduleDayState.paused;
  if (any((r) => r.status == RideStatus.failed || r.status == RideStatus.riderNoShow)) return ScheduleDayState.missed;
  final went = [for (final r in rides) if (!r.isSkipped && r.status != RideStatus.cancelled) r];
  if (went.isNotEmpty && went.every((r) => r.status == RideStatus.completed)) return ScheduleDayState.ridden;
  if (any((r) => r.status == RideStatus.needsDriver)) return ScheduleDayState.needsDriver;
  if (all((r) => r.isSkipped || r.status == RideStatus.cancelled)) {
    return day.paused ? ScheduleDayState.paused : ScheduleDayState.skipped;
  }
  return ScheduleDayState.booked;
}

/// One date on the Schedule grid. [state] null: no rides that day.
class ScheduleDayCell extends StatelessWidget {
  const ScheduleDayCell({super.key, required this.date, required this.state, this.today = false, this.onTap});

  final DateTime date;
  final ScheduleDayState? state;
  final bool today;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    var fill = Colors.transparent;
    Color? border;
    var text = state == null ? AppColors.muted : AppColors.ink;
    var stripes = false;
    var dot = false;
    switch (state) {
      case ScheduleDayState.ridden:
        fill = AppColors.green;
        text = Colors.white;
      case ScheduleDayState.booked:
        border = AppColors.green;
      case ScheduleDayState.skipped:
        fill = AppColors.orangeTint;
        text = AppColors.orangeText;
      case ScheduleDayState.paused:
        fill = AppColors.chip;
        stripes = true;
        text = AppColors.muted;
      case ScheduleDayState.needsDriver:
        border = AppColors.orange;
        text = AppColors.orangeText;
      case ScheduleDayState.missed:
        fill = AppColors.chip;
        text = AppColors.muted;
        dot = true;
      case null:
        break;
    }
    if (today) {
      fill = AppColors.ink;
      text = Colors.white;
    }
    final cell = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(10),
        border: border == null ? null : Border.all(color: border, width: 1.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (stripes && !today) const Positioned.fill(child: CustomPaint(painter: _StripesPainter())),
          Text('${date.day}', style: AppText.body(14, weight: FontWeight.w600, color: text)),
          if (dot)
            Positioned(
              bottom: 4,
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(color: today ? Colors.white : AppColors.muted, shape: BoxShape.circle),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      container: true,
      button: onTap != null,
      label: [formatDate(date), if (state != null) state!.label, if (today) 'Today'].join(', '),
      excludeSemantics: true,
      child: InkResponse(onTap: onTap, radius: 24, child: cell),
    );
  }
}

class _StripesPainter extends CustomPainter {
  const _StripesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.line
      ..strokeWidth = 2;
    for (var x = -size.height; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), paint);
    }
  }

  @override
  bool shouldRepaint(_StripesPainter oldDelegate) => false;
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    Widget swatch({Color fill = Colors.transparent, Color? border, bool stripes = false, bool dot = false}) => Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(4),
            border: border == null ? null : Border.all(color: border, width: 1.4),
          ),
          clipBehavior: Clip.antiAlias,
          child: stripes
              ? const CustomPaint(painter: _StripesPainter())
              : (dot
                  ? Center(
                      child: Container(width: 3, height: 3, decoration: const BoxDecoration(color: AppColors.muted, shape: BoxShape.circle)),
                    )
                  : null),
        );
    Widget item(Widget sw, String label) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [sw, const SizedBox(width: 5), Text(label, style: AppText.body(12, color: AppColors.muted))],
          ),
        );
    return Wrap(
      key: const Key('schedule.legend'),
      spacing: 12,
      children: [
        item(swatch(fill: AppColors.green), ScheduleDayState.ridden.label),
        item(swatch(border: AppColors.green), ScheduleDayState.booked.label),
        item(swatch(fill: AppColors.orangeTint), ScheduleDayState.skipped.label),
        item(swatch(fill: AppColors.chip, stripes: true), ScheduleDayState.paused.label),
        item(swatch(border: AppColors.orange), ScheduleDayState.needsDriver.label),
        item(swatch(fill: AppColors.chip, dot: true), ScheduleDayState.missed.label),
        item(swatch(fill: AppColors.ink), 'Today'),
      ],
    );
  }
}
