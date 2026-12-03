import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'd3_robot.dart';
import 'driver_harness.dart';

export 'd3_robot.dart';

/// Drives flow D4 ("R4 and D4: Driver Can't Make It and Time Off", driver
/// side) the way Ravi would, on the D3 demo run: Ravi (auto, day off SUN)
/// drives Priya Mon/Wed/Fri 08:30 Koramangala → Whitefield and Ankit every
/// weekday 09:50 HSR Layout → Embassy Tech Village, 14 days ahead. The clock
/// starts Mon 16 Nov 2026 21:00 (the spec's "How it works end to end").
///
/// Screens are found by their class NAME (no import of their files), so the
/// file layout doesn't matter; only the names do.
///
/// =====================================================================
/// NAMES THE D4 TESTS RELY ON (agreed with the implementer)
/// =====================================================================
///
/// Screens (runtimeType names):
///   AddLeaveScreen     D4.1 "Take time off": From / To date fields, "Rides
///                      affected" (leave.preview, read again on each date
///                      change), the "Take {n} days off" PrimaryButton.
///                      Confirming (leave.add) replaces it with TimeOffScreen.
///   TimeOffScreen      D4.2 "Enjoy your days off" / the driver's current and
///                      future leave (leave.list) with "Who's covering" rows:
///                      "Finding cover" (spinner), "{cover} · {vehicle}", "No
///                      cover found". Reads leave.list again at least every
///                      10 seconds while open. "Back to your week", "Change or
///                      cancel time off" (a sheet: the To date field, a
///                      PrimaryButton to save the new To date, "Cancel time
///                      off", and "Rides already covered stay with their cover").
///   RegularDaysScreen  D4.3 "Your regular days": "Weekly day off: {day}" with
///                      Change; one card per rider with one row per weekday and
///                      direction; each row's ⋯ (key more.{slotId}) opens a menu
///                      with "Stop driving {rider} on {weekday}s".
///   ReleaseSlotScreen  D4.3's stop confirm (a sheet or screen): slot.release
///                      preview; "From now on {rider}'s {weekday} rides go to
///                      another driver. Your other days with {rider} stay.";
///                      "Stop {weekday}s" (orange) and "Keep".
///   ChangeDayOffScreen D4.3's day-off change (sheet or screen): day chips
///                      (text "Mon" … "Sun"); choosing one shows the
///                      day_off.preview "You'll stop driving: … We'll find them
///                      new drivers."; "Change day off" and "Cancel".
///   From Your week (WeekScreen, opened by Today's "Your week"):
///     "Take time off" (labelKey take_time_off; the old key week.timeOff
///     stays) opens AddLeaveScreen; a "Time off" link/button (time_off)
///     opens TimeOffScreen; "Your regular days" (your_regular_days) opens
///     RegularDaysScreen.
///
/// DriverApi (core/api.dart), on FakeDriverApi and HttpDriverApi:
///   Future<LeavePreview> leavePreview({required DateTime from, required DateTime to});
///       POST /v1/driver/leave/preview {from_date, to_date: "YYYY-MM-DD"}
///   Future<DriverLeave> addLeave({required DateTime from, required DateTime to});
///       POST /v1/driver/leave → 201 {leave, rides, offers}: the leave
///   Future<List<DriverLeave>> leaves();          GET /v1/driver/leave {leaves}
///   Future<LeaveChange> changeLeave(String id, {DateTime? toDate, bool cancel = false});
///       POST /v1/driver/leave/{id}/change {to_date} | {cancel: true}
///       (or DELETE /v1/driver/leave/{id} to cancel)
///   Future<RegularDays> regularDays();           GET /v1/driver/regular-days
///   Future<SlotReleasePreview> releaseSlotPreview(String slotId);
///       POST /v1/driver/slots/{id}/release/preview
///   Future<Object?> releaseSlot(String slotId);  POST /v1/driver/slots/{id}/release
///   Future<DayOffPreview> dayOffPreview(int? weekday);
///       POST /v1/driver/day-off/preview {day_off: 1..7 | null}
///   Future<Object?> changeDayOff(int? weekday);  POST /v1/driver/day-off/change {day_off}
///   Errors: ApiException codes bad_range, leave_overlaps, already_ended,
///   not_your_slot (or not_found), bad_weekday.
///
/// Models (core/models.dart):
///   LeavePreview{from, to (DateTime), days, rideCount, message, rides: List<LeaveRide>}
///   DriverLeave{id, from, to (DateTime, date only), days, backOn (DateTime?),
///     status (scheduled|running|ended|cancelled, enum or String), rideCount,
///     rides: List<LeaveRide>}
///   LeaveRide{rideId, date (DateTime), pickupTime (minutes), riderName,
///     coverStatus (finding|covered|noCover|skipped; the API's cover_status
///     finding|covered|no_cover|skipped, enum or String),
///     cover: LeaveCover?{name, firstName, vehicleType, vehicleNumber}}
///   LeaveChange{leave (DriverLeave?), ridesReturned, ridesCovered, ridesStillOpen: List<String>}
///   RegularDays{dayOff (int?, ISO), riders: List<RegularRider>}
///   RegularRider{riderId, name, firstName, seriesId, slots: List<RegularSlot>}
///   RegularSlot{slotId, seriesId, weekday (ISO), direction: RideDirection, pickupTime (minutes)}
///   SlotReleasePreview{slotId, rides: List<DriverRide>, message}
///   DayOffPreview{dayOff (int?), slots: List<RegularSlot>, message}
///   DriverRide.isCover (bool; the API's is_cover), WeekRide.isCover (bool).
///   Offer.round is read from the API (a one-ride offer in round 2+ shows
///   "Still open").
///
/// FakeDriverApi D4 behaviour (backend/API.md's rules on the injected clock):
///   leave.preview/add list Ravi's `assigned` rides on those dates more than
///   15 minutes away (not on_the_way); 422 bad_range (From before today, To
///   before From, over 30 days counting both ends); 409 leave_overlaps.
///   leave.add moves them to needs_driver (they leave run() and week()),
///   cover_status finding. leave.change gives back the removed dates' rides
///   still finding (assigned to Ravi again); covered and no-cover rides stay
///   as they are; a cancelled leave leaves leaves(); again: 409 already_ended.
///   slot.release / day_off.change apply at once: the slot(s) leave
///   regularDays(), their future rides leave run(); day off updates.
///   Hooks that play the other drivers (the app finds out at its next read):
///     void coverTaken(String rideId, String name)  the ride's offer picks [name]:
///                                                  cover_status covered, cover.name = [name]
///     void noCoverFound(String rideId)             no fit after 3 rounds: failed,
///                                                  cover_status no_cover
///     Offer addRideOffer({int round = 1})          opens a one-ride offer (another
///                                                  driver's leave ride) to Ravi now
///   A one-ride offer Ravi wins (interested, window passes) joins his run as
///   a cover: isCover true; Requests' result line reads "You're covering
///   {rider}, {day} {time}".
///
/// Keys: labelKey of the button's label (take_time_off, time_off,
///   your_regular_days, back_to_your_week, change_or_cancel_time_off,
///   cancel_time_off, change, change_day_off, cancel, stop_wednesdays, keep,
///   from, to: the date fields), more.{slotId} (⋯ on a regular-days row),
///   date.YYYY-MM-DD (a day in the app's date picker; a Material
///   DatePickerDialog works too), the D2/D3 keys (tab.*, today.week,
///   requests.card.{id}, detail.interested, detail.withdraw, back).
///   Everything else is found by the spec's copy.
class D4Robot extends D3Robot {
  D4Robot(super.tester, super.h);

