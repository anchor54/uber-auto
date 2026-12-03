import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/calendar.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'add_leave_screen.dart';

/// D4.2 Time off: the driver's current and future leave (leave.list), each
/// with "Who's covering": one row per ride with its live status ("Finding
/// cover", "{cover} · {vehicle}", "No cover found"), and "Change or cancel
/// time off" (a new To date, or cancel; covered rides stay with their
/// cover). Opened from Your week and Account, and by D4.1 right after a
/// leave is taken ([confirmed]: "Enjoy your days off").
///
/// Read again when it opens, on pull-down, on a cover push, and every
/// [pollEvery] while open (covers are found minutes later); the timer stops
/// when the screen closes.
class TimeOffScreen extends StatefulWidget {
  const TimeOffScreen({super.key, this.confirmed, this.pollEvery = const Duration(seconds: 10)});

  /// The leave just taken (D4.1's confirm), shown at once.
  final DriverLeave? confirmed;

  /// How often leave.list is read again while open; null: never. A shorter
  /// [AppScope.refreshEvery] wins.
  final Duration? pollEvery;

  @override
  State<TimeOffScreen> createState() => _TimeOffScreenState();
}

class _TimeOffScreenState extends State<TimeOffScreen> {
  List<DriverLeave>? _leaves;
  Object? _error;
  Timer? _poll;
  StreamSubscription<String>? _pushes;
  bool _started = false;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final c = widget.confirmed;
    if (c != null) _leaves = [c];
    final scope = AppScope.of(context);
    _pushes = scope.api.pushes
        .where((k) => k.startsWith('ride_') || k.startsWith('leave_'))
        .listen((_) => _load());
    final app = scope.refreshEvery;
    var every = widget.pollEvery;
    if (app != null && (every == null || app < every)) every = app;
    if (every != null) _poll = Timer.periodic(every, (_) => _load());
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _pushes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final scope = AppScope.of(context);
    try {
      final list = await scope.api.leaves();
      if (!mounted) return;
      setState(() {
        _leaves = list;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _takeTimeOff() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AddLeaveScreen()));
    _load();
  }

  void _back() => Navigator.of(context).maybePop();

  Future<void> _change(DriverLeave l) async {
    final today = dateOnly(AppScope.of(context).clock.now());
    final choice = await showModalBottomSheet<_Choice>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.card,
      showDragHandle: true,
      builder: (context) => _ChangeSheet(leave: l, today: today),
    );
    if (choice == null || !mounted) return;
    final api = AppScope.of(context).api;
    LeaveChange? result;
    setState(() => _busy = true);
    try {
      result = choice.cancel ? await api.changeLeave(l.id, cancel: true) : await api.changeLeave(l.id, toDate: choice.to);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (result != null) showInfo(context, _changeMessage(result, cancelled: choice.cancel));
    await _load();
  }

