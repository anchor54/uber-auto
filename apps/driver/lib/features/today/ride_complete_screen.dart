import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/dialer.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'run_format.dart';

/// D3.6 Ride complete: "Collect ₹{fare} from {rider}" with Received by UPI,
/// Received in cash and Not paid yet (changeable until midnight), an
/// optional flag about the rider, and the next ride with "Leave in {n}
/// minutes to be on time".
class RideCompleteScreen extends StatefulWidget {
  const RideCompleteScreen({super.key, required this.ride});

  final DriverRide ride;

  @override
  State<RideCompleteScreen> createState() => _RideCompleteScreenState();
}

class _RideCompleteScreenState extends State<RideCompleteScreen> {
  late DriverRide _ride = widget.ride;
  late final Set<String> _flags = {...widget.ride.driverFlags};
  DriverRide? _next;
  bool _asked = false;
  bool _marking = false;
  Timer? _tick;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    _loadNext();
    final every = AppScope.of(context).tickEvery;
    if (every != null) {
      // "Leave in {n} minutes" counts down; a minute is fine enough.
      _tick = Timer.periodic(every * 30, (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _loadNext() async {
    try {
      final run = await AppScope.of(context).api.run(from: _ride.date);
      if (mounted) setState(() => _next = nextAfter(_ride, run.rides));
    } on ApiException {
      // The next ride card is a nicety.
    }
  }

  Future<void> _mark(PaymentMark mark) async {
    if (_marking) return;
    setState(() => _marking = true);
    try {
      final r = await AppScope.of(context).api.markPayment(_ride.id, mark);
      if (mounted) setState(() => _ride = r);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, rideErrorMessage(e));
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  Future<void> _toggleFlag(String key, bool on) async {
    setState(() {
      if (key == 'all_good' && on) _flags.clear();
      if (key != 'all_good' && on) _flags.remove('all_good');
      on ? _flags.add(key) : _flags.remove(key);
    });
    try {
      final r = await AppScope.of(context).api.flag(_ride.id, _flags.toList());
      if (mounted) setState(() => _ride = r);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, rideErrorMessage(e));
    }
  }

  Future<void> _report() async {
    final text = TextEditingController();
    final sent = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('report.dialog'),
        backgroundColor: AppColors.cardRaised,
        title: const Text('Report a problem'),
        content: TextField(
          key: const Key('report.text'),
          controller: text,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'What happened on this ride?'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(key: const Key('report.send'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Send')),
        ],
      ),
    );
    text.dispose();
    if (sent == true && mounted) showInfo(context, 'Thanks. Support will get back to you.');
  }

  void _backToRun() => Navigator.of(context).popUntil((r) => r.isFirst);

  @override
  Widget build(BuildContext context) {
    final r = _ride;
    final first = r.rider.firstName;
    final now = AppScope.of(context).clock.now();
    final next = _next;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            FlowHeader(onBack: _backToRun),
            Expanded(
              child: ListView(
                key: const Key('complete.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Semantics(header: true, child: Text('Ride complete', style: AppText.display(28))),
                  const SizedBox(height: 4),
                  Text('$first dropped at ${formatClock(r.completedAt ?? now)}',
                      key: const Key('complete.dropped'), style: AppText.body(14, color: AppColors.muted)),
                  const SizedBox(height: 16),
                  CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Expanded(child: Text('Collect from $first', style: AppText.body(15, weight: FontWeight.w600))),
                            Text('₹${r.fare}', key: const Key('complete.fare'), style: AppText.display(30)),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text('They usually pay by ${r.usualPayment == PaymentMethod.cash ? 'cash' : 'UPI'}',
                            style: AppText.body(13, color: AppColors.muted)),
                        const SizedBox(height: 12),
                        for (final mark in PaymentMark.values) ...[
                          _markButton(mark, r.driverPaidMark == mark),
                          const SizedBox(height: 8),
                        ],
                        if (r.riderPaidMark != null)
                          Text('$first says they paid by ${r.riderPaidMark == PaymentMethod.cash ? 'cash' : 'UPI'}.',
                              key: const Key('complete.riderMark'), style: AppText.body(13, color: AppColors.green)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text('Anything to flag about the rider?', style: AppText.body(15, weight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (key, label) in riderFlags)
                        FilterChip(
                          key: Key('complete.flag.$key'),
                          label: Text(label),
                          selected: _flags.contains(key),
                          onSelected: (on) => _toggleFlag(key, on),
                        ),
                    ],
                  ),
                  Align(alignment: Alignment.centerLeft, child: LinkButton(label: 'Report a problem', onPressed: _report)),
                  if (next != null) ...[
                    const SizedBox(height: 12),
                    _nextCard(next, now),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                children: [
                  if (next != null) ...[
                    PrimaryButton(label: 'Navigate to next pickup', onPressed: () => navigateTo(context, next.pickup)),
                    const SizedBox(height: 10),
                  ],
                  OutlineButtonBox(label: "Back to today's run", height: 52, onPressed: _backToRun),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _markButton(PaymentMark mark, bool on) {
    return Semantics(
      button: true,
      selected: on,
      label: mark.label,
      excludeSemantics: true,
      child: KeyedSubtree(
        key: labelKey(mark.label),
        child: Material(
          color: on ? AppColors.greenDark : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: on ? AppColors.green : AppColors.line, width: on ? 2 : 1),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _marking ? null : () => _mark(mark),
            child: SizedBox(
              height: 48,
              width: double.infinity,
              child: Center(
                child: Text(mark.label, style: AppText.body(15, weight: FontWeight.w600, color: on ? AppColors.green : AppColors.ink)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _nextCard(DriverRide next, DateTime now) {
    final km = roadKmBetween(_ride.drop, next.pickup);
    final mins = driveMinutes(km, next.vehicleType);
    final leaveIn = minutesUntil(next.pickupAt.subtract(Duration(minutes: mins)), now);
    return CardBox(
      key: const Key('complete.next'),
      color: AppColors.cardRaised,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('Next · ${formatClock(next.pickupAt)}', style: AppText.body(15, weight: FontWeight.w600, color: AppColors.yellow))),
              Text('${km.toStringAsFixed(1)} km · about $mins min', style: AppText.body(13, color: AppColors.muted)),
            ],
          ),
          const SizedBox(height: 6),
          Text('${next.rider.firstName} · ${rideRoute(next)}', style: AppText.body(14)),
          const SizedBox(height: 6),
          Text('Leave in $leaveIn ${leaveIn == 1 ? 'minute' : 'minutes'} to be on time',
              key: const Key('complete.leaveIn'), style: AppText.body(13, color: AppColors.muted)),
        ],
      ),
    );
  }
}
