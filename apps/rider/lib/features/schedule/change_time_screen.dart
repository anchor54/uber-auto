import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/time_picker.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'r3_copy.dart';

/// R3.3 Change a time, opened from a date ("Just {weekday} {date}", with
/// "Every week" to change that weekday for good instead). As soon as a time
/// is chosen the server's preview shows whether the driver can still do it;
/// a change that moves the ride to another driver needs "Change anyway"
/// ("Keep {old time}" goes back with nothing changed).
///
/// Keys: `segment.Just {weekday} {date}` / `segment.Every week` (which rides),
/// `change.day.MON` … (weekday chips), `segment.Morning` / `segment.Return`,
/// `change.time` (opens the 5-minute picker, `time.HH:MM`), `change.result`
/// (the result card; one line per weekday `change.result.MON`),
/// `change.pickupAt` ("We'll pick you up at …" for arrive-by),
/// `change.note`, `change.confirm` ("Change to {time}"), `change.anyway`,
/// `change.keep`.
class ChangeTimeScreen extends StatefulWidget {
  const ChangeTimeScreen({
    super.key,
    required this.series,
    this.date,
    this.direction = RideDirection.outbound,
    this.rideId,
    this.currentTime,
    this.weekdays,
  });

  final Series series;

  /// The date to change ("Just {date}"); null: every week only.
  final DateTime? date;
  final RideDirection direction;

  /// The date's ride, when generated (else the change goes by date).
  final String? rideId;

  /// The date's pickup now (minutes after midnight), if known.
  final int? currentTime;

  /// The weekdays chosen at first (every-week mode).
  final Set<int>? weekdays;

  @override
  State<ChangeTimeScreen> createState() => _ChangeTimeScreenState();
}

/// R3.3 for weekdays, for good: "Every" with weekday chips (several allowed)
/// and Morning / Return. A per-weekday fit preview; a weekday its driver
/// can't make gets a new regular driver ("finding a driver for Wednesdays").
class ChangeWeekdayScreen extends ChangeTimeScreen {
  const ChangeWeekdayScreen({super.key, required super.series, super.weekdays, super.direction});
}

class _ChangeTimeState extends State<ChangeTimeScreen> {
  late bool _justDate = widget.date != null;
  late Set<int> _weekdays = {...?widget.weekdays, if (widget.date != null && widget.weekdays == null) widget.date!.weekday};
  late RideDirection _direction = widget.direction;
  int? _time;

  /// The preview: a [ChangePreview] (one date) or a list of [SlotChange].
  Object? _result;
  String? _error;
  bool _previewing = false;
  bool _saving = false;

  /// Bumped on every new preview so a slow answer can't overwrite a newer one.
  int _ask = 0;

  Series get _series => widget.series;

  /// Weekdays the series has in [_direction].
  List<int> get _days => [for (final s in _series.slots) if (s.direction == _direction && s.active) s.weekday]..sort();

  SeriesSlot? get _slot {
    if (_justDate) return _series.slotFor(widget.date!.weekday, _direction);
    final days = _weekdays.toList()..sort();
    return days.isEmpty ? null : _series.slotFor(days.first, _direction);
  }

  TimingMode get _timing => _slot?.timing ?? TimingMode.pickupAt;

  /// The time as it is now: the date's pickup, or the slot's entered time.
  int get _oldTime {
    if (_justDate && widget.currentTime != null && _timing == TimingMode.pickupAt) return widget.currentTime!;
    return _slot?.enteredTime ?? widget.currentTime ?? 510;
  }

  /// Applies a change to the choices, drops the old answer and asks again.
  void _changed(VoidCallback change) {
    setState(() {
      change();
      _result = null;
      _error = null;
      _ask++;
      _previewing = false;
    });
    if (_time != null && (_justDate || _weekdays.isNotEmpty)) _preview();
  }

