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

  /// R4.3 "Got it" on a ride no driver was found for: rides.next stops
  /// showing it and moves on to the series' following ride. Kept on this
  /// device (the backend has no call for it).
  Future<void> dismissRide(String rideId);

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

  // ---- flow R3: skip, change and pause (backend/API.md, "Skip, change and pause") ----
  //
  // The one rule: a change is allowed until 1 hour before the earlier of the
  // old and the new pickup, else [ApiException] `too_close_to_pickup` (its
  // [ApiException.rideIds] lists which). Times are minutes after midnight;
  // [TimingMode.arriveBy] gives an arrival time and the server works out the
  // pickup (arrival − trip − 10 min, rounded down to 5); a null timing uses
  // the slot's. A change the driver can't make answers 409
  // `needs_confirmation` unless [confirmDriverChange] is true.

  /// schedule.month: each date of [month] that has rides (generated or not
  /// yet), the series' pauses, and "This month".
  Future<ScheduleMonth> schedule(String seriesId, DateTime month);

  /// rides.skip: all or nothing. 409 `wrong_status` (not assigned or
  /// needs_driver), `too_close_to_pickup`.
  Future<List<Ride>> skipRides(List<String> rideIds);

  /// rides.skip for a date whose rides aren't generated yet (they are
  /// created, then skipped).
  Future<List<Ride>> skipDate(String seriesId, DateTime date, Set<RideDirection> directions);

  /// rides.unskip.preview: whether the slot's driver can still do it.
  /// 409 `not_rider_skipped`, `too_close_to_pickup`.
  Future<ChangePreview> unskipPreview(String rideId);

  /// rides.unskip: `assigned` with the slot's driver, or (confirmed)
  /// `needs_driver` and a one-ride offer.
  Future<Ride> unskip(String rideId, {bool confirmDriverChange = false});

  /// ride.change_time.preview. 422 `bad_time`; 409 `too_close_to_pickup`.
  Future<ChangePreview> changeTimePreview(String rideId, {required int time, TimingMode? timing});

  /// ride.change_time. 409 `needs_confirmation`, `too_close_to_pickup`, `wrong_status`.
  Future<Ride> changeTime(String rideId, {required int time, TimingMode? timing, bool confirmDriverChange = false});

  /// The one-date change by series and date (the ride row is made if it
  /// isn't generated yet). 422 `bad_date`.
  Future<ChangePreview> changeDatePreview(String seriesId, DateTime date, RideDirection direction, {required int time, TimingMode? timing});

  Future<Ride> changeDate(String seriesId, DateTime date, RideDirection direction,
      {required int time, TimingMode? timing, bool confirmDriverChange = false});

  /// slots.change_time.preview: per weekday, the new pickup and whether its
  /// driver can still do it. Nothing is saved. 422 `bad_time`, `bad_weekday`, `bad_direction`.
  Future<List<SlotChange>> changeSlotsPreview(String seriesId,
      {required Set<int> weekdays, RideDirection direction = RideDirection.outbound, required int time, TimingMode? timing});

  /// slots.change_time: every weekday changes for good, or (409
  /// `needs_confirmation`) none does.
  Future<SlotChangeResult> changeSlots(String seriesId,
      {required Set<int> weekdays,
      RideDirection direction = RideDirection.outbound,
      required int time,
      TimingMode? timing,
      bool confirmDriverChange = false});

  /// series.pause from [from] (today or later) until the day before
  /// [backOn]. 422 `bad_range`; 409 `pause_exists`, `wrong_status`.
  Future<PauseResult> pause(String seriesId, {required DateTime from, required DateTime backOn});

  /// series.end_pause: rides start again on [backOn] (default tomorrow).
  /// 409 `no_pause`; 422 `bad_range`.
  Future<PauseResult> endPause(String seriesId, {DateTime? backOn});

  /// series.cancel_pause, before the pause starts. 409 `already_started`, `no_pause`.
  Future<void> cancelPause(String seriesId);

  // ---- flow R6: one-time rides (backend/API.md, "One-time rides") ----
  //
  // With the feature switch off every one-time call answers 409 `one_time_off`.

  /// GET /v1/me: the rider, with [RiderProfile.oneTimeRidesEnabled].
  Future<RiderProfile> me();

  /// R6.1's saved and recent places: Home and Office first, then places
  /// recently booked to, newest first.
  Future<List<SavedPlace>> savedPlaces();

  /// one_time.quote: a fare per ride type, and for now ([pickupAt] null) the
  /// nearest available driver's minutes or "None nearby". 422 `bad_time`
  /// (under 1 hour, over 7 days, not on a 5-minute step).
  Future<OneTimeQuote> oneTimeQuote({required Place pickup, required Place drop, DateTime? pickupAt});

  /// one_time.book: the ride, `needs_driver`, with round 1 of its offer open
  /// (30 seconds now, 5 minutes later) as [Ride.offer]. 409 `none_nearby`
  /// (now), 409 `active_one_time_exists`, 422 `bad_time`, `bad_ride_type`.
  Future<Ride> bookOneTime({
    required Place pickup,
    required Place drop,
    DateTime? pickupAt,
    required RideType rideType,
    PaymentMethod? payment,
  });

  /// one_time.retry ("Try again" on a failed one-time ride): a new ride and
  /// round 1 with the same details. 409 `not_failed`.
  Future<Ride> retryOneTime(String rideId);

  /// ride.cancel: free while searching and until the driver arrives; after
  /// that [reason] is needed (422 `reason_required`). Later rides: 409
  /// `too_close_to_pickup` under 1 hour before pickup. 409 `wrong_status`.
  Future<Ride> cancelRide(String id, {String? reason});

  // ---- flow R5: account and ending a series (backend/API.md, "Account and ending a series") ----

  /// account.get: name, phone, the usual payment method, every series not
  /// ended (newest first) as a card, ended series of the last 30 days
  /// ("Past") and this month's ride counts.
  Future<AccountSummary> account();

  /// rides.history for [month] (default this month): the rider's past rides
  /// with an outcome, newest first, with fare and paid mark. 422 `bad_month`
  /// (in the future, or more than 5 months before this month).
  Future<HistoryMonth> history([DateTime? month]);

  /// series.set_usual_payment: drivers see it on their ride cards. 409 `ended`.
  Future<Series> setUsualPayment(String seriesId, PaymentMethod method);

  /// series.end.preview: the rides that can be the last one (more than 1
  /// hour away, assigned or needing a driver) and what each choice cancels.
  /// Changes nothing. 409 `wrong_status` (finding a driver, or ended).
  Future<EndPreview> endPreview(String seriesId);

  /// series.end with [lastRideId], or [now] (every ride ahead is cancelled
  /// and the series ends at once). [reason] is one of [endReasons]' codes.
  /// 409 `too_close_to_pickup`, `wrong_status`; 422 `not_a_future_ride`.
  Future<EndResult> endSeries(String seriesId, {String? lastRideId, bool now = false, String? reason});

  /// series.keep ("Keep my commute"): clears a scheduled end and brings the
  /// cancelled rides back (to their driver, or to an offer when they no
  /// longer fit). 409 `already_ended`, `no_end_scheduled`.
  Future<KeepResult> keepSeries(String seriesId);

  /// auth.sign_out: removes this device's push token ([pushToken]) on the
  /// server and forgets the session here. Rides are unaffected.
  Future<void> signOut({String? pushToken});
}
