import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'time_off_screen.dart';

/// D4.1 Take time off: From and To (from today, at most 30 days), every ride
/// affected grouped by rider (leave.preview), and "Take {n} days off"
/// (leave.add). Overlapping time off shows "You already have time off on
/// {date}". Confirming opens D4.2 ([TimeOffScreen]) for the new leave.
class AddLeaveScreen extends StatefulWidget {
  const AddLeaveScreen({super.key, this.from, this.to});

  /// Dates to start with (e.g. from a tapped day); null: none chosen yet.
  final DateTime? from;
  final DateTime? to;

  @override
  State<AddLeaveScreen> createState() => _AddLeaveScreenState();
}

class _AddLeaveScreenState extends State<AddLeaveScreen> {
  static const maxDays = 30;

  DateTime? _from;
  DateTime? _to;
  LeavePreview? _preview;
  bool _loading = false;
  bool _saving = false;
  String? _error;
  List<DriverLeave> _existing = const [];
  bool _started = false;

  /// Bumped on every new preview, so an older answer doesn't overwrite a newer one.
  int _asked = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _from = widget.from == null ? null : dateOnly(widget.from!);
    _to = widget.to == null ? _from : dateOnly(widget.to!);
    _loadExisting();
    if (_from != null && _to != null) _loadPreview();
  }

  DateTime get _today => dateOnly(AppScope.of(context).clock.now());

  Future<void> _loadExisting() async {
    try {
      final list = await AppScope.of(context).api.leaves();
      if (mounted) setState(() => _existing = list);
    } on ApiException {
      // The server checks overlaps too.
    }
  }

  /// The first day of the chosen dates that is already time off.
  DateTime? get _overlap {
    final f = _from;
    final t = _to;
    if (f == null || t == null) return null;
    for (final l in _existing) {
      if (l.status == LeaveStatus.cancelled) continue;
      if (!l.from.isAfter(t) && !f.isAfter(l.to)) return f.isAfter(l.from) ? f : l.from;
    }
    return null;
  }

  Future<void> _loadPreview() async {
    final f = _from;
    final t = _to;
    if (f == null || t == null) return;
    final asked = ++_asked;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await AppScope.of(context).api.leavePreview(from: f, to: t);
      if (!mounted || asked != _asked) return;
      setState(() {
        _preview = p;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted || asked != _asked) return;
      setState(() {
        _preview = null;
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _pickFrom() async {
    final today = _today;
    final picked = await showCalendarPicker(
      context,
      title: 'From',
      first: today,
      last: addDays(today, 120),
      initial: _from ?? today,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _from = picked;
      final t = _to;
      if (t == null || t.isBefore(picked) || daysBetweenInclusive(picked, t) > maxDays) _to = picked;
    });
    _loadPreview();
  }

  Future<void> _pickTo() async {
    final from = _from ?? _today;
    final picked = await showCalendarPicker(
      context,
      title: 'To',
      first: from,
      last: addDays(from, maxDays - 1),
      initial: _to ?? from,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _from ??= from;
      _to = picked;
    });
    _loadPreview();
  }

  Future<void> _confirm() async {
    final f = _from;
    final t = _to;
    if (f == null || t == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final leave = await AppScope.of(context).api.addLeave(from: f, to: t);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => TimeOffScreen(confirmed: leave)));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
      if (e.code == 'leave_overlaps') _loadExisting();
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _from;
    final t = _to;
    final days = f == null || t == null ? 0 : daysBetweenInclusive(f, t);
    final overlap = _overlap;
    final label = days == 0 ? 'Take days off' : 'Take $days ${days == 1 ? 'day' : 'days'} off';
    final ready = days > 0 && overlap == null && !_loading && _error == null;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Time off'),
            Expanded(
              child: ListView(
                key: const Key('leave.list'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  Semantics(header: true, child: Text('Take time off', style: AppText.display(28))),
                  const SizedBox(height: 6),
                  Text(
                    "We'll offer each of these rides to other drivers now, and tell your riders.",
                    style: AppText.body(14, color: AppColors.muted, height: 1.45),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _dateField('From', f, labelKey('From'), _pickFrom)),
                      const SizedBox(width: 10),
                      Expanded(child: _dateField('To', t, labelKey('To'), _pickTo)),
                    ],
                  ),
                  if (overlap != null) ...[
                    const SizedBox(height: 10),
                    Text('You already have time off on ${formatDate(overlap)}',
                        key: const Key('leave.overlap'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange)),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, key: const Key('leave.error'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange, height: 1.4)),
                  ],
                  const SizedBox(height: 16),
                  if (f != null && t != null) _affected(),
                  const SizedBox(height: 14),
                  Text(
                    'Covers drive your riders on these days and collect the fare directly. Your riders come back to you after.',
                    style: AppText.body(13, color: AppColors.muted, height: 1.45),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: PrimaryButton(
                key: const Key('leave.confirm'),
                label: label,
                loading: _saving,
                onPressed: ready ? _confirm : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dateField(String label, DateTime? value, Key key, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: '$label: ${value == null ? 'choose a date' : formatDate(value)}',
      excludeSemantics: true,
      child: Material(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.line)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(label, style: AppText.body(12, color: AppColors.muted)),
                const SizedBox(height: 2),
                Text(value == null ? 'Choose' : formatDate(value),
                    style: AppText.body(15, weight: FontWeight.w600, color: value == null ? AppColors.muted : AppColors.ink)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// "Rides affected": "{n} rides need a cover", then a row per rider.
  Widget _affected() {
    final p = _preview;
    if (_loading && p == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
      );
    }
    if (p == null) return const SizedBox.shrink();
    final n = p.rideCount;
    return CardBox(
      key: const Key('leave.affected'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Rides affected', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
          const SizedBox(height: 4),
          Text(
            n == 0 ? 'No rides need a cover' : '$n ${n == 1 ? 'ride needs' : 'rides need'} a cover',
            key: const Key('leave.count'),
            style: AppText.body(17, weight: FontWeight.w700),
          ),
          for (final r in p.riders) ...[
            const SizedBox(height: 10),
            const Hairline(),
            const SizedBox(height: 10),
            Row(
              key: Key('leave.rider.${r.riderId}'),
              children: [
                Avatar(_initials(r.name), size: 32),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.firstName, style: AppText.body(15, weight: FontWeight.w600)),
                      Text(
                        '${r.rideCount} ${r.rideCount == 1 ? 'ride' : 'rides'} · ${r.times.map(formatTime).join(', ')}',
                        style: AppText.body(13, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

String _initials(String name) {
  final parts = name.replaceAll('.', '').split(' ').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
}
