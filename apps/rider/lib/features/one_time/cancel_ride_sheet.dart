import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// Why a rider cancels once the driver has arrived (the reason is sent as
/// its words). Keys: `reason.{code}`.
const cancelReasons = <(String, String)>[
  ('plans_changed', 'My plans changed'),
  ('driver_asked', 'The driver asked me to cancel'),
  ('wrong_pickup', 'Wrong pickup point'),
  ('found_another', 'I found another ride'),
  ('other', 'Something else'),
];

/// Opens [CancelRideSheet] for one-time ride [ride]. Returns the cancelled
/// ride, or null when the rider kept it.
Future<Ride?> showCancelRideSheet(BuildContext context, Ride ride) {
  return showModalBottomSheet<Ride>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (_) => CancelRideSheet(ride: ride),
  );
}

/// Cancelling a one-time ride (ride.cancel): free while searching and until
/// the driver arrives; after that a reason is needed and the driver is
/// told. Later rides can be cancelled until 1 hour before pickup. The sheet
/// sends the cancel itself and closes with the cancelled ride.
class CancelRideSheet extends StatefulWidget {
  const CancelRideSheet({super.key, required this.ride});

  final Ride ride;

  @override
  State<CancelRideSheet> createState() => _CancelRideSheetState();
}

class _CancelRideSheetState extends State<CancelRideSheet> {
  late bool _needsReason = widget.ride.cancelNeedsReason;
  String? _reason;
  bool _sending = false;
  String? _error;

  Ride get ride => widget.ride;

  Future<void> _cancel() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final reason = _reason == null ? null : cancelReasons.firstWhere((r) => r.$1 == _reason).$2;
    try {
      final r = await AppScope.of(context).api.cancelRide(ride.id, reason: reason);
      if (mounted) Navigator.of(context).pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        // The driver arrived meanwhile: ask for a reason.
        if (e.code == 'reason_required') _needsReason = true;
        _error = e.message;
      });
    }
  }

  (String, String, String) get _copy {
    final first = ride.driverFirstName;
    if (_needsReason) {
      return ('Cancel this ride?', '$first has arrived. Tell us why you\'re cancelling; $first will be told.', 'Cancel ride');
    }
    if (ride.status == RideStatus.needsDriver) {
      return ride.bookedForLater
          ? ('Cancel this booking?', "It's free. Drivers stop seeing your request.", 'Cancel booking')
          : ('Cancel this search?', "It's free. Drivers stop seeing your request.", 'Cancel search');
    }
    if (ride.status == RideStatus.assigned) {
      return ('Cancel this booking?', "It's free until 1 hour before pickup. We'll tell $first.", 'Cancel booking');
    }
    return ('Cancel this ride?', "It's free until $first arrives. We'll tell $first.", 'Cancel ride');
  }

  @override
  Widget build(BuildContext context) {
    final (title, body, action) = _copy;
    final ready = !_needsReason || _reason != null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(header: true, child: Text(title, style: AppText.display(22))),
            const SizedBox(height: 8),
            Text(body, key: const Key('cancel.body'), style: AppText.body(14, color: AppColors.muted, height: 1.45)),
            if (_needsReason) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (code, label) in cancelReasons)
                    ChoiceChip(
                      key: Key('reason.$code'),
                      label: Text(label),
                      selected: _reason == code,
                      onSelected: _sending ? null : (on) => setState(() => _reason = on ? code : null),
                    ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, key: const Key('cancel.error'), style: AppText.body(13, color: AppColors.red)),
            ],
            const SizedBox(height: 18),
            PrimaryButton(
              label: action,
              color: AppColors.red,
              loading: _sending,
              onPressed: ready ? _cancel : null,
            ),
            const SizedBox(height: 8),
            OutlineButtonBox(
              label: ride.status == RideStatus.needsDriver ? 'Keep searching' : 'Keep ride',
              height: 48,
              onPressed: _sending ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}