  String _changeMessage(LeaveChange c, {required bool cancelled}) {
    final back = c.ridesReturned.length;
    final kept = c.ridesCovered.length;
    final backOn = c.leave?.backOn;
    final head = cancelled || backOn == null ? (cancelled ? 'Time off cancelled.' : 'Time off changed.') : 'Time off changed: back on ${formatDate(backOn)}.';
    return [
      head,
      if (back > 0) '$back ${back == 1 ? 'ride is' : 'rides are'} back with you.',
      if (kept > 0) '$kept ${kept == 1 ? 'ride stays' : 'rides stay'} with ${kept == 1 ? 'its' : 'their'} cover.',
    ].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final leaves = _leaves;
    final title = leaves == null || leaves.isEmpty ? 'Time off' : 'Enjoy your days off';
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Time off'),
            if (_busy) const LinearProgressIndicator(key: Key('timeOff.busy'), color: AppColors.yellow, backgroundColor: AppColors.card),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.yellow,
                onRefresh: _load,
                child: ListView(
                  key: const Key('timeOff.list'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: [
                    Semantics(header: true, child: Text(title, style: AppText.display(28))),
                    const SizedBox(height: 10),
                    if (leaves == null && _error != null)
                      Text(_error is ApiException ? (_error as ApiException).message : 'Something went wrong loading your time off.',
                          key: const Key('timeOff.error'), style: AppText.body(14, color: AppColors.muted))
                    else if (leaves == null)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                      )
                    else if (leaves.isEmpty)
                      CardBox(
                        key: const Key('timeOff.empty'),
                        child: Text(
                          'No time off planned. Take a day or more off and we\'ll offer your rides to other drivers.',
                          style: AppText.body(14, color: AppColors.muted, height: 1.45),
                        ),
                      )
                    else
                      for (final l in leaves) ..._leave(l),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: leaves != null && leaves.isNotEmpty
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PrimaryButton(label: 'Back to your week', onPressed: _back),
                        if (leaves.length == 1) ...[
                          const SizedBox(height: 10),
                          OutlineButtonBox(
                            label: 'Change or cancel time off',
                            height: 54,
                            onPressed: _busy ? null : () => _change(leaves.first),
                          ),
                        ],
                      ],
                    )
                  : PrimaryButton(key: const Key('timeOff.add'), label: 'Take time off', onPressed: _takeTimeOff),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _leave(DriverLeave l) {
    final range = sameDay(l.from, l.to) ? formatDate(l.from) : '${formatDate(l.from)} – ${formatDate(l.to)}';
    return [
      Text(
        '$range. Your riders have been told and come back to you on ${formatDate(l.backOn)}.',
        key: Key('timeOff.summary.${l.id}'),
        style: AppText.body(15, height: 1.45),
      ),
      const SizedBox(height: 14),
      CardBox(
        key: Key('timeOff.leave.${l.id}'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Who's covering", style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
            if (l.rides.isEmpty) ...[
              const SizedBox(height: 8),
              Text('No rides needed a cover.', style: AppText.body(14, color: AppColors.muted)),
            ],
            for (final r in l.rides) ...[
              const SizedBox(height: 10),
              _rideRow(r),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      Text(
        "Covers collect the fare for covered rides; you don't earn for them.",
        style: AppText.body(13, color: AppColors.muted, height: 1.45),
      ),
      if ((_leaves?.length ?? 0) > 1) ...[
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: LinkButton(
            key: Key('timeOff.change.${l.id}'),
            label: 'Change or cancel time off',
            onPressed: _busy ? null : () => _change(l),
          ),
        ),
      ],
      const SizedBox(height: 20),
    ];
  }

  Widget _rideRow(LeaveRide r) {
    final status = r.statusLabel;
    final Widget trailing = switch (r.coverStatus) {
      CoverStatus.finding => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.yellow)),
            const SizedBox(width: 8),
            Text(status, key: Key('timeOff.status.${r.rideId}'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.yellow)),
          ],
        ),
      CoverStatus.noCover =>
        Text(status, key: Key('timeOff.status.${r.rideId}'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange)),
      CoverStatus.covered =>
        Text(status, key: Key('timeOff.status.${r.rideId}'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.green)),
      CoverStatus.skipped =>
        Text(status, key: Key('timeOff.status.${r.rideId}'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.muted)),
    };
    return Row(
      key: Key('timeOff.ride.${r.rideId}'),
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(r.riderFirstName, style: AppText.body(15, weight: FontWeight.w600)),
              Text('${formatDate(r.date)} · ${formatTime(r.pickupTime)}', style: AppText.body(13, color: AppColors.muted)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Flexible(child: Align(alignment: Alignment.centerRight, child: trailing)),
      ],
    );
  }
}

/// What the change sheet chose: a new last day, or cancel.
class _Choice {
  const _Choice({this.to, this.cancel = false});
  final DateTime? to;
  final bool cancel;
}

/// "Change or cancel time off": the To date field and Save, or Cancel time
/// off. Pops with the [_Choice]; the screen makes the call.
class _ChangeSheet extends StatefulWidget {
  const _ChangeSheet({required this.leave, required this.today});

  final DriverLeave leave;
  final DateTime today;

  @override
  State<_ChangeSheet> createState() => _ChangeSheetState();
}

class _ChangeSheetState extends State<_ChangeSheet> {
  DateTime? _to;

  Future<void> _pickTo() async {
    final l = widget.leave;
    final first = l.from.isBefore(widget.today) ? widget.today : l.from;
    final picked = await showCalendarPicker(
      context,
      title: 'To',
      first: first,
      last: addDays(l.from, 29),
      initial: _to ?? (l.to.isBefore(first) ? first : l.to),
    );
    if (picked != null && mounted) setState(() => _to = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.leave;
    final to = _to ?? l.to;
    final changed = _to != null && !sameDay(_to!, l.to);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          key: const Key('timeOff.sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Change or cancel time off', style: AppText.display(22)),
            const SizedBox(height: 6),
            Text('From ${formatDate(l.from)}', style: AppText.body(14, color: AppColors.muted)),
            const SizedBox(height: 12),
            Semantics(
              button: true,
              label: 'To: ${formatDate(to)}',
              excludeSemantics: true,
              child: Material(
                color: AppColors.cardRaised,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  key: labelKey('To'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickTo,
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(minHeight: 60),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text('To', style: AppText.body(12, color: AppColors.muted)),
                        const SizedBox(height: 2),
                        Text(formatDate(to), style: AppText.body(15, weight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            PrimaryButton(
              label: 'Save new dates',
              onPressed: changed ? () => Navigator.of(context).pop(_Choice(to: _to)) : null,
            ),
            const SizedBox(height: 10),
            PrimaryButton(
              label: 'Cancel time off',
              color: AppColors.orange,
              textColor: AppColors.onYellow,
              onPressed: () => Navigator.of(context).pop(const _Choice(cancel: true)),
            ),
            const SizedBox(height: 10),
            Text('Rides already covered stay with their cover.', style: AppText.body(13, color: AppColors.muted, height: 1.4)),
          ],
        ),
      ),
    );
  }
}