  Future<void> _pickTime() async {
    final picked = await showFiveMinuteTimePicker(
      context,
      initial: _time ?? _oldTime,
      title: _timing == TimingMode.arriveBy ? 'Get me there by' : 'Pick me up at',
    );
    if (picked == null || !mounted) return;
    _changed(() => _time = picked);
  }

  Future<void> _preview() async {
    final api = AppScope.of(context).api;
    final ask = ++_ask;
    final time = _time!;
    setState(() => _previewing = true);
    try {
      final Object result;
      if (_justDate) {
        final id = widget.rideId;
        result = id != null
            ? await api.changeTimePreview(id, time: time, timing: _timing)
            : await api.changeDatePreview(_series.id, widget.date!, _direction, time: time, timing: _timing);
      } else {
        result = await api.changeSlotsPreview(_series.id, weekdays: {..._weekdays}, direction: _direction, time: time, timing: _timing);
      }
      if (!mounted || ask != _ask) return;
      setState(() {
        _result = result;
        _previewing = false;
      });
    } on ApiException catch (e) {
      if (!mounted || ask != _ask) return;
      setState(() {
        _error = errorText(e);
        _previewing = false;
      });
    }
  }

  bool get _fits => switch (_result) {
        final ChangePreview p => !p.needsConfirmation,
        final List<SlotChange> l => !l.any((w) => w.needsConfirmation),
        _ => false,
      };

  Future<void> _save({required bool confirm}) async {
    if (_saving || _result == null) return;
    setState(() => _saving = true);
    final api = AppScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final time = _time!;
    final shown = formatTime(time);
    try {
      String message;
      if (_justDate) {
        final id = widget.rideId;
        final ride = id != null
            ? await api.changeTime(id, time: time, timing: _timing, confirmDriverChange: confirm)
            : await api.changeDate(_series.id, widget.date!, _direction, time: time, timing: _timing, confirmDriverChange: confirm);
        message = ride.driver != null
            ? 'Changed to $shown. ${ride.driver!.firstName} has been told.'
            : "Changed to $shown. We're finding another driver for ${formatDateCompact(widget.date!)}.";
      } else {
        final res = await api.changeSlots(_series.id,
            weekdays: {..._weekdays}, direction: _direction, time: time, timing: _timing, confirmDriverChange: confirm);
        final offered = [for (final w in res.weekdays) if (w.outcome == 'offered') weekdayPlural(w.weekday)];
        final moved = [for (final w in res.weekdays) if (w.outcome != 'offered' && w.driver != null) w.driver!.firstName].toSet();
        message = offered.isEmpty
            ? 'Changed to $shown. ${moved.isEmpty ? 'Your driver' : joinAnd(moved.toList())} has been told.'
            : "Changed to $shown. We're finding a driver for ${joinAnd(offered)}.";
      }
      navigator.pop(true);
      toast(messenger, message);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'needs_confirmation') {
        // Things changed since the preview: show the new answer.
        _changed(() => _saving = false);
      } else {
        setState(() {
          _saving = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final date = widget.date;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(),
            const ScreenTitle('Change a time'),
            Expanded(
              child: ListView(
                key: const Key('change.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  _label('Which rides'),
                  if (date != null) ...[
                    PillSegments<bool>(
                      label: 'Which rides',
                      options: [(true, 'Just ${formatDateCompact(date)}'), (false, 'Every week')],
                      value: _justDate,
                      onChanged: (v) => _changed(() {
                        _justDate = v;
                        if (!v && _weekdays.isEmpty) _weekdays = {date.weekday};
                        if (v) _direction = widget.direction;
                      }),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (!_justDate) ..._everyChoices(),
                  const SizedBox(height: 18),
                  _label('New time'),
                  _timeRow(),
                  if (_previewing) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(key: Key('change.previewing'), color: AppColors.green, backgroundColor: AppColors.greenTint),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    CardBox(
                      key: const Key('change.error'),
                      color: AppColors.orangeTint,
                      child: Text(_error!, style: AppText.body(14, color: AppColors.orangeText, weight: FontWeight.w600, height: 1.4)),
                    ),
                  ],
                  if (_result != null) ...[
                    const SizedBox(height: 12),
                    _resultCard(),
                  ],
                  const SizedBox(height: 12),
                  Text(_note(), key: const Key('change.note'), style: AppText.body(13, color: AppColors.muted, height: 1.4)),
                ],
              ),
            ),
            BottomActions(children: _buttons()),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(text, style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
      );

  List<Widget> _everyChoices() {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text('Every', style: AppText.body(15, weight: FontWeight.w600)),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final d in _days)
            _dayChip(d),
        ],
      ),
      if (_series.returnTrip) ...[
        const SizedBox(height: 12),
        PillSegments<RideDirection>(
          label: 'Morning or return',
          options: const [(RideDirection.outbound, 'Morning'), (RideDirection.returnLeg, 'Return')],
          value: _direction,
          onChanged: (v) => _changed(() {
            _direction = v;
            _weekdays = {for (final d in _weekdays) if (_series.slotFor(d, v) != null) d};
          }),
        ),
      ],
    ];
  }

  Widget _dayChip(int d) {
    final on = _weekdays.contains(d);
    return Semantics(
      button: true,
      selected: on,
      label: weekdayLong(d),
      excludeSemantics: true,
      child: Material(
        color: on ? AppColors.ink : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(color: on ? AppColors.ink : AppColors.line),
        ),
        child: InkWell(
          key: Key('change.day.${dayCode(d)}'),
          borderRadius: BorderRadius.circular(999),
          onTap: () => _changed(() => on ? _weekdays.remove(d) : _weekdays.add(d)),
          child: Container(
            width: 52,
            height: 44,
            alignment: Alignment.center,
            child: Text(weekdayShort(d), style: AppText.body(14, weight: FontWeight.w600, color: on ? Colors.white : AppColors.ink)),
          ),
        ),
      ),
    );
  }

