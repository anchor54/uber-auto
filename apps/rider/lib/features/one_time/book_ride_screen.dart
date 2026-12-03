import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../commute_setup/place_search_screen.dart';
import 'finding_driver_screen.dart';
import 'one_time_quote_screen.dart';

/// R6.1 Plan a ride: Back; "One-time ride"; "Where to?"; Pickup (current
/// location by default) and Drop-off; "When": Now or Schedule for later (a
/// day and a time, 1 hour to 7 days ahead in 5-minute steps); saved and
/// recent places; "See ride options" (R6.2).
///
/// Closes with the ride once a driver is found for a ride now, so Home can
/// open Track ride; with null otherwise.
class BookRideScreen extends StatefulWidget {
  const BookRideScreen({super.key});

  /// The route name Home pushes this screen with.
  static const routeName = '/one-time';

  @override
  State<BookRideScreen> createState() => _BookRideScreenState();
}

class _BookRideScreenState extends State<BookRideScreen> {
  /// Where the rider is: the app has no GPS yet, so their first saved place.
  Place? _current;
  Place? _pickup;
  Place? _drop;
  DateTime? _later;
  List<SavedPlace> _saved = const [];
  bool _loaded = false;
  String? _error;

  bool get _pickupIsCurrent => _pickup == null || _pickup == _current;

