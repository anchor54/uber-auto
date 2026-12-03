import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'change_day_off_screen.dart';
import 'release_slot_screen.dart';

/// D4.3 Your regular days (opened from Your week and Account): the weekly
/// day off with Change ([ChangeDayOffScreen]), and one card per rider with
/// a row per weekday and direction; each row's ⋯ → "Stop driving {rider} on
/// {weekday}s" ([ReleaseSlotScreen]). Both changes apply at once.
class RegularDaysScreen extends StatefulWidget {
  const RegularDaysScreen({super.key});

  @override
  State<RegularDaysScreen> createState() => _RegularDaysScreenState();
}

class _RegularDaysScreenState extends State<RegularDaysScreen> {
  Future<RegularDays>? _data;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _data ??= AppScope.of(context).api.regularDays();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _data = AppScope.of(context).api.regularDays();
    });
  }

  Future<void> _refresh() async {
    _reload();
    try {
      await _data;
    } catch (_) {
      // Shown on screen.
    }
  }

  Future<void> _changeDayOff(RegularDays d) async {
    final changed = await Navigator.of(context).push<DayOffChange>(
      MaterialPageRoute(builder: (_) => ChangeDayOffScreen(current: d.dayOff)),
    );
    if (!mounted) return;
    if (changed != null) {
      final day = changed.dayOff;
      final n = changed.slotsReleased.length;
      showInfo(
        context,
        [
          day == null ? 'No fixed day off now.' : 'Your day off is now ${weekdayLong(day)}.',
          if (n > 0) "We're finding your riders new drivers.",
        ].join(' '),
      );
    }
    _reload();
  }

  Future<void> _stop(RegularSlot slot) async {
    final released = await Navigator.of(context).push<SlotRelease>(
      MaterialPageRoute(builder: (_) => ReleaseSlotScreen(slot: slot)),
    );
    if (!mounted) return;
    if (released != null) {
      showInfo(context, "We're finding ${slot.riderFirstName} a new ${weekdayLong(slot.weekday)} driver.");
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(label: 'Your week'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Semantics(header: true, child: Text('Your regular days', style: AppText.display(28))),
            ),
            Expanded(
              child: FutureBuilder<RegularDays>(
                future: _data,
                builder: (context, snap) {
                  final d = snap.data;
                  return RefreshIndicator(
                    color: AppColors.yellow,
                    onRefresh: _refresh,
                    child: ListView(
                      key: const Key('regular.list'),
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      children: [
                        if (snap.hasError)
                          Text(
                            snap.error is ApiException ? (snap.error as ApiException).message : 'Something went wrong loading your days.',
                            key: const Key('regular.error'),
                            style: AppText.body(14, color: AppColors.muted),
                          )
                        else if (d == null)
                          const Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                          )
                        else
                          ..._content(d),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _content(RegularDays d) {
    final off = d.dayOff;
    return [
      CardBox(
        key: const Key('regular.dayOff'),
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Weekly day off: ${off == null ? 'None' : weekdayLong(off)}',
                style: AppText.body(15, weight: FontWeight.w600),
              ),
            ),
            LinkButton(key: const Key('regular.changeDayOff'), label: 'Change', onPressed: () => _changeDayOff(d)),
          ],
        ),
      ),
      const SizedBox(height: 14),
      if (d.riders.isEmpty)
        CardBox(
          key: const Key('regular.empty'),
          child: Text('No regular riders yet. Requests shows new ones.', style: AppText.body(14, color: AppColors.muted, height: 1.4)),
        ),
      for (final r in d.riders) ...[_riderCard(r), const SizedBox(height: 12)],
    ];
  }

  Widget _riderCard(RegularRider r) {
    return CardBox(
      key: Key('regular.rider.${r.riderId}'),
      padding: const EdgeInsets.fromLTRB(16, 14, 4, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Avatar(_initials(r.name), size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.name, style: AppText.body(15, weight: FontWeight.w600)),
                    Text('${r.pickup.label} → ${r.drop.label}', style: AppText.body(13, color: AppColors.muted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final s in r.slots) _slotRow(s),
        ],
      ),
    );
  }

  Widget _slotRow(RegularSlot s) {
    final stop = 'Stop driving ${s.riderFirstName} on ${weekdayPlural(s.weekday)}';
    return Row(
      key: Key('regular.slot.${s.slotId}'),
      children: [
        Expanded(
          child: Text(
            '${weekdayLong(s.weekday)}${s.direction == RideDirection.returnLeg ? ' · return' : ''}',
            style: AppText.body(14),
          ),
        ),
        Text(formatTime(s.pickupTime), style: AppText.body(14, weight: FontWeight.w600)),
        PopupMenuButton<String>(
          key: Key('more.${s.slotId}'),
          tooltip: 'More',
          icon: const Icon(Icons.more_horiz, color: AppColors.muted),
          color: AppColors.cardRaised,
          onSelected: (_) => _stop(s),
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              key: labelKey(stop),
              value: 'stop',
              child: Text(stop, style: AppText.body(15)),
            ),
          ],
        ),
      ],
    );
  }
}

String _initials(String name) {
  final parts = name.replaceAll('.', '').split(' ').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
}
