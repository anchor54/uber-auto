import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'r3_copy.dart';

/// R3.4 Pause your commute: "Pause from" and "Back on" dates, what happens
/// (commute days and rides paused, the driver keeps the days, rides start
/// again on their own), then "Pause {from} – {last paused day}". Pauses start
/// today or later, end at least a day after the start and at most 90 days
/// later; rides already past the 1-hour cutoff on the first day stay booked.
///
/// With [editing] (Schedule's "Change"), a scheduled pause is replaced by
/// the new dates and a running one ends on the new back-on date.
///
/// Keys: `pause.from`, `pause.backOn` (open a calendar; days `date.YYYY-MM-DD`),
/// `pause.error`, `pause.commuteDays`, `pause.rides`, `pause.confirm`.
class PauseScreen extends StatefulWidget {
  const PauseScreen({super.key, required this.series, this.editing});

  final Series series;
  final SeriesPause? editing;

  @override
  State<PauseScreen> createState() => _PauseScreenState();
}

class _PauseScreenState extends State<PauseScreen> {
  DateTime? _from;
  DateTime? _backOn;
  bool _busy = false;
  String? _serverError;

  Series get _series => widget.series;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_from == null) {
      final today = dateOnly(AppScope.of(context).clock.now());
      _from = widget.editing?.from ?? addDays(today, 1);
      _backOn = widget.editing?.backOn ?? addDays(_from!, 7);
    }
  }

  DateTime get _today => dateOnly(AppScope.of(context).clock.now());

  bool get _running => widget.editing?.isRunning ?? false;

  /// The rules the app can check before asking (the server decides).
  String? get _rangeError {
    final from = _from!, back = _backOn!;
    if (!_running && from.isBefore(_today)) return 'Pause from today or later';
    if (!back.isAfter(from)) return 'Back on must be after the start';
    if (back.isAfter(addDays(from, 90))) return 'Up to 90 days';
    return null;
  }

  /// (commute days, rides) paused by the chosen range, as the server will
  /// count them: rides past the cutoff stay booked.
  (int, int) _counts() {
    final now = AppScope.of(context).clock.now();
    var days = 0, rides = 0;
    for (var d = _from!; d.isBefore(_backOn!); d = addDays(d, 1)) {
      if (d.isBefore(_series.startDate)) continue;
      final legs = [for (final s in _series.slots) if (s.active && s.weekday == d.weekday) s];
      if (legs.isEmpty) continue;
      days++;
      for (final s in legs) {
        final at = DateTime(d.year, d.month, d.day, s.pickupTime ~/ 60, s.pickupTime % 60);
        if (beforeCutoff(now, at)) rides++;
      }
    }
    return (days, rides);
  }

  Future<void> _pick({required bool from}) async {
    final today = _today;
    final DateTime first, last;
    if (from) {
      first = today;
      last = addDays(today, 180);
    } else {
      // From the start on, so the rules can show under the dates.
      first = _from!;
      last = addDays(_from!, 120);
    }
    final picked = await showCalendarPicker(
      context,
      title: from ? 'Pause from' : 'Back on',
      first: first,
      last: last,
      initial: from ? _from : _backOn,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _serverError = null;
      if (from) {
        final length = _backOn!.difference(_from!).inDays;
        _from = picked;
        // Keep the length when the start moves past the back-on date.
        if (!_backOn!.isAfter(picked)) _backOn = addDays(picked, length < 1 ? 7 : length);
      } else {
        _backOn = picked;
      }
    });
  }

  Future<void> _submit() async {
    if (_busy || _rangeError != null) return;
    setState(() {
      _busy = true;
      _serverError = null;
    });
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final from = _from!, back = _backOn!;
    final editing = widget.editing;
    try {
      if (editing != null && editing.isRunning) {
        if (!sameDay(from, editing.from) || !back.isBefore(editing.backOn)) {
          throw const ApiException('bad_range', 'This pause has started: you can only end it earlier. To pause for longer, end it and start a new one.');
        }
        await api.endPause(_series.id, backOn: back);
      } else {
        if (editing != null) await api.cancelPause(_series.id);
        await api.pause(_series.id, from: from, backOn: back);
      }
      navigator.pop(true);
      toast(messenger, 'Paused ${formatDateCompact(from)} – ${formatDateCompact(addDays(back, -1))}. '
          '${driverFirst(_series.mainDriver)} keeps your days.');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _serverError = errorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final driver = driverFirst(_series.mainDriver);
    final error = _rangeError ?? _serverError;
    final (days, rides) = _counts();
    final last = addDays(_backOn!, -1);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(),
            ScreenTitle(
              'Pause your commute',
              subtitle: 'Travelling or on leave? Pause instead of cancelling and keep $driver as your driver.',
            ),
            Expanded(
              child: ListView(
                key: const Key('pause.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  CardBox(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        _dateRow('pause.from', 'Pause from', _from!, _running ? null : () => _pick(from: true)),
                        const Hairline(),
                        _dateRow('pause.backOn', 'Back on', _backOn!, () => _pick(from: false)),
                      ],
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(error, key: const Key('pause.error'), style: AppText.body(14, color: AppColors.red, weight: FontWeight.w600)),
                    ),
                  ],
                  const SizedBox(height: 16),
                  CardBox(
                    key: const Key('pause.whatHappens'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('What happens', style: AppText.body(15, weight: FontWeight.w600)),
                        const SizedBox(height: 10),
                        Text('Commute days paused $days', key: const Key('pause.commuteDays'), style: AppText.body(14, height: 1.5)),
                        Text('Rides paused $rides', key: const Key('pause.rides'), style: AppText.body(14, height: 1.5)),
                        const SizedBox(height: 8),
                        CheckLine("$driver keeps your days while you're paused"),
                        const SizedBox(height: 6),
                        CheckLine('Rides start again automatically on ${formatDateCompact(_backOn!)}'),
                        const SizedBox(height: 6),
                        const CheckLine('You can end the pause early from Schedule'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(
                  key: const Key('pause.confirm'),
                  label: 'Pause ${formatDateCompact(_from!)} – ${formatDateCompact(last)}',
                  loading: _busy,
                  onPressed: _rangeError == null ? _submit : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _dateRow(String key, String label, DateTime value, VoidCallback? onTap) => Semantics(
        button: onTap != null,
        label: '$label ${formatDate(value)}',
        excludeSemantics: true,
        child: KeyedSubtree(
          key: Key(key),
          child: InkWell(
          key: labelKey(label), // pause_from, back_on
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                const AppIcon(AppIcons.calendar, size: 20, color: AppColors.muted),
                const SizedBox(width: 10),
                Expanded(child: Text(label, style: AppText.body(15))),
                Text(formatDateCompact(value), style: AppText.body(15, weight: FontWeight.w600)),
                const SizedBox(width: 4),
                AppIcon(AppIcons.chevronRight, size: 18, color: onTap == null ? AppColors.line : AppColors.muted),
              ],
            ),
          ),
        ),
        ),
      );
}
