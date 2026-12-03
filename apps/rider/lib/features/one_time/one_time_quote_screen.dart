import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/fares.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/map_preview.dart';
import '../../ui/ride_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../commute_setup/ride_type_screen.dart' show rideTypeIcon;
import 'finding_driver_screen.dart';

/// R6.2 Choose a ride: the route ("{km} km · about {n} min"), one row per
/// ride type with its fare and, for now, how far the nearest available
/// driver is ("{n} min away", or "None nearby", which can't be booked now);
/// "Pay the driver directly · {UPI or Cash}" with Change; "Book {type}" (now)
/// or "Book {type} for {day} {time}" (later), which opens R6.3.
///
/// Closes with R6.3's [FindingResult] (a ride found now, or back to Home);
/// "Try another ride type" brings the rider back here.
class OneTimeQuoteScreen extends StatefulWidget {
  const OneTimeQuoteScreen({super.key, required this.pickup, required this.drop, this.pickupAt});

  final Place pickup;
  final Place drop;

  /// Null: now.
  final DateTime? pickupAt;

  @override
  State<OneTimeQuoteScreen> createState() => _OneTimeQuoteScreenState();
}

class _OneTimeQuoteScreenState extends State<OneTimeQuoteScreen> {
  Future<OneTimeQuote>? _quote;
  OneTimeQuote? _last;
  RideType? _type;
  PaymentMethod _payment = PaymentMethod.upi;
  bool _booking = false;
  String? _error;

