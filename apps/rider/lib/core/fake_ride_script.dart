import 'models.dart';

/// How a scripted demo ride ends.
enum FakeRideOutcome { completed, noShow }

/// A demo ride that plays the driver's side by itself against a clock: On my
/// way at [departAt], I've arrived, Start ride, End ride (or a no-show after
/// the 10-minute wait). Times are in "ride minutes"; [speed] compresses
/// them, so a demo can show a 51-minute ride in a couple of minutes.
///
/// The fake backend applies it whenever it is read, so tests move an
/// injected clock instead of waiting, and nothing runs on a timer.
class FakeRideScript {
  FakeRideScript({
    required this.departAt,
    required this.pickup,
    required this.drop,
    required this.tripMinutes,
    this.approachMinutes = 6,
    this.waitMinutes = 1,
    this.speed = 1,
    this.outcome = FakeRideOutcome.completed,
  });

  final DateTime departAt;
  final Place pickup;
  final Place drop;
  final int tripMinutes;

  /// Minutes from On my way to I've arrived.
  final int approachMinutes;

  /// Minutes the driver waits before the rider gets in.
  final int waitMinutes;
  final double speed;
  final FakeRideOutcome outcome;

  Duration _ride(num minutes) => Duration(milliseconds: (minutes * 60000 / speed).round());

  DateTime get arriveAt => departAt.add(_ride(approachMinutes));
  DateTime get startAt => arriveAt.add(_ride(waitMinutes));
  DateTime get endAt => startAt.add(_ride(tripMinutes));

  /// A no-show is marked when the 10-minute wait is over.
  DateTime get noShowAt => arriveAt.add(_ride(10));

  /// When the pickup is due: where the driver arrives.
  DateTime get pickupAt => arriveAt;

  /// [r] with every step that is due by [now]. Steps already taken by a
  /// test hook (or a ride that is over) are left alone.
  Ride apply(Ride r, DateTime now) {
    var x = r;
    if (x.status == RideStatus.assigned && !now.isBefore(departAt)) {
      x = x.copyWith(status: RideStatus.onTheWay, onTheWayAt: departAt);
    }
    if (x.status != RideStatus.onTheWay) return x;
    if (x.arrivedAt == null && !now.isBefore(arriveAt)) x = x.copyWith(arrivedAt: arriveAt);
    if (outcome == FakeRideOutcome.noShow) {
      if (x.pickedUpAt == null && !now.isBefore(noShowAt)) {
        x = x.copyWith(status: RideStatus.riderNoShow, noShowAt: noShowAt);
      }
      return x;
    }
    if (x.pickedUpAt == null && !now.isBefore(startAt)) x = x.copyWith(pickedUpAt: startAt);
    if (!now.isBefore(endAt)) {
      // The demo driver marks the fare received as soon as the ride ends.
      x = x.copyWith(status: RideStatus.completed, completedAt: endAt, driverPaidMark: DriverPaymentMark.upi);
    }
    return x;
  }

  /// About 2 km north of the pickup: where the driver sets off from.
  GeoPoint get startPoint => GeoPoint(pickup.lat + 0.018, pickup.lng);

  /// Where the driver is at [now] while the ride is on the way.
  GeoPoint? driverAt(DateTime now) {
    if (now.isBefore(departAt)) return null;
    final p = GeoPoint(pickup.lat, pickup.lng);
    if (now.isBefore(arriveAt)) return _between(startPoint, p, _fraction(now, departAt, arriveAt));
    if (outcome == FakeRideOutcome.noShow || now.isBefore(startAt)) return p;
    if (now.isBefore(endAt)) return _between(p, GeoPoint(drop.lat, drop.lng), _fraction(now, startAt, endAt));
    return null;
  }

  static double _fraction(DateTime now, DateTime from, DateTime to) {
    final total = to.difference(from).inMilliseconds;
    if (total <= 0) return 1;
    return (now.difference(from).inMilliseconds / total).clamp(0.0, 1.0);
  }

  static GeoPoint _between(GeoPoint a, GeoPoint b, double f) =>
      GeoPoint(a.lat + (b.lat - a.lat) * f, a.lng + (b.lng - a.lng) * f);
}
