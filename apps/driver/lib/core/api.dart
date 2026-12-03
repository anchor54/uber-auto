import 'dart:typed_data';

import 'models.dart';

/// Everything the driver app needs from the backend.
///
/// [FakeDriverApi] implements this with a demo story and [HttpDriverApi]
/// talks to the real backend (backend/API.md, "Driver (D2)" and "Driver
/// sign-up and verification (D1)"). Screens only see this interface.
abstract class DriverApi {
  /// The signed-in driver if a saved session is still valid, else null.
  Future<DriverProfile?> restoreSession();

  /// Sends a one-time code to [phone] (10 digits). 403 `not_a_driver` for a
  /// number that isn't a driver's.
  Future<void> sendOtp(String phone);

  /// Throws [ApiException] `invalid_code` when the code is wrong. A number
  /// with no driver profile yet comes back with
  /// [DriverProfile.driverExists] false: sign up next ([driverSignup]).
  Future<DriverProfile> verifyOtp(String phone, String code);

  // D1: sign-up, documents, vehicle, day off, review, plan, payment.

  /// driver.register (D1.1) for the signed-in number: status `signing_up`.
  /// 409 `phone_in_use_as_rider`, `already_registered`; 422 `invalid_name`,
  /// `city_not_served`, `terms_not_accepted`.
  Future<Driver> driverSignup({required String name, required String city, required bool termsAccepted});

  /// driver.get: the driver, items with states and reasons, vehicle, day
  /// off, plan and latest payment. 404 `not_registered` before sign-up.
  Future<Driver> me();

  /// driver.upload_url: a signed URL to PUT one file to. 409 `locked`,
  /// 422 `bad_content_type`.
  Future<UploadTarget> uploadUrl(String kind, String contentType);

  /// Uploads a photo as [kind] (a document or a vehicle photo): asks for an
  /// upload URL, PUTs [bytes] with [contentType] to it, then records it
  /// (driver.item_uploaded). Returns the item, `uploaded`. 413
  /// `file_too_large` over 5 MB.
  Future<DriverItem> uploadDocument(String kind, Uint8List bytes, String contentType);

  /// driver.set_upi. 422 `bad_upi`, 409 `locked`.
  Future<DriverItem> setUpi(String upiId);

  /// driver.set_vehicle: [type] `bike`, `auto` or `cab` (with [cabClass]
  /// `hatchback`, `sedan` or `suv`). The plate comes back upper-cased.
  /// 409 `plate_in_use`, `locked`; 422 `bad_vehicle_type`, `bad_cab_class`,
  /// `bad_plate`, `bad_year`.
  Future<VehicleDetails> setVehicle({
    required String type,
    String? cabClass,
    required String makeModel,
    required int year,
    required String plate,
    required String colour,
    required bool ac,
    required bool cngOrElectric,
  });

  /// driver.set_day_off: ISO weekday, or null for "No fixed day off".
  Future<Driver> setDayOff(int? weekday);

  /// driver.submit. 409 `incomplete` whose [ApiException.state] is the
  /// [Driver] with its `missing` kinds; 409 `wrong_status`.
  Future<Driver> submitForReview();

  /// plans.get. 409 `not_approved` before approval. For a live or paused
  /// driver it is subscription.get (D5): the whole month after
  /// `subscription_until`, full price, with [Plan.state] (paid, due, claimed,
  /// paused), the due date, grace end, hold-until date, latest claim and the
  /// plan card's [Plan.renewal].
  Future<Plan> plan();

  /// driver.claim_payment ("I've paid"). 409 `already_claimed` whose state
  /// is that [SubscriptionPayment]; 409 `not_approved`. A live or paused
  /// driver (D5) claims the month [periodStart] (default: the month due),
  /// full price: 409 `not_due` more than 4 days before that month.
  Future<SubscriptionPayment> claimPayment({DateTime? periodStart});

  /// earnings.month (D5.1): [month]'s completed rides by the driver's
  /// payment marks, the unpaid rides and the regular riders. Default: this
  /// month. 422 `bad_month`.
  Future<Earnings> earnings([DateTime? month]);

  /// Push messages for this driver as they arrive, by kind
  /// (`driver_approved`, `driver_changes_needed`, `driver_rejected`,
  /// `driver_live`, `driver_payment_rejected`; D5: `renewal_reminder`,
  /// `driver_paused`, `driver_payment_confirmed`, `driver_reactivated`,
  /// `driver_riders_released`). Screens read the driver
  /// again on each. Empty when the app has no push channel.
  Stream<String> get pushes;

  /// offers.list: open offers this driver received (newest first), plus
  /// result cards for requests they were interested in, kept 24 hours.
  /// 403 `not_eligible` unless the driver is live with an active plan.
  Future<OfferList> offers();

  /// offer.get. 404 unless the driver received it.
  Future<Offer> offer(String id);

  /// offer.mark_interested. After the window: 409 `offer_closed` whose
  /// [ApiException.state] is the [Offer] as it is now.
  Future<void> markInterested(String id);

  /// offer.withdraw_interest. After the window: 409 `offer_closed`.
  Future<void> withdrawInterest(String id);

  /// offer.dismiss ("Not for me"): the request stops showing, for good.
  Future<void> dismissOffer(String id);

