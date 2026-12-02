import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/schedule.dart';

/// "8:43 AM"
String clockTime(DateTime t) => formatTime(t.hour * 60 + t.minute);

/// "Fri · 8:30 AM with Ravi": the next-ride line under R2.2 and R2.4.
String nextRideLine(Ride r, DateTime now) =>
    '${relativeDay(r.date, now)} · ${clockTime(r.pickupAt)} with ${r.driverFirstName}';

/// "Last seen 2 min ago" for a position [ageSeconds] old.
String lastSeen(int ageSeconds) => 'Last seen ${(ageSeconds / 60).floor().clamp(1, 9999)} min ago';

/// The rider's next ride after [after] that is still to come, or null.
/// A nicety: any error leaves it out.
Future<Ride?> loadNextRide(RiderApi api, Ride after, DateTime now) async {
  try {
    final rides = await api.rides(from: now, days: 14);
    return rides
        .where((r) =>
            r.id != after.id &&
            r.pickupAt.isAfter(after.pickupAt) &&
            (r.phase == RidePhase.confirmed || r.phase == RidePhase.findingDriver))
        .firstOrNull;
  } on ApiException {
    return null;
  }
}
