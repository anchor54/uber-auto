import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../ui/route_map.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../today/navigate_screen.dart';

/// D6.1 Ride request (now), full screen while it rings: the map strip, the
/// chip "One-time ride · now · {type}", a ring counting down from 30
/// ("{n} seconds left to say you're interested"), ₹{fare} with "You keep all
/// of it", the pickup ("Pickup {km} km · {n} min away") and the trip ("Trip
/// {km} km · about {n} min"), the note, and "Not for me" / "I'm interested"
/// (then "Interested · waiting").
///
/// When the ring ends it reads the offer: picked → Pickup (D3.2) opens
/// straight away; another driver → "This one went to another driver.";
/// not interested → it closes. Interest after the ring is 409 offer_closed.
class OneTimeRequestCard extends StatefulWidget {
  const OneTimeRequestCard({super.key, required this.offer});

  final Offer offer;

  @override
  State<OneTimeRequestCard> createState() => _OneTimeRequestCardState();
}

class _OneTimeRequestCardState extends State<OneTimeRequestCard> {
  late Offer _offer = widget.offer;
  Timer? _tick;
  StreamSubscription<String>? _pushes;
  bool _started = false;
  bool _busy = false;
  bool _checking = false;
  bool _done = false;

  /// "This one went to another driver." (or the window closed with no pick).
  String? _outcome;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    final every = scope.tickEvery;
    if (every != null) _tick = Timer.periodic(every, (_) => _onTick());
    _pushes = scope.api.pushes.where((k) => k == 'offer_won' || k == 'offer_lost').listen((_) => _check());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _pushes?.cancel();
    super.dispose();
  }

  int get _window => _offer.windowSeconds ?? _offer.expiresAt.difference(_offer.openedAt).inSeconds;

  int _left(DateTime now) {
    final s = _offer.closesAt.difference(now).inSeconds;
    return s < 0 ? 0 : (s > _window ? _window : s);
  }

  void _onTick() {
    if (!mounted || _done) return;
    final now = AppScope.of(context).clock.now();
    setState(() {});
    if (!now.isBefore(_offer.closesAt)) _check();
  }

  /// Reads the offer once its window is over (or a result push came).
  Future<void> _check() async {
    if (_checking || _done || !mounted) return;
    _checking = true;
    final api = AppScope.of(context).api;
    try {
      final o = await api.offer(_offer.id);
      if (!mounted) return;
      _offer = o;
      if (o.result == 'picked') {
        await _openRide(o);
      } else if (o.status == OfferStatus.closed || o.result != null) {
        if (!o.interested) {
          _close();
        } else {
          setState(() => _outcome = 'This one went to another driver.');
          _stop();
        }
      } else {
        setState(() {});
      }
    } on ApiException {
      // Try again on the next tick.
    } finally {
      _checking = false;
    }
  }

  Future<void> _openRide(Offer o) async {
    final id = o.rideId;
    if (id == null || _done) return;
    final api = AppScope.of(context).api;
    final ride = await api.ride(id);
    if (!mounted || _done) return;
    _stop();
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => NavigateScreen(ride: ride)));
  }

  void _stop() {
    _done = true;
    _tick?.cancel();
    _tick = null;
  }

  void _close() {
    if (!mounted) return;
    _stop();
    Navigator.of(context).maybePop();
  }

  Future<void> _interested() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).api.markInterested(_offer.id);
      if (mounted) setState(() => _offer = _offer.copyWith(interested: true));
    } on ApiException catch (e) {
      if (!mounted) return;
      final state = e.state;
      if (state is Offer) _offer = state;
      showInfo(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _notForMe() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).api.dismissOffer(_offer.id);
    } on ApiException {
      // It closes either way.
    }
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final o = _offer;
    final now = AppScope.of(context).clock.now();
    final left = _left(now);
    final open = o.openAt(now) && _outcome == null;
    final pickupKm = o.pickupKm;
    final pickupMin = o.pickupMinutes;
    final trip = o.tripMinutes ?? o.travelMinutes;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                key: const Key('request.list'),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                children: [
                  RouteMap(pickup: o.pickup, drop: o.drop, height: 120),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Chip2('One-time ride · now · ${vehicleLabel(o.vehicleType)}', key: const Key('request.chip')),
                        ),
                      ),
                      _ring(left),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('₹${o.farePerRide}', key: const Key('request.fare'), style: AppText.display(44)),
                  Text('You keep all of it', style: AppText.body(15, weight: FontWeight.w600, color: AppColors.green)),
                  const SizedBox(height: 14),
                  CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _place(Icons.trip_origin, AppColors.green, o.pickup.label,
                            pickupKm == null ? 'Pickup' : 'Pickup ${pickupKm.toStringAsFixed(1)} km · ${pickupMin ?? 1} min away'),
                        const SizedBox(height: 12),
                        _place(Icons.place, AppColors.yellow, o.drop.label, 'Trip ${o.distanceKm.toStringAsFixed(1)} km · about $trip min'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    "Saying you're interested isn't a booking. When the timer ends, one interested driver whose day fits "
                    'is picked at random, and the ride starts right away.',
                    style: AppText.body(13, color: AppColors.muted, height: 1.45),
                  ),
                  if (_outcome != null) ...[
                    const SizedBox(height: 12),
                    CardBox(
                      key: const Key('request.outcome'),
                      color: AppColors.cardRaised,
                      child: Text(_outcome!, style: AppText.body(15, weight: FontWeight.w600)),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: _outcome != null
                  ? PrimaryButton(label: 'OK', onPressed: () => Navigator.of(context).maybePop())
                  : Row(
                      children: [
                        Expanded(
                          child: OutlineButtonBox(label: 'Not for me', height: 54, onPressed: _busy || o.interested ? null : _notForMe),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: o.interested
                              ? PrimaryButton(
                                  label: 'Interested · waiting',
                                  icon: Icons.check,
                                  color: AppColors.greenDark,
                                  textColor: AppColors.green,
                                  onPressed: null,
                                )
                              : PrimaryButton(label: "I'm interested", loading: _busy, onPressed: open ? _interested : null),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// The ring: a circle running down from 30 with the seconds in it.
  Widget _ring(int left) {
    final w = _window <= 0 ? 30 : _window;
    return Semantics(
      label: "$left seconds left to say you're interested",
      excludeSemantics: true,
      child: SizedBox(
        key: const Key('request.ring'),
        width: 64,
        height: 64,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 64,
              height: 64,
              child: CircularProgressIndicator(
                value: left / w,
                strokeWidth: 5,
                color: AppColors.yellow,
                backgroundColor: AppColors.line,
              ),
            ),
            Text('$left', style: AppText.display(22, letterSpacing: 0)),
          ],
        ),
      ),
    );
  }

  Widget _place(IconData icon, Color color, String label, String line) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 18, color: color)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AppText.body(15, weight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(line, style: AppText.body(13, color: AppColors.muted)),
              ],
            ),
          ),
        ],
      );
}
