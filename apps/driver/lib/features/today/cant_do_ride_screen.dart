import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import 'run_format.dart';

/// D3.5 Can't do this ride: only this one ride moves to another driver.
/// An optional reason, what happens next, and Give up this ride / Keep it.
/// Pops with the ride (now `needs_driver`) once given up, else null.
class CantDoRideScreen extends StatefulWidget {
  const CantDoRideScreen({super.key, required this.ride});

  final DriverRide ride;

  @override
  State<CantDoRideScreen> createState() => _CantDoRideScreenState();
}

class _CantDoRideScreenState extends State<CantDoRideScreen> {
  String? _reason;
  bool _busy = false;

  DriverRide get ride => widget.ride;

  Future<void> _giveUp() async {
    if (_busy) return;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    try {
      final r = await AppScope.of(context).api.cantMakeIt(ride.id, reason: _reason);
      if (mounted) navigator.pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showInfo(context, rideErrorMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final first = ride.rider.firstName;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(),
            Expanded(
              child: ListView(
                key: const Key('cantDo.list'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Semantics(header: true, child: Text("Can't do this ride?", style: AppText.display(28))),
                  const SizedBox(height: 8),
                  Text(
                    'Only this one ride moves to another driver. Your other rides with $first stay yours.',
                    style: AppText.body(15, color: AppColors.muted, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  CardBox(
                    key: const Key('cantDo.ride'),
                    child: Row(
                      children: [
                        Avatar(ride.rider.initials, size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('$first · ${rideWhen(ride)}', style: AppText.body(15, weight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              Text(rideRoute(ride), style: AppText.body(13, color: AppColors.muted)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text('Why? (optional)', style: AppText.body(15, weight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (key, label) in giveUpReasons)
                        ChoiceChip(
                          key: Key('cantDo.reason.$key'),
                          label: Text(label),
                          selected: _reason == key,
                          onSelected: (on) => setState(() => _reason = on ? key : null),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text('What happens', style: AppText.body(15, weight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  for (final line in [
                    'We offer the ride to other drivers straight away and tell $first.',
                    'The sooner you tell us, the more likely they still get a ride.',
                    'A whole day off? Use Take time off in Your week instead.',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('•  ', style: AppText.body(14, color: AppColors.muted)),
                          Expanded(child: Text(line, style: AppText.body(14, color: AppColors.muted, height: 1.4))),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                children: [
                  DangerOutlineButton(label: 'Give up this ride', loading: _busy, onPressed: _giveUp),
                  const SizedBox(height: 10),
                  OutlineButtonBox(label: 'Keep it', height: 52, onPressed: () => Navigator.of(context).pop()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
