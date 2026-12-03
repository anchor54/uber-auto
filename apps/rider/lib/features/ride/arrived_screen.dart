import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_scope.dart';
import '../../core/fares.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../commute_setup/setup_controller.dart';
import '../commute_setup/setup_screen.dart';
import 'ride_format.dart';

/// R2.4 Arrived, pay and rate. Paying and rating are optional: Done goes
/// back either way, and both can be done later.
///
/// A one-time ride (R6.6) reads "You've arrived", "{drop-off} · {time}",
/// "How was your ride with {driver}?" and adds the card "Take this ride
/// often? Make it a weekly ride with a regular driver", which opens
/// regular-ride setup filled in with this pickup, drop-off, type and time.
class ArrivedScreen extends StatefulWidget {
  const ArrivedScreen({super.key, required this.ride, this.next});

  final Ride ride;

  /// The next ride, if the caller has it; else the screen reads it.
  final Ride? next;

  @override
  State<ArrivedScreen> createState() => _ArrivedScreenState();
}

class _ArrivedScreenState extends State<ArrivedScreen> {
  late Ride _ride = widget.ride;
  late PaymentMethod? _paid = widget.ride.riderPaidMark;
  late int _stars = widget.ride.riderStars ?? 0;
  late final Set<String> _tags = {...widget.ride.riderTags};
  final _note = TextEditingController();
  bool _saving = false;
  bool _paying = false;
  String? _error;
  Ride? _next;
  bool _nextAsked = false;