  Place? get _effectivePickup => _pickup ?? _current;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    try {
      final saved = await AppScope.of(context).api.savedPlaces();
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _current = saved.where((s) => !s.recent).firstOrNull?.place;
      });
    } on ApiException {
      // The rider can still search for places.
    }
  }

  Future<void> _choose({required bool pickup}) async {
    final p = await Navigator.of(context).push<Place>(
      MaterialPageRoute(builder: (_) => PlaceSearchScreen(title: pickup ? 'Pickup' : 'Drop-off')),
    );
    if (p == null || !mounted) return;
    setState(() {
      if (pickup) {
        _pickup = p;
      } else {
        _drop = p;
      }
      _error = null;
    });
  }

  Future<void> _when(bool later) async {
    if (!later) {
      setState(() {
        _later = null;
        _error = null;
      });
      return;
    }
    final now = AppScope.of(context).clock.now();
    final at = await showLaterPicker(context, now: now, initial: _later);
    if (at == null || !mounted) return;
    setState(() {
      _later = at;
      _error = oneTimeTimeProblem(at, AppScope.of(context).clock.now());
    });
  }

  String? get _blocker {
    final from = _effectivePickup;
    if (from == null) return 'Choose a pickup';
    if (_drop == null) return null;
    if (from.lat == _drop!.lat && from.lng == _drop!.lng) return "Pickup and drop-off can't be the same place";
    return null;
  }

  Future<void> _seeOptions() async {
    final from = _effectivePickup;
    final to = _drop;
    if (from == null || to == null || _blocker != null) return;
    final later = _later;
    if (later != null) {
      final why = oneTimeTimeProblem(later, AppScope.of(context).clock.now());
      if (why != null) {
        setState(() => _error = why);
        return;
      }
    }
    final res = await Navigator.of(context).push<FindingResult>(
      MaterialPageRoute(builder: (_) => OneTimeQuoteScreen(pickup: from, drop: to, pickupAt: later)),
    );
    if (res == null || !mounted) return;
    Navigator.of(context).pop(res.ride);
  }

  @override
  Widget build(BuildContext context) {
    final blocker = _blocker;
    final ready = _effectivePickup != null && _drop != null && blocker == null;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(label: 'One-time ride'),
            const ScreenTitle('Where to?'),
            Expanded(
              child: ListView(
                key: const Key('book.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  CardBox(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Column(
                      children: [
                        _field(
                          key: const Key('book.pickup'),
                          label: 'Pickup',
                          value: _pickupIsCurrent ? (_current == null ? null : 'Current location') : _pickup!.display,
                          detail: _pickupIsCurrent ? _current?.display : null,
                          placeholder: 'Choose a pickup',
                          dot: AppColors.green,
                          onTap: () => _choose(pickup: true),
                        ),
                        const Hairline(),
                        _field(
                          key: const Key('book.drop'),
                          label: 'Drop-off',
                          value: _drop?.display,
                          placeholder: 'Where are you going?',
                          dot: AppColors.ink,
                          onTap: () => _choose(pickup: false),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('When', style: AppText.body(14, weight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  PillSegments<bool>(
                    label: 'When',
                    options: const [(false, 'Now'), (true, 'Schedule for later')],
                    value: _later != null,
                    onChanged: _when,
                  ),
                  if (_later != null) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        const AppIcon(AppIcons.clock, size: 18, color: AppColors.muted),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(laterLabel(_later!), key: const Key('book.later'), style: AppText.body(15, weight: FontWeight.w600)),
                        ),
                        LinkButton(label: 'Change', height: 36, onPressed: () => _when(true)),
                      ],
                    ),
                  ],
                  if (_error != null || (blocker != null && _drop != null)) ...[
                    const SizedBox(height: 8),
                    Text(_error ?? blocker!, key: const Key('book.error'), style: AppText.body(13, color: AppColors.red)),
                  ],
                  if (_saved.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text('Saved and recent', style: AppText.body(14, weight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    for (final s in _saved) _savedRow(s),
                  ],
                ],
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(label: 'See ride options', onPressed: ready ? _seeOptions : null),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _field({
    required Key key,
    required String label,
    required String? value,
    String? detail,
    required String placeholder,
    required Color dot,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: '$label: ${value ?? placeholder}',
      excludeSemantics: true,
      child: InkWell(
        key: key,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: AppText.body(12, color: AppColors.muted)),
                      const SizedBox(height: 2),
                      Text(
                        value ?? placeholder,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.body(15, weight: FontWeight.w600, color: value == null ? AppColors.muted : AppColors.ink),
                      ),
                      if (detail != null)
                        Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(12, color: AppColors.muted)),
                    ],
                  ),
                ),
                const AppIcon(AppIcons.chevronRight, size: 18, color: AppColors.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// "Office · Embassy Tech Village, Gate 3" or "Forum Mall · Recent, Tue".
  Widget _savedRow(SavedPlace s) {
    final p = s.place;
    final address = p.detail.isEmpty ? p.title : (p.title == s.label ? p.detail : p.display);
    final text = s.recent ? '${s.label} · Recent, ${weekdayShort(s.recentAt!.weekday)}' : '${s.label} · $address';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('saved.${p.id}'),
        onTap: () => setState(() {
          _drop = p;
          _error = null;
        }),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
            child: Row(
              children: [
                AppIcon(s.recent ? AppIcons.clock : AppIcons.pin, size: 20, color: AppColors.muted),
                const SizedBox(width: 12),
                Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(14))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Thu 22 Oct · 9:00 AM"
String laterLabel(DateTime at) => '${formatDateCompact(at)} · ${formatTime(at.hour * 60 + at.minute)}';

/// R6.1's "Schedule for later": a day (today to 7 days ahead, keys
/// `day.YYYY-MM-DD`) and a time in 5-minute steps (keys `time.HH:MM`; every
/// one is built, those under 1 hour or over 7 days ahead can't be tapped).
/// Tapping a time picks it and closes the sheet. Returns the local time, or
/// null when dismissed.
Future<DateTime?> showLaterPicker(BuildContext context, {required DateTime now, DateTime? initial}) {
  return showModalBottomSheet<DateTime>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (_) => _LaterSheet(now: now, initial: initial),
  );
}

class _LaterSheet extends StatefulWidget {
  const _LaterSheet({required this.now, this.initial});

  final DateTime now;
  final DateTime? initial;

  @override
  State<_LaterSheet> createState() => _LaterSheetState();
}

class _LaterSheetState extends State<_LaterSheet> {
  static const _row = 48.0;
  late DateTime _day;
  late final ScrollController _scroll;

  DateTime get _first => widget.now.add(oneTimeMinAhead);
  DateTime get _last => widget.now.add(oneTimeMaxAhead);

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _day = dateOnly(initial ?? _first);
    final start = initial ?? _first;
    final minute = start.hour * 60 + start.minute;
    final row = ((minute + 4) ~/ 5) - 2;
    _scroll = ScrollController(initialScrollOffset: row.clamp(0, 287).toDouble() * _row);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _allowed(DateTime at) => !at.isBefore(_first) && !at.isAfter(_last);

  @override
  Widget build(BuildContext context) {
    final today = dateOnly(widget.now);
    final days = [for (var i = 0; i <= 7; i++) addDays(today, i)];
    final height = MediaQuery.sizeOf(context).height * 0.75;
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text('Schedule for later', style: AppText.display(20)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('1 hour to 7 days ahead', style: AppText.body(13, color: AppColors.muted)),
          ),
          SingleChildScrollView(
            key: const Key('day.list'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final d in days) ...[
                  _dayChip(d, today),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Hairline(),
          Expanded(
            child: SingleChildScrollView(
              key: const Key('time.list'),
              controller: _scroll,
              child: Column(
                children: [for (var m = 0; m < 1440; m += 5) _option(m)],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dayChip(DateTime d, DateTime today) {
    final selected = sameDay(d, _day);
    final label = sameDay(d, today) ? 'Today' : (sameDay(d, addDays(today, 1)) ? 'Tomorrow' : formatDateCompact(d));
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: selected ? AppColors.green : AppColors.chip,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: Key('day.${_ymd(d)}'),
          borderRadius: BorderRadius.circular(999),
          onTap: () => setState(() => _day = d),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            child: Text(label, style: AppText.body(14, weight: FontWeight.w600, color: selected ? Colors.white : AppColors.ink)),
          ),
        ),
      ),
    );
  }

  Widget _option(int m) {
    final at = DateTime(_day.year, _day.month, _day.day, m ~/ 60, m % 60);
    final allowed = _allowed(at);
    final initial = widget.initial;
    final selected = initial != null && initial == at;
    return Semantics(
      button: true,
      enabled: allowed,
      selected: selected,
      label: formatTime(m),
      excludeSemantics: true,
      child: Material(
        color: selected ? AppColors.greenTint : Colors.transparent,
        child: InkWell(
          key: Key('time.${clockKey(m)}'),
          onTap: allowed ? () => Navigator.of(context).pop(at) : null,
          child: Container(
            height: _row,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            alignment: Alignment.centerLeft,
            child: Text(
              formatTime(m),
              style: AppText.body(16,
                  weight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: !allowed ? AppColors.line : (selected ? AppColors.green : AppColors.ink)),
            ),
          ),
        ),
      ),
    );
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