  /// rides.week: the driver's rides for 7 days from [start] (default: this
  /// week's Monday).
  Future<DriverWeek> week({DateTime? start});

  // D3: the daily ride. Every 409 carries the ride as it is now in
  // [ApiException.state] (a [DriverRide]).

  /// rides.schedule (D3.1 Today's run): the driver's rides from [from]
  /// (default today) for [days] (1–14), in pickup order. A ride handed to
  /// another driver drops out.
  Future<DriverRun> run({DateTime? from, int days = 1});

  /// ride.get: one of the driver's rides.
  Future<DriverRide> ride(String id);

  /// ride.on_my_way: `assigned` → `on_the_way`, from 60 minutes before
  /// pickup (409 `too_early`). 409 `ride_reassigned` when the ride went to
  /// another driver; else 409 `wrong_status`.
  Future<DriverRide> onMyWay(String id);

  /// ride.location, every 10 s while on the way. 409 `not_on_the_way`:
  /// stop sending.
  Future<void> sendLocation(String id, double lat, double lng, double accuracy);

  /// ride.arrived ("I've arrived"). 409 `wrong_status`.
  Future<DriverRide> arrived(String id);

  /// ride.start ("Start ride"). No PIN for now. 409 `wrong_status`.
  Future<DriverRide> start(String id);

  /// ride.complete ("End ride"). 409 `not_started` before Start ride.
  Future<DriverRide> end(String id);

  /// ride.no_show ("Mark no-show and leave"), from 10 minutes after the
  /// later of arrival and pickup: before that 409 `too_soon`.
  Future<DriverRide> noShow(String id);

  /// ride.driver_paid (D3.6). Changeable until midnight: then 409
  /// `too_late`; 409 `not_completed`.
  Future<DriverRide> markPayment(String id, PaymentMark mark);

  /// ride.flag_rider: `all_good`, `kept_me_waiting`, `pickup_unclear`.
  /// 409 `not_completed`.
  Future<DriverRide> flag(String id, List<String> tags);

  /// ride.give_up ("Can't do this ride", D3.5): [reason] `vehicle`,
  /// `personal` or `other`. While `assigned` (409 `wrong_status`) and
  /// before pickup (409 `too_late`). Only this ride moves.
  Future<DriverRide> cantMakeIt(String id, {String? reason});

  /// Registers this device's push token.
  Future<void> registerDevice(String pushToken, String platform);

  // D4: time off and regular days (backend/API.md, "Driver can't make it
  // and time off"). Dates are local days.

  /// leave.preview (D4.1): the driver's `assigned` rides from [from] to [to]
  /// (both included) more than 15 minutes away, by rider. Nothing is saved.
  /// 422 `bad_range` (From before today, To before From, over 30 days).
  Future<LeavePreview> leavePreview({required DateTime from, required DateTime to});

  /// leave.add: each of those rides goes to a one-ride offer for covers and
  /// its rider is told. 422 `bad_range`; 409 `leave_overlaps` ("You already
  /// have time off on {date}", state: the leave in the way).
  Future<DriverLeave> addLeave({required DateTime from, required DateTime to});

  /// leave.list: current and future leave, not cancelled, with each ride's
  /// cover status.
  Future<List<DriverLeave>> leaves();

  /// leave.change: a new last day [toDate] (shorten or lengthen, at most 30
  /// days in all), or [cancel]. Rides of the dates given back that are still
  /// finding a cover come back to this driver; covered rides stay with the
  /// cover. 409 `already_ended`; 422 `bad_range`; 404.
  Future<LeaveChange> changeLeave(String id, {DateTime? toDate, bool cancel = false});

  /// regular_days.get (D4.3): the weekly day off and each rider's weekdays.
  Future<RegularDays> regularDays();

  /// slot.release.preview: the slot's future rides this driver holds.
  /// 409 `not_your_slot`.
  Future<SlotReleasePreview> releaseSlotPreview(String slotId);

  /// slot.release ("Stop driving {rider} on {weekday}s"): at once; the slot
  /// goes to a slot offer for a new regular driver. 409 `not_your_slot`.
  Future<SlotRelease> releaseSlot(String slotId);

  /// day_off.preview: the slots on [weekday] (ISO; null: no fixed day off)
  /// that would be released. 422 `bad_weekday`.
  Future<DayOffPreview> dayOffPreview(int? weekday);

  /// day_off.change: the new day off applies at once; every slot on it is
  /// released with a slot offer. 422 `bad_weekday`.
  Future<DayOffChange> changeDayOff(int? weekday);

  // D6: one-time rides (backend/API.md, "One-time rides").

  /// one_time.switch read: whether "Take one-time rides" is on, when
  /// requests stop, the next regular ride and today's one-time totals.
  Future<OneTimeStatus> oneTimeRequests();

  /// one_time.switch: on or off ([lat], [lng]: where the phone is, saved as
  /// the location). 409 `not_eligible` (not live, or the plan has lapsed).
  Future<OneTimeStatus> setOneTimeRequests(bool open, {double? lat, double? lng});

  /// ride.location without a ride: every 30 seconds while the switch is on.
  /// 409 `not_on_the_way` while it is off and no ride is on the way.
  Future<void> sendLocationIdle(double lat, double lng, double accuracy);
}
