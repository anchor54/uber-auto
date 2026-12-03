import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../today/run_format.dart';
import 'one_time_controller.dart';

/// D6.2 Ride complete for a one-time ride: the green tick, "Ride complete",
/// "One-time ride · the rider pays you directly"; "Collect from the rider"
/// ₹{fare}, "Ask them to pay by UPI to {UPI ID} or in cash.", Received by
/// UPI / Received in cash / Not paid yet (changeable until midnight);
/// "One-time rides today {n} · ₹{amount} received", "Commission ₹0"; the next
/// regular ride (yellow border) with "Requests stop at {time}"; the switch
/// "Keep taking one-time rides"; "Back to today's run".
class OneTimeSummaryScreen extends StatefulWidget {
  const OneTimeSummaryScreen({super.key, required this.ride});

  final DriverRide ride;

  @override
  State<OneTimeSummaryScreen> createState() => _OneTimeSummaryScreenState();
}

class _OneTimeSummaryScreenState extends State<OneTimeSummaryScreen> {
  late DriverRide _ride = widget.ride;
  OneTimeStatus? _status;
  String? _upi;
  bool _asked = false;
  bool _marking = false;
  bool _switching = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    _loadStatus();
    _loadUpi();
  }

  Future<void> _loadStatus() async {
    try {
      final s = await AppScope.of(context).api.oneTimeRequests();
      if (!mounted) return;
      OneTimeController.of(AppScope.of(context).api)?.take(s);
      setState(() => _status = s);
    } on ApiException {
      // The totals are a nicety.
    }
  }

  Future<void> _loadUpi() async {
    try {
      final d = await AppScope.of(context).api.me();
      if (mounted) setState(() => _upi = d.upiId);
    } on ApiException {
      // "Ask them to pay by UPI or in cash." without the ID.
    }
  }

  Future<void> _mark(PaymentMark mark) async {
    if (_marking) return;
    setState(() => _marking = true);
    try {
      final r = await AppScope.of(context).api.markPayment(_ride.id, mark);
      if (mounted) setState(() => _ride = r);
      await _loadStatus();
    } on ApiException catch (e) {
      if (mounted) showInfo(context, rideErrorMessage(e));
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  Future<void> _keep(bool on) async {
    if (_switching) return;
    setState(() => _switching = true);
    final api = AppScope.of(context).api;
    try {
      final c = OneTimeController.of(api);
      final s = c != null ? await c.set(on) : await api.setOneTimeRequests(on);
      if (mounted) setState(() => _status = s);
    } on ApiException catch (e) {
      if (mounted) showInfo(context, e.message);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  void _backToRun() => Navigator.of(context).popUntil((r) => r.isFirst);

  @override
  Widget build(BuildContext context) {
    final r = _ride;
    final s = _status;
    final upi = _upi;
    final next = s?.nextRegular;
    final stop = s?.requestsStopAt;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            FlowHeader(onBack: _backToRun),
            Expanded(
              child: ListView(
                key: const Key('summary.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  const Align(alignment: Alignment.centerLeft, child: Icon(Icons.check_circle, color: AppColors.green, size: 40)),
                  const SizedBox(height: 8),
                  Semantics(header: true, child: Text('Ride complete', style: AppText.display(28))),
                  const SizedBox(height: 4),
                  Text('One-time ride · the rider pays you directly', style: AppText.body(14, color: AppColors.muted)),
                  const SizedBox(height: 16),
                  CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Expanded(child: Text('Collect from the rider', style: AppText.body(15, weight: FontWeight.w600))),
                            Text('₹${r.fare}', key: const Key('summary.fare'), style: AppText.display(30)),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          upi == null || upi.isEmpty ? 'Ask them to pay by UPI or in cash.' : 'Ask them to pay by UPI to $upi or in cash.',
                          key: const Key('summary.ask'),
                          style: AppText.body(13, color: AppColors.muted, height: 1.4),
                        ),
                        const SizedBox(height: 12),
                        for (final mark in PaymentMark.values) ...[
                          _markButton(mark, r.driverPaidMark == mark),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  CardBox(
                    child: Column(
                      children: [
                        SummaryRow(
                          'One-time rides today ${s?.today.count ?? 1} · ₹${s?.today.received ?? 0} received',
                          '',
                          key: const Key('summary.today'),
                        ),
                        SummaryRow('Commission ₹${s?.commission ?? 0}', '', key: const Key('summary.commission')),
                      ],
                    ),
                  ),
                  if (next != null) ...[
                    const SizedBox(height: 12),
                    CardBox(
                      key: const Key('summary.next'),
                      color: AppColors.cardRaised,
                      border: Border.all(color: AppColors.yellow, width: 1.5),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Next regular ride · ${formatClock(next.pickupAt)}',
                              style: AppText.body(15, weight: FontWeight.w600, color: AppColors.yellow)),
                          const SizedBox(height: 6),
                          Text('${next.rider} · ${next.from} → ${next.to}', style: AppText.body(14)),
                          const SizedBox(height: 6),
                          Text(
                            [
                              if (next.distanceKm != null) "You're ${next.distanceKm!.toStringAsFixed(1)} km from the pickup.",
                              if (stop != null) 'Requests stop at ${formatClock(stop)}.',
                            ].join(' '),
                            key: const Key('summary.stop'),
                            style: AppText.body(13, color: AppColors.muted, height: 1.4),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  CardBox(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Keep taking one-time rides', style: AppText.body(15, weight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              Text(
                                next == null
                                    ? 'Only rides that end in time for your next regular ride'
                                    : 'Only rides that end in time for ${next.rider} at ${formatClock(next.pickupAt)}',
                                style: AppText.body(13, color: AppColors.muted, height: 1.4),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('summary.keep'),
                          value: s?.open ?? false,
                          activeTrackColor: AppColors.green,
                          onChanged: s == null || _switching ? null : _keep,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: OutlineButtonBox(label: "Back to today's run", height: 52, onPressed: _backToRun),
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
}
