import 'models.dart';

/// Everything the rider app needs from the backend.
///
/// [FakeRiderApi] implements this with demo data and [HttpRiderApi] talks to
/// the real backend (backend/, see backend/API.md). Screens only see this
/// interface.
abstract class RiderApi {
  /// The signed-in rider if a saved session is still valid, else null.
  /// Called once at startup so a rider stays signed in across restarts.
  Future<RiderProfile?> restoreSession();

  /// Sends a one-time code to [phone] (10 digits, no country code).
  Future<void> sendOtp(String phone);

  /// Throws [ApiException] with code `invalid_code` when the code is wrong.
  Future<RiderProfile> verifyOtp(String phone, String code);

  Future<List<Place>> searchPlaces(String query);

  /// R1.3: the ride types allowed for regular rides in the rider's city, in
  /// config order, each with its suggested fare for [request]'s route.
  Future<List<RideTypeOption>> rideTypeOptions(CommuteRequest request);

  // ---- flow R1: the series request ----

  /// series.preview: start date, fare, per-slot pickup times. Nothing is saved.
  /// 422 `start_too_soon`, `ride_type_not_allowed`, `invalid_time`.
  Future<SeriesPreview> previewSeries(CommuteRequest request);

  /// series.create: the series, `finding_driver` with round 1 open (or
  /// `no_driver_found` straight away when no driver is eligible).
  Future<Series> createSeries(CommuteRequest request);

  /// series.get. 403 `forbidden`, 404 `not_found`.
  Future<Series> getSeries(String id);

  /// The rider's series, newest first.
  Future<List<Series>> listSeries();

  /// series.cancel_request: ends a `finding_driver` or `no_driver_found`
  /// series. Once a driver is assigned: [ApiException] `already_assigned`
  /// whose [ApiException.state] is the [Series] with its driver.
  Future<void> cancelRequest(String id);

  /// series.retry from `no_driver_found`, optionally with new times or ride
  /// type ([changes] rewrites every slot). 409 `not_retryable` otherwise.
  Future<Series> retrySeries(String id, {CommuteRequest? changes});

  /// Home: the rider and their series that aren't ended.
  Future<HomeData> home();

  // ---- flow R2: the daily ride (backend/API.md, "The daily ride") ----

  /// rides.next: per active or paused series, its next ride (on the way,
  /// still ahead, or finished in the last hour), with driver and state.
  Future<List<Ride>> nextRides();

  /// The rider's rides from [from] (default today) for [days] days, in
  /// pickup order: Schedule, and the "next ride" lines.
  Future<List<Ride>> rides({DateTime? from, int days = 14});

  /// ride.get. 403 `forbidden`, 404 `not_found`.
  Future<Ride> ride(String id);

  /// ride.live: the ride, the driver's position and its age, the ETA.
  /// Polled every 10 s while Track ride is open. 403, 404.
  Future<LiveRide> live(String id);

  /// ride.running_late: pushes the driver "{rider} is running about 5
  /// minutes late."; doesn't change the wait. Once per ride: 409
  /// `already_sent`; only while on the way and not picked up: 409 `wrong_status`.
  Future<void> runningLate(String id);

  /// ride.rider_paid ("Paid by UPI" / "Paid in cash"). 409 `not_completed`.
  Future<Ride> markPaid(String id, PaymentMethod mark);

  /// ride.rate: 1–5 stars, tags, a note. Once: 409 `already_rated`;
  /// 409 `not_completed`; 422 `bad_stars`.
  Future<Ride> rate(String id, {required int stars, List<String> tags = const [], String? note});

  /// Registers this device's push token.
  Future<void> registerDevice(String pushToken, String platform);
}