  Ride get ride => _ride;
  bool get _rated => _ride.rated;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_nextAsked && widget.next == null) {
      _nextAsked = true;
      _loadNext();
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _loadNext() async {
    final scope = AppScope.of(context);
    final next = await loadNextRide(scope.api, widget.ride, scope.clock.now());
    if (mounted && next != null) setState(() => _next = next);
  }

  Future<void> _markPaid(PaymentMethod m) async {
    if (_paying) return;
    final before = _paid;
    setState(() {
      _paid = m;
      _paying = true;
      _error = null;
    });
    try {
      final r = await AppScope.of(context).api.markPaid(ride.id, m);
      if (mounted) setState(() => _ride = r);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _paid = before;
          _error = e.message;
        });
      }
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  Future<void> _done() async {
    if (_stars > 0 && !_rated) {
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        final r = await AppScope.of(context).api.rate(ride.id, stars: _stars, tags: _tags.toList(), note: _note.text);
        _ride = r;
      } on ApiException catch (e) {
        if (e.code != 'already_rated') {
          if (mounted) {
            setState(() {
              _saving = false;
              _error = e.message;
            });
          }
          return;
        }
      }
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// R6.6's card: R1.2 filled in from the ride (or the server's
  /// `make_it_weekly`): this pickup, drop-off, ride type, weekday and time.
  void _makeItWeekly() {
    final w = ride.makeItWeekly;
    final today = dateOnly(AppScope.of(context).clock.now());
    final at = ride.pickupAt;
    final minute = w?.pickupTime ?? (at.hour * 60 + at.minute);
    final setup = CommuteSetup(today: today)
      ..pickup = w?.pickup ?? ride.pickup
      ..drop = w?.drop ?? ride.drop
      ..rideType = w?.rideType ?? ride.rideType
      ..usualPayment = ride.usualPayment
      ..repeat = CommuteRepeat.chosenDays
      ..chosenDays = {w?.weekday ?? at.weekday}
      ..time = minute - minute % 5
      ..returnTrip = false;
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NewCommuteScreen(setup: setup)));
  }

  Future<void> _reportProblem() async {
    final text = TextEditingController();
    final sent = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('report.dialog'),
        title: const Text('Report a problem'),
        content: TextField(
          key: const Key('report.text'),
          controller: text,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'What went wrong with this ride?'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(key: const Key('report.send'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Send')),
        ],
      ),
    );
    text.dispose();
    if (sent == true && mounted) showInfo(context, "Thanks. Support will get back to you.");
  }

  String? get _payStatus {
    if (_paid == null) return null;
    final first = ride.driverFirstName;
    final you = _paid == PaymentMethod.upi ? 'You paid by UPI.' : 'You paid in cash.';
    return switch (ride.paymentStatus) {
      PaymentStatus.paid => '$you $first marked it received.',
      PaymentStatus.disputed || PaymentStatus.unpaid => "$you $first says it isn't paid yet.",
      _ => you,
    };
  }

  @override
  Widget build(BuildContext context) {
    final driver = ride.driver;
    final first = ride.driverFirstName;
    final now = AppScope.of(context).clock.now();
    final next = widget.next ?? _next;
    final dropped = ride.completedAt;
    final status = _payStatus;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FlowHeader(label: 'Ride complete'),
            Expanded(
              child: ListView(
                key: const Key('ride.arrived'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Text(ride.isOneTime ? "You've arrived" : (ride.direction == RideDirection.returnLeg ? "You're home" : "You're there"),
                      key: const Key('arrived.title'), style: AppText.display(26)),
                  const SizedBox(height: 4),
                  Text(
                      ride.isOneTime
                          ? '${ride.drop.title} · ${clockTime(dropped ?? now)}'
                          : (dropped == null ? ride.drop.display : 'Dropped at ${clockTime(dropped)}'),
                      key: const Key('arrived.dropped'),
                      style: AppText.body(14, color: AppColors.muted)),
                  const SizedBox(height: 14),
                  CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PriceRow(
                          label: 'Pay $first directly',
                          labelStyle: AppText.body(15, weight: FontWeight.w600),
                          price: formatRupees(ride.fare),
                          priceKey: const Key('pay.fare'),
                        ),
                        if (driver != null && driver.upiId.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text('UPI · ${driver.upiId}', key: const Key('pay.upiId'), style: AppText.body(14)),
                              ),
                              LinkButton(
                                key: const Key('pay.copyUpi'),
                                label: 'Copy',
                                height: 32,
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: driver.upiId));
                                  showInfo(context, 'UPI ID copied');
                                },
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(child: _payButton('pay.upi', 'Paid by UPI', PaymentMethod.upi)),
                            const SizedBox(width: 8),
                            Expanded(child: _payButton('pay.cash', 'Paid in cash', PaymentMethod.cash)),
                          ],
                        ),
                        if (status != null) ...[
                          const SizedBox(height: 8),
                          Text(status, key: const Key('pay.status'), style: AppText.body(13, color: AppColors.muted)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(ride.isOneTime ? 'How was your ride with $first?' : "How was today's ride with $first?",
                      style: AppText.body(15, weight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      for (var i = 1; i <= 5; i++)
                        IconButton(
                          key: Key('star_$i'),
                          tooltip: '$i star${i == 1 ? '' : 's'}',
                          onPressed: _rated ? null : () => setState(() => _stars = i),
                          icon: AppIcon(i <= _stars ? AppIcons.starFilled : AppIcons.star,
                              size: 34, color: i <= _stars ? AppColors.yellow : AppColors.outline),
                        ),
                    ],
                  ),
                  if (_rated)
                    Text('Thanks for rating this ride.', key: const Key('rate.thanks'), style: AppText.body(13, color: AppColors.muted))
                  else ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (key, label) in rideTags)
                          FilterChip(
                            key: Key('rate.tag.$key'),
                            label: Text(label),
                            selected: _tags.contains(key),
                            onSelected: (on) => setState(() => on ? _tags.add(key) : _tags.remove(key)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: labelKey('Note for $first'),
                      controller: _note,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: 'Note for $first',
                        filled: true,
                        fillColor: AppColors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(_error!, key: const Key('arrived.error'), style: AppText.body(13, color: AppColors.red)),
                  ],
                  if (next != null) ...[
                    const SizedBox(height: 16),
                    Text('Next ride', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
                    const SizedBox(height: 4),
                    Text(nextRideLine(next, now), key: const Key('ride.nextLeg'), style: AppText.body(14)),
                  ],
                  if (ride.isOneTime) ...[
                    const SizedBox(height: 16),
                    _weeklyCard(),
                  ],
                ],
              ),
            ),
            BottomActions(
              children: [
                PrimaryButton(key: const Key('rate.done'), label: 'Done', loading: _saving, onPressed: _done),
                const SizedBox(height: 4),
                LinkButton(label: 'Report a problem with this ride', onPressed: _reportProblem, size: 13, height: 40),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _weeklyCard() {
    return Semantics(
      button: true,
      label: 'Take this ride often? Make it a weekly ride with a regular driver',
      child: Material(
        color: AppColors.greenTint,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: const Key('arrived.makeItWeekly'),
          borderRadius: BorderRadius.circular(16),
          onTap: _makeItWeekly,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const AppIcon(AppIcons.repeat, color: AppColors.green),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Take this ride often?', style: AppText.body(15, weight: FontWeight.w600, color: AppColors.greenDark)),
                      const SizedBox(height: 2),
                      Text('Make it a weekly ride with a regular driver',
                          style: AppText.body(13, color: AppColors.greenDark, height: 1.4)),
                    ],
                  ),
                ),
                const AppIcon(AppIcons.chevronRight, size: 18, color: AppColors.green),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _payButton(String key, String label, PaymentMethod m) {
    final on = _paid == m;
    return Semantics(
      selected: on,
      button: true,
      label: label,
      excludeSemantics: true,
      child: KeyedSubtree(
        key: Key(key),
        child: GestureDetector(
          key: labelKey(label),
          onTap: () => _markPaid(m),
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              color: on ? AppColors.greenTint : AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: on ? AppColors.green : AppColors.line, width: on ? 2 : 1),
            ),
            alignment: Alignment.center,
            child: Text(label, style: AppText.body(14, weight: on ? FontWeight.w600 : FontWeight.w500)),
          ),
        ),
      ),
    );
  }
}
