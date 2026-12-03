import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// D4.3's day-off change: day chips (and "No fixed day off"); choosing one
/// shows what it would release (day_off.preview): "You'll stop driving:
/// {rider} {weekday} {time}, … We'll find them new drivers." "Change day
/// off" applies it at once (day_off.change) and pops with the
/// [DayOffChange]; "Cancel" pops with nothing.
class ChangeDayOffScreen extends StatefulWidget {
  const ChangeDayOffScreen({super.key, this.current});

  /// The day off now (ISO weekday; null: none).
  final int? current;

  @override
  State<ChangeDayOffScreen> createState() => _ChangeDayOffScreenState();
}

class _ChangeDayOffScreenState extends State<ChangeDayOffScreen> {
  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// The chosen day; [_chosen] false: nothing chosen yet.
  int? _day;
  bool _chosen = false;
  DayOffPreview? _preview;
  bool _loading = false;
  bool _busy = false;
  String? _error;
  int _asked = 0;

  Future<void> _choose(int? day) async {
    final asked = ++_asked;
    setState(() {
      _day = day;
      _chosen = true;
      _preview = null;
      _error = null;
      _loading = true;
    });
    try {
      final p = await AppScope.of(context).api.dayOffPreview(day);
      if (!mounted || asked != _asked) return;
      setState(() {
        _preview = p;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted || asked != _asked) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _confirm() async {
    if (_busy || !_chosen) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await AppScope.of(context).api.changeDayOff(_day);
      if (mounted) Navigator.of(context).pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  /// "You'll stop driving: Priya Friday 8:30 AM, Ankit Friday 9:50 AM. We'll
  /// find them new drivers."
  String _message(DayOffPreview p) {
    if (p.slots.isEmpty) {
      return p.dayOff == null ? 'No rides change.' : 'You have no regular rides on ${weekdayPlural(p.dayOff!)}. Nothing else changes.';
    }
    final parts = [for (final s in p.slots) '${s.riderFirstName} ${weekdayLong(s.weekday)} ${formatTime(s.pickupTime)}'];
    return "You'll stop driving: ${parts.join(', ')}. We'll find them new drivers.";
  }

  @override
  Widget build(BuildContext context) {
    final changed = _chosen && _day != widget.current;
    final p = _preview;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(label: 'Your regular days'),
            Expanded(
              child: ListView(
                key: const Key('dayOffChange.list'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  Semantics(header: true, child: Text('Change your day off', style: AppText.display(26))),
                  const SizedBox(height: 6),
                  Text(
                    'Now: ${widget.current == null ? 'no fixed day off' : weekdayLong(widget.current!)}. The change applies at once.',
                    style: AppText.body(14, color: AppColors.muted, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var d = 1; d <= 7; d++) _chip(_dayNames[d - 1], d, Key('day.$d')),
                      _chip('No fixed day off', null, labelKey('No fixed day off')),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                    )
                  else if (p != null && changed)
                    CardBox(
                      key: const Key('dayOffChange.preview'),
                      color: p.slots.isEmpty ? AppColors.card : AppColors.cardRaised,
                      child: Text(
                        _message(p),
                        style: AppText.body(15, height: 1.45, color: p.slots.isEmpty ? AppColors.ink : AppColors.orange),
                      ),
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, key: const Key('dayOffChange.error'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange)),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PrimaryButton(
                    label: 'Change day off',
                    loading: _busy,
                    onPressed: changed && p != null && !_loading ? _confirm : null,
                  ),
                  const SizedBox(height: 10),
                  OutlineButtonBox(label: 'Cancel', height: 54, onPressed: _busy ? null : () => Navigator.of(context).pop()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label, int? day, Key key) {
    final selected = _chosen ? _day == day : widget.current == day;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: selected ? AppColors.yellow : AppColors.card,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(999),
          onTap: _busy ? null : () => _choose(day),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 52),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: selected ? AppColors.yellow : AppColors.line),
            ),
            child: Text(label, style: AppText.body(14, weight: FontWeight.w600, color: selected ? AppColors.onYellow : AppColors.ink)),
          ),
        ),
      ),
    );
  }
}
