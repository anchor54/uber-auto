import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';

/// Straight-line distance in km between two places.
double straightKm(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLng = rad(lng2 - lng1);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLng / 2) * math.sin(dLng / 2);
  return 2 * r * math.asin(math.sqrt(a));
}

/// Road km between two places: the straight line × 1.4, as the backend works it out.
double roadKmBetween(OfferPlace a, OfferPlace b) => straightKm(a.lat, a.lng, b.lat, b.lng) * 1.4;

/// Average speed of a vehicle type (ride_type_config).
double speedKmh(String vehicleType) => vehicleType == 'auto' ? 18 : 20;

/// Minutes to drive [km], rounded up, at least 1.
int driveMinutes(double km, String vehicleType) => math.max(1, (km / speedKmh(vehicleType) * 60).ceil());

/// "3.2 km", or "300 m" under a kilometre.
String formatDistance(double km) {
  if (km < 1) return '${((km * 1000) / 50).round() * 50} m';
  return '${km.toStringAsFixed(1)} km';
}

/// Whole minutes from [now] until [at], never below zero.
int minutesUntil(DateTime at, DateTime now) {
  final s = at.difference(now).inSeconds;
  return s <= 0 ? 0 : (s / 60).ceil();
}

/// "Mon 23 Nov · 8:30 AM"
String rideWhen(DriverRide r) => '${formatDate(r.date)} · ${formatClock(r.pickupAt)}';

/// "Koramangala → Whitefield"
String rideRoute(DriverRide r) => '${r.pickup.label} → ${r.drop.label}';

/// The ride after [ride] in [rides] that is still to be driven.
DriverRide? nextAfter(DriverRide ride, List<DriverRide> rides) => rides
    .where((r) => r.id != ride.id && r.pickupAt.isAfter(ride.pickupAt) && (r.phase == RunPhase.upcoming || r.phase.isLive))
    .firstOrNull;

/// When to leave for [next], coming from [from] (or 15 minutes ahead when
/// it isn't known where the driver will be).
DateTime leaveBy(DriverRide next, OfferPlace? from) {
  final minutes = from == null ? 15 : math.max(15, driveMinutes(roadKmBetween(from, next.pickup), next.vehicleType));
  return next.pickupAt.subtract(Duration(minutes: minutes));
}

/// The message for a failed ride action: the backend's, with D3's wording
/// for the cases the spec names.
String rideErrorMessage(Object e) {
  if (e is! ApiException) return 'Something went wrong. Try again.';
  return switch (e.code) {
    'ride_reassigned' => 'This ride has gone to another driver.',
    _ => e.message,
  };
}

/// A small orange outline button: "Give up this ride".
class DangerOutlineButton extends StatelessWidget {
  const DangerOutlineButton({super.key, required this.label, required this.onPressed, this.loading = false});

  final String label;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    const orange = AppColors.orange;
    return Semantics(
      button: true,
      label: label,
      enabled: onPressed != null && !loading,
      excludeSemantics: true,
      child: Material(
        key: labelKey(label),
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: orange, width: 1.5)),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: loading ? null : onPressed,
          child: SizedBox(
            height: 54,
            width: double.infinity,
            child: Center(
              child: loading
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: orange))
                  : Text(label, style: AppText.body(16, weight: FontWeight.w600, color: orange)),
            ),
          ),
        ),
      ),
    );
  }
}