  Widget _timeRow() {
    final arrive = _timing == TimingMode.arriveBy;
    final shown = _time ?? _oldTime;
    final preview = _result;
    int? pickup;
    if (arrive && preview is ChangePreview) pickup = preview.pickupTime;
    if (arrive && preview is List<SlotChange> && preview.isNotEmpty) pickup = preview.first.pickupTime;
    return CardBox(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            label: '${arrive ? 'Get me there by' : 'Pick me up at'} ${formatTime(shown)}',
            excludeSemantics: true,
            child: KeyedSubtree(
              key: const Key('change.time'),
              child: InkWell(
              // The label key: pick_me_up_at or get_me_there_by.
              key: labelKey(arrive ? 'Get me there by' : 'Pick me up at'),
              borderRadius: BorderRadius.circular(16),
              onTap: _saving ? null : _pickTime,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    const AppIcon(AppIcons.clock, size: 20, color: AppColors.muted),
                    const SizedBox(width: 10),
                    Expanded(child: Text(arrive ? 'Get me there by' : 'Pick me up at', style: AppText.body(15))),
                    Text(
                      formatTime(shown),
                      style: AppText.display(20, letterSpacing: 0, color: _time == null ? AppColors.muted : AppColors.ink),
                    ),
                    const SizedBox(width: 4),
                    const AppIcon(AppIcons.chevronRight, size: 18, color: AppColors.muted),
                  ],
                ),
              ),
            ),
            ),
          ),
          if (pickup != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Text("We'll pick you up at ${formatTime(pickup)}",
                  key: const Key('change.pickupAt'), style: AppText.body(13, color: AppColors.muted)),
            ),
        ],
      ),
    );
  }

  /// R3.3's result card.
  Widget _resultCard() {
    final r = _result;
    final lines = <(String?, bool, String)>[]; // (key suffix, fits, text)
    if (r is ChangePreview) {
      lines.add((null, !r.needsConfirmation && r.driver != null, _dateLine(r)));
    } else if (r is List<SlotChange>) {
      if (r.length == 1) {
        lines.add((dayCode(r.first.weekday), r.first.fits, _weekdayLine(r.first, single: true)));
      } else {
        for (final w in r) {
          lines.add((dayCode(w.weekday), w.fits, '${weekdayLong(w.weekday)}: ${_weekdayLine(w, single: false)}'));
        }
      }
    }
    final allFit = _fits && lines.every((l) => l.$2);
    return CardBox(
      key: const Key('change.result'),
      color: allFit ? AppColors.greenTint : AppColors.orangeTint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (k, fits, text) in lines)
            Padding(
              key: k == null ? null : Key('change.result.$k'),
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: fits
                        ? const AppIcon(AppIcons.check, size: 18, color: AppColors.green)
                        : Text('!', style: AppText.body(15, weight: FontWeight.w700, color: AppColors.orangeText)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(text,
                        style: AppText.body(14, height: 1.4, weight: FontWeight.w600, color: fits ? AppColors.greenDark : AppColors.orangeText)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _dateLine(ChangePreview p) {
    final name = driverFirst(p.driver);
    final time = formatTime(p.pickupTime);
    if (p.driver == null) return "We're still finding a driver for this ride. We'll look for one at $time.";
    if (!p.needsConfirmation) return "$name can still drive you. We'll let him know.";
    return "$name can't make $time on ${formatDateCompact(p.date)}. We'll find another driver for that ride. "
        '$name stays your driver on other days.';
  }

  String _weekdayLine(SlotChange w, {required bool single}) {
    final name = driverFirst(w.driver);
    final time = formatTime(w.pickupTime);
    final days = weekdayPlural(w.weekday);
    if (w.driver == null) return "We'll find a regular driver for $days at $time.";
    if (!w.needsConfirmation) return "$name can still drive you. We'll let him know.";
    if (!single) return "$name can't make $time. We'll find a new regular driver.";
    final others = [
      for (final s in _series.slots)
        if (s.direction == _direction && s.weekday != w.weekday && s.driver?.id == w.driver!.id) weekdayLong(s.weekday),
    ];
    return "$name can't make $time on $days. We'll find a new regular driver for $days."
        '${others.isEmpty ? '' : ' ${joinAnd(others)} stay${others.length == 1 ? 's' : ''} with $name.'}';
  }

  String _note() {
    DateTime? from;
    final r = _result;
    if (_justDate) {
      from = widget.date;
    } else if (r is List<SlotChange>) {
      for (final w in r) {
        final f = w.firstDate;
        if (f != null && (from == null || f.isBefore(from))) from = f;
      }
    }
    return 'Changes are allowed until 1 hour before pickup.${from == null ? '' : ' From ${formatDateCompact(from)}.'}';
  }

  List<Widget> _buttons() {
    final time = _time;
    if (_result == null || time == null) {
      return [
        PrimaryButton(key: const Key('change.confirm'), label: 'Change time', onPressed: null),
      ];
    }
    if (_fits) {
      return [
        PrimaryButton(
          key: const Key('change.confirm'),
          label: 'Change to ${formatTime(time)}',
          loading: _saving,
          onPressed: () => _save(confirm: false),
        ),
      ];
    }
    return [
      PrimaryButton(
        key: const Key('change.anyway'),
        label: 'Change anyway',
        color: AppColors.orange,
        loading: _saving,
        onPressed: () => _save(confirm: true),
      ),
      const SizedBox(height: 8),
      OutlineButtonBox(
        key: const Key('change.keep'),
        label: 'Keep ${formatTime(_oldTime)}',
        height: 48,
        onPressed: _saving ? null : () => Navigator.of(context).pop(false),
      ),
    ];
  }
}