  /// A screen or sheet by its class name (see the header).
  static Finder screen(String typeName) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == typeName, description: typeName);

  /// The [PrimaryButton] whose label starts with [prefix] (in [within] if given).
  static Finder buttonStarting(String prefix, {String? within}) {
    final f = find.byWidgetPredicate((w) => w is PrimaryButton && w.label.startsWith(prefix), description: 'PrimaryButton "$prefix…"');
    return within == null ? f : find.descendant(of: screen(within).first, matching: f);
  }

  /// Whether [f] (a PrimaryButton) can be tapped.
  bool enabled(Finder f) {
    if (f.evaluate().isEmpty) return false;
    final b = tester.widget<PrimaryButton>(f.first);
    return b.onPressed != null && !b.loading;
  }

  Future<void> waitFor(Finder f, {int frames = 30}) async {
    for (var i = 0; i < frames && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Waits (bounded) for [f] and scrolls it into view if it's in a list.
  Future<void> see(Finder f) async {
    await waitFor(f);
    if (f.evaluate().isEmpty) {
      final scrollables = find.byType(Scrollable);
      if (scrollables.evaluate().isNotEmpty) {
        try {
          await tester.scrollUntilVisible(f, 200, scrollable: scrollables.last, maxScrolls: 30);
        } on StateError {
          // not in that list
        } on TestFailure {
          // not in that list
        }
      }
    }
    if (f.evaluate().isNotEmpty) {
      await tester.ensureVisible(f.first);
      await settle(3);
    }
  }

  /// Whether some text on screen contains [s] (scrolls to it first).
  Future<bool> shows(String s) async {
    final f = find.textContaining(s);
    await see(f);
    return f.evaluate().isNotEmpty;
  }

  // ------------------------------------------------------------ backend

  Future<List<DriverLeave>> leaves() => read(api.leaves);
  Future<RegularDays> regularDays() => read(api.regularDays);

  /// Ravi's held rides over the next 14 days.
  Future<List<DriverRide>> held() async => (await run(days: 14)).rides;

  /// Ravi's held ride of [rider] on [day] (null: not his any more).
  Future<DriverRide?> heldOn(String rider, DateTime day) async {
    for (final r in await held()) {
      if (r.riderFirstName == rider && r.date.year == day.year && r.date.month == day.month && r.date.day == day.day) return r;
    }
    return null;
  }

  /// The leave ride of [rider] on [day] in [leave].
  static LeaveRide leaveRide(DriverLeave leave, String rider, DateTime day) => leave.rides.firstWhere(
      (x) => x.riderName.startsWith(rider) && x.date.year == day.year && x.date.month == day.month && x.date.day == day.day);

  /// [rider]'s slot on [weekday] (outbound).
  Future<RegularSlot> slot(String rider, int weekday) async {
    final days = await regularDays();
    final r = days.riders.firstWhere((x) => x.firstName == rider || x.name.startsWith(rider));
    return r.slots.firstWhere((s) => s.weekday == weekday && s.direction == RideDirection.outbound);
  }

  // ------------------------------------------------------------ navigation

  /// Today → Your week (stays put if Your week is already open).
  Future<void> openWeek() async {
    if (screen('WeekScreen').evaluate().isNotEmpty) return;
    await openToday();
    await tap('today.week');
    await waitFor(find.text('Your week'));
  }

  /// Your week → Take time off (D4.1).
  Future<void> openAddLeave() async {
    await openWeek();
    await tapFinder(key('take_time_off').evaluate().isNotEmpty ? key('take_time_off') : key('week.timeOff'));
    await waitFor(screen('AddLeaveScreen'));
    expect(screen('AddLeaveScreen'), findsOneWidget);
  }

  /// Your week → Time off (D4.2).
  Future<void> openTimeOff() async {
    await openWeek();
    await tap('time_off');
    await waitFor(screen('TimeOffScreen'));
    expect(screen('TimeOffScreen'), findsOneWidget);
  }

  /// Your week → Your regular days (D4.3).
  Future<void> openRegularDays() async {
    await openWeek();
    await tap('your_regular_days');
    await waitFor(screen('RegularDaysScreen'));
    expect(screen('RegularDaysScreen'), findsOneWidget);
  }

  /// Opens the date field [field] (from / to) and picks [d].
  Future<void> pickDate(String field, DateTime d) async {
    await tap(field);
    await settle();
    final custom = key('date.${ymd(d)}');
    if (custom.evaluate().isNotEmpty || find.byType(DatePickerDialog).evaluate().isEmpty) {
      await tapFinder(custom);
      await settle();
      return;
    }
    final dialog = find.byType(DatePickerDialog);
    final title = '${_months[d.month - 1]} ${d.year}';
    for (var i = 0; i < 3 && find.descendant(of: dialog, matching: find.textContaining(title)).evaluate().isEmpty; i++) {
      await tester.tap(find.byTooltip('Next month'));
      await settle(5);
    }
    await tester.tap(find.descendant(of: dialog, matching: find.text('${d.day}')).last);
    await settle(3);
    final ok = find.descendant(of: dialog, matching: find.text('OK'));
    if (ok.evaluate().isNotEmpty) await tester.tap(ok);
    await settle();
  }

  /// D4.1: picks From and To; the preview shows.
  Future<void> chooseDates(DateTime from, DateTime to) async {
    await pickDate('from', from);
    await pickDate('to', to);
    await settle();
  }

  /// D4.1's "Take {n} days off" button.
  Finder get takeButton => buttonStarting('Take ', within: 'AddLeaveScreen');

  /// D4.1 from Your week, the dates, "Take {n} days off": ends on TimeOffScreen.
  Future<void> takeLeave(DateTime from, DateTime to) async {
    await openAddLeave();
    await chooseDates(from, to);
    expect(enabled(takeButton), isTrue, reason: 'Take {n} days off');
    await tapFinder(takeButton.first);
    await waitFor(screen('TimeOffScreen'));
    expect(screen('TimeOffScreen'), findsOneWidget);
  }

  /// Lets TimeOffScreen read leave.list again (its 10-second refresh).
  Future<void> refreshTimeOff() async {
    h.clock.advance(const Duration(seconds: 11));
    await tester.pump(const Duration(seconds: 11));
    await settle(5);
  }

  /// D4.2's sheet → Cancel time off (confirming if asked again).
  Future<void> cancelLeaveInApp() async {
    await tap('change_or_cancel_time_off');
    await see(key('cancel_time_off'));
    await tap('cancel_time_off');
    await settle();
    if (key('cancel_time_off').evaluate().isNotEmpty) {
      await tapFinder(key('cancel_time_off').last);
    }
    await settle();
  }

  /// D4.2's sheet → new To date [to] → save.
  Future<void> shortenLeaveInApp(DateTime to) async {
    await tap('change_or_cancel_time_off');
    await pickDate('to', to);
    final save = find.byWidgetPredicate(
        (w) => w is PrimaryButton && w.onPressed != null && w.label != 'Cancel time off' && !w.label.startsWith('Back'),
        description: 'the sheet\'s save button');
    await waitFor(save);
    await tapFinder(save.last);
    await settle();
  }

  /// D4.3: ⋯ on [slotId]'s row → "Stop driving {rider} on {weekday}s" → ReleaseSlotScreen.
  Future<void> openRelease(String slotId, String rider, String weekdayName) async {
    await tap('more.$slotId');
    await tapText('Stop driving $rider on ${weekdayName}s');
    await waitFor(screen('ReleaseSlotScreen'));
    expect(screen('ReleaseSlotScreen'), findsOneWidget);
  }

  /// D4.3: Change → ChangeDayOffScreen → the [day] chip ("Fri").
  Future<void> chooseDayOff(String day) async {
    await tap('change');
    await waitFor(screen('ChangeDayOffScreen'));
    expect(screen('ChangeDayOffScreen'), findsOneWidget);
    final chip = find.descendant(of: screen('ChangeDayOffScreen').first, matching: find.text(day));
    await tapFinder(chip.first);
    await settle();
  }
}

/// Mon 16 Nov 2026, 21:00 (IST): the spec's end-to-end example.
final d4Now = DateTime(2026, 11, 16, 21);
final tue17Nov = DateTime(2026, 11, 17);
final wed18Nov = DateTime(2026, 11, 18);
final thu19Nov = DateTime(2026, 11, 19);
final fri20Nov = DateTime(2026, 11, 20);
final sat21Nov = DateTime(2026, 11, 21);
final sun22Nov = DateTime(2026, 11, 22);
final mon23Nov = DateTime(2026, 11, 23);
final wed25Nov = DateTime(2026, 11, 25);
final fri27Nov = DateTime(2026, 11, 27);

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// "2026-11-18".
String ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The name of an enum value or a string, flattened: noCover, 'no_cover'
/// and 'No cover' all become 'nocover'.
String? flat(Object? v) {
  if (v == null) return null;
  final s = v is Enum ? v.name : v.toString();
  return s.replaceAll(RegExp(r'[_\s-]'), '').toLowerCase();
}

/// Whether [v] (enum or string) is [name].
bool isNamed(Object? v, String name) => flat(v) == flat(name);

/// The driver app on [d4Now] (or [now]) with the demo backend: Ravi's run;
/// with [offers], the seeded requests too (a series offer from Priya S. and
/// a one-ride offer from Kavya, tomorrow 9:00 AM).
Future<D4Robot> d4App(WidgetTester tester, {DateTime? now, Size size = phoneSize, bool offers = false}) async {
  final h = await pumpDriverApp(tester,
      now: now ?? d4Now, size: size, backend: (clock) => FakeDriverApi(now: clock, seed: offers, seedRun: true));
  return D4Robot(tester, h);
}
