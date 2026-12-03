import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// D4.3's stop confirm: "From now on {rider}'s {weekday} rides go to another
/// driver. Your other days with {rider} stay." with the rides that will be
/// re-offered (slot.release.preview); "Stop {weekday}s" (orange) releases
/// the slot at once (slot.release) and pops with the [SlotRelease]; "Keep"
/// pops with nothing.
class ReleaseSlotScreen extends StatefulWidget {
  const ReleaseSlotScreen({super.key, required this.slot});

  final RegularSlot slot;

  @override
  State<ReleaseSlotScreen> createState() => _ReleaseSlotScreenState();
}

class _ReleaseSlotScreenState extends State<ReleaseSlotScreen> {
  Future<SlotReleasePreview>? _preview;
  bool _busy = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _preview ??= AppScope.of(context).api.releaseSlotPreview(widget.slot.slotId);
  }

  Future<void> _stop() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await AppScope.of(context).api.releaseSlot(widget.slot.slotId);
      if (mounted) Navigator.of(context).pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.slot;
    final rider = s.riderFirstName;
    final day = weekdayLong(s.weekday);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(label: 'Your regular days'),
            Expanded(
              child: ListView(
                key: const Key('release.list'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  Semantics(
                    header: true,
                    child: Text('Stop driving $rider on ${weekdayPlural(s.weekday)}?', style: AppText.display(26)),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "From now on $rider's $day rides go to another driver. Your other days with $rider stay.",
                    key: const Key('release.message'),
                    style: AppText.body(15, height: 1.45),
                  ),
                  const SizedBox(height: 16),
                  FutureBuilder<SlotReleasePreview>(
                    future: _preview,
                    builder: (context, snap) {
                      if (snap.hasError) {
                        final e = snap.error;
                        return Text(e is ApiException ? e.message : 'Something went wrong.',
                            key: const Key('release.error'), style: AppText.body(14, color: AppColors.orange));
                      }
                      final p = snap.data;
                      if (p == null) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator(color: AppColors.yellow)),
                        );
                      }
                      final n = p.rides.length;
                      return CardBox(
                        key: const Key('release.rides'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              n == 0
                                  ? 'No $day rides are booked yet.'
                                  : '$n ${n == 1 ? 'ride goes' : 'rides go'} to a new $day driver',
                              style: AppText.body(15, weight: FontWeight.w600),
                            ),
                            for (final r in p.rides) ...[
                              const SizedBox(height: 6),
                              Text('${formatDate(r.date)} · ${formatClock(r.pickupAt)}', style: AppText.body(14, color: AppColors.muted)),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, key: const Key('release.failed'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange)),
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
                    label: 'Stop ${weekdayPlural(s.weekday)}',
                    color: AppColors.orange,
                    textColor: AppColors.onYellow,
                    loading: _busy,
                    onPressed: _stop,
                  ),
                  const SizedBox(height: 10),
                  OutlineButtonBox(label: 'Keep', height: 54, onPressed: _busy ? null : () => Navigator.of(context).pop()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