  bool get _later => widget.pickupAt != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_quote == null) _load();
  }

  void _load() {
    final next = AppScope.of(context).api.oneTimeQuote(pickup: widget.pickup, drop: widget.drop, pickupAt: widget.pickupAt);
    _quote = next;
    next.then((q) {
      if (!mounted) return;
      setState(() {
        _last = q;
        final current = _type == null ? null : q.option(_type!);
        if (current == null || !current.available) _type = _defaultType(q);
      });
    }, onError: (Object _) {});
  }

  void _reload() {
    if (!mounted) return;
    setState(_load);
  }

  /// Auto when it can be booked (the running example), else the first that can.
  static RideType? _defaultType(OneTimeQuote q) {
    final auto = q.option(RideType.auto);
    if (auto != null && auto.available) return RideType.auto;
    return q.rideTypes.where((o) => o.available).firstOrNull?.type;
  }

  Future<void> _changePayment() async {
    final picked = await showModalBottomSheet<PaymentMethod>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in PaymentMethod.values)
              ListTile(
                key: Key('payment.${m.name}'),
                title: Text(m.label, style: AppText.body(15, weight: FontWeight.w600)),
                trailing: m == _payment ? const AppIcon(AppIcons.check, color: AppColors.green) : null,
                onTap: () => Navigator.of(context).pop(m),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _payment = picked);
  }

  Future<void> _book() async {
    final type = _type;
    if (type == null || _booking) return;
    setState(() {
      _booking = true;
      _error = null;
    });
    final api = AppScope.of(context).api;
    final Ride ride;
    try {
      ride = await api.bookOneTime(
        pickup: widget.pickup,
        drop: widget.drop,
        pickupAt: widget.pickupAt,
        rideType: type,
        payment: _payment,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _booking = false;
        _error = e.message;
      });
      // Nobody near any more: show the rows as they are now.
      if (e.code == 'none_nearby') _reload();
      return;
    }
    if (!mounted) return;
    setState(() => _booking = false);
    final res = await Navigator.of(context).push<FindingResult>(
      MaterialPageRoute(builder: (_) => FindingDriverScreen(ride: ride)),
    );
    if (!mounted) return;
    if (res != null) {
      Navigator.of(context).pop(res);
    } else {
      // "Try another ride type": the rows as they are now.
      _reload();
    }
  }

  String _bookLabel(RideType type) {
    final at = widget.pickupAt;
    if (at == null) return 'Book ${type.label}';
    return 'Book ${type.label} for ${weekdayShort(at.weekday)} ${formatTime(at.hour * 60 + at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final q = _last;
    final type = _type;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FlowHeader(label: 'One-time ride'),
            const ScreenTitle('Choose a ride'),
            Expanded(
              child: FutureBuilder<OneTimeQuote>(
                future: _quote,
                builder: (context, snap) {
                  if (q == null) {
                    if (snap.hasError) return _loadError(snap.error);
                    return const Center(child: CircularProgressIndicator(color: AppColors.green));
                  }
                  return ListView(
                    key: const Key('quote.list'),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      _map(q),
                      const SizedBox(height: 14),
                      for (final o in q.rideTypes) ...[
                        _row(o),
                        const SizedBox(height: 8),
                      ],
                      const SizedBox(height: 8),
                      CardBox(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text('Pay the driver directly · ${_payment.label}',
                                      key: const Key('quote.payment'), style: AppText.body(15, weight: FontWeight.w600)),
                                ),
                                LinkButton(label: 'Change', height: 36, onPressed: _changePayment),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text('Pay this fare to your driver at the end of the ride.',
                                style: AppText.body(13, color: AppColors.muted, height: 1.4)),
                          ],
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(_error!, key: const Key('quote.error'), style: AppText.body(13, color: AppColors.red)),
                      ],
                    ],
                  );
                },
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(
                  label: type == null ? (q == null ? 'Book' : 'No ride available now') : _bookLabel(type),
                  loading: _booking,
                  onPressed: type == null || q == null || !(q.option(type)?.available ?? false) ? null : _book,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadError(Object? error) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error is ApiException ? error.message : 'Something went wrong. Try again.',
                key: const Key('quote.loadError'),
                textAlign: TextAlign.center,
                style: AppText.body(15, color: AppColors.muted, height: 1.45),
              ),
              const SizedBox(height: 12),
              OutlineButtonBox(label: 'Retry', expand: false, onPressed: _reload),
            ],
          ),
        ),
      );

  Widget _map(OneTimeQuote q) {
    final label = '${q.distanceKm.toStringAsFixed(1)} km · about ${q.tripMinutes} min';
    return RideMap(
      pickup: widget.pickup,
      drop: widget.drop,
      height: 140,
      label: label,
      fallback: RouteMapPreview(label: label, height: 140),
    );
  }

  /// "Auto" / "6 min away · up to 3" / ₹91; "None nearby" can't be picked now.
  Widget _row(OneTimeOption o) {
    final selected = o.type == _type;
    final line = _later
        ? o.seatsLine
        : (o.noneNearby || o.minAway == null ? 'None nearby' : '${o.minAway} min away · ${o.seatsLine}');
    final enabled = o.available;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: '${o.type.label}, $line, ${formatRupees(o.fare)}',
      excludeSemantics: true,
      child: Material(
        color: selected ? AppColors.greenTint : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: selected ? AppColors.green : AppColors.cardBorder, width: selected ? 2 : 1),
        ),
        child: InkWell(
          key: Key('rideType.${o.type.configKey}'),
          borderRadius: BorderRadius.circular(14),
          onTap: enabled ? () => setState(() => _type = o.type) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 48,
                  child: Center(child: AppIcon(rideTypeIcon(o.type), size: 44, color: enabled ? AppColors.ink : AppColors.outline)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(o.type.label, style: AppText.body(15, weight: FontWeight.w600, color: enabled ? AppColors.ink : AppColors.muted)),
                      const SizedBox(height: 2),
                      Text(line,
                          key: Key('rideType.${o.type.configKey}.line'),
                          style: AppText.body(13, color: !_later && o.noneNearby ? AppColors.orangeText : AppColors.muted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(formatRupees(o.fare),
                    key: Key('rideType.${o.type.configKey}.fare'),
                    style: AppText.display(20, letterSpacing: 0).copyWith(color: enabled ? AppColors.ink : AppColors.muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
