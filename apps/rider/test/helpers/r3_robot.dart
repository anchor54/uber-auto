import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';
import 'package:rider/ui/widgets.dart' show PrimaryButton;

import 'app_harness.dart';
import 'r2_robot.dart';

export 'r2_robot.dart';
export 'package:rider/ui/widgets.dart' show PrimaryButton;

/// Drives flow R3 ("R3: Skip, Change and Pause", rider side) the way a rider
/// would, on top of the R2 demo commute (Home → Embassy Tech Village, every
/// weekday 8:40 AM, back 6:30 PM, a sedan with Ravi, first ride Thu 22 Oct
/// 2026; the clock starts Wed 21 Oct 9:15 AM once Ravi is picked).
///
/// Screens are found by their class NAME (no import of their file), so a
/// different file layout doesn't break the tests; only the names matter.
///
/// =====================================================================
/// NAMES THE R3 TESTS RELY ON (agreed with the implementer)
/// =====================================================================
///
/// Screens / widgets (runtimeType names):
///   ScheduleScreen       R3.2, opened by tab.schedule and by Home's "Full schedule"
///                        (home.fullSchedule) and the paused card's "View schedule".
///   RideActionsSheet     R3.2's day sheet (tap a date); per ride: time, driver,
///                        state, and the buttons Skip / Undo skip and Change time.
///   SkipScreen           R3.1, opened by Home's Skip (key home.skip / skip) with
///                        the next ride's day selected and nothing ticked.
///   ChangeTimeScreen     R3.3 for one date ("Just {weekday} {date}"), opened by the
///                        day sheet's Change time.
///   ChangeWeekdayScreen  R3.3 "Every" with weekday chips, opened by Schedule's
///                        "Change times" with no weekday chip selected.
///   PauseScreen          R3.4, opened by Schedule's "Pause commute".
///   R3.5 is a state of Home's card (no new class).
///
/// RiderApi (core/api.dart, as the implementer declared it), on FakeRiderApi
/// and HttpRiderApi. Times are minutes after midnight (local); dates are
/// local DateTimes (date part only):
///   Future<ScheduleMonth> schedule(String seriesId, DateTime month);
///       GET /v1/series/{id}/schedule?month=YYYY-MM
///   Future<List<Ride>> skipRides(List<String> rideIds);
///       POST /v1/rides/skip {ride_ids}
///   Future<List<Ride>> skipDate(String seriesId, DateTime date, Set<RideDirection> directions);
///       POST /v1/rides/skip {series_id, date, directions: ["outbound","return"]}
///   Future<ChangePreview> unskipPreview(String rideId);       POST /v1/rides/{id}/unskip/preview
///   Future<Ride> unskip(String rideId, {bool confirmDriverChange = false});
///       POST /v1/rides/{id}/unskip {confirm_driver_change}
///   Future<ChangePreview> changeTimePreview(String rideId, {required int time, TimingMode? timing});
///       POST /v1/rides/{id}/change-time/preview {pickup_time: "HH:MM"} or {arrive_by: "HH:MM"}
///   Future<Ride> changeTime(String rideId, {required int time, TimingMode? timing, bool confirmDriverChange = false});
///       POST /v1/rides/{id}/change-time (+ confirm_driver_change)
///   Future<ChangePreview> changeDatePreview(String seriesId, DateTime date, RideDirection direction, {required int time, TimingMode? timing});
///   Future<Ride> changeDate(String seriesId, DateTime date, RideDirection direction, {required int time, TimingMode? timing, bool confirmDriverChange = false});
///       POST /v1/series/{id}/dates/{YYYY-MM-DD}/change-time[/preview] {direction, pickup_time}
///   Future<List<SlotChange>> changeSlotsPreview(String seriesId, {required Set<int> weekdays, RideDirection direction = outbound, required int time, TimingMode? timing});
///   Future<SlotChangeResult> changeSlots(String seriesId, {required Set<int> weekdays, RideDirection direction = outbound, required int time, TimingMode? timing, bool confirmDriverChange = false});
///       POST /v1/series/{id}/slots/change-time[/preview] {weekdays, direction, pickup_time}
///   Future<PauseResult> pause(String seriesId, {required DateTime from, required DateTime backOn});
///       POST /v1/series/{id}/pause {from_date, back_on} → 201
///   Future<PauseResult> endPause(String seriesId, {DateTime? backOn});
///       POST /v1/series/{id}/end-pause {back_on}
///   Future<void> cancelPause(String seriesId);                  POST /v1/series/{id}/cancel-pause → 204
///   Errors are ApiException with the API codes (too_close_to_pickup with
///   ApiException.rideIds, needs_confirmation, not_rider_skipped, wrong_status,
///   pause_exists, no_pause, already_started, bad_range, bad_time, bad_date).
///
/// Models (core/models.dart): Ride.skipReason (SkipReason? {rider, pause}),
///   Ride.riderChanged, Series.pause (SeriesPause?), SeriesSlot.findingDriver,
///   SeriesPause{id, seriesId, from, backOn, lastDay, status: PauseStatus},
///   ChangePreview{rideId, date, pickupAt, pickupTime, cutoffAt, fits, reason,
///   driver, message, needsConfirmation}, SlotChange{weekday, direction,
///   oldPickupTime, pickupTime, firstDate, fits, reason, driver, outcome
///   ('moved'|'offered'), ridesMoved, ridesWaiting}, SlotChangeResult{weekdays,
///   series}, PauseResult{pause, ridesSkipped, ridesRestored, ridesOffered,
///   commuteDays, series}, ScheduleMonth{days, pauses, summary}, ScheduleDay
///   {date, paused, rides}, ScheduleRide{id (null: not generated), direction,
///   pickupAt, status (null: scheduled), skipReason, driver, canChange},
///   ScheduleSummary{ridesTaken, ridesTotal, ridesSkipped, paidAmount}.
///   The tests compare enum values through [isNamed] where a String would do too.
///
/// FakeRiderApi R3 rules (as backend/API.md "Skip, change and pause"):
///   * cutoff: a change is allowed iff now < min(old pickup, new pickup) − 1 h,
///     else too_close_to_pickup; skips are all or nothing.
///   * fit check: Ravi also drives another rider every weekday at 09:50, so in
///     the demo commute 07:45, 08:15 and 08:45 fit and 09:30 does NOT fit
///     (morning rides; the return at 6:30 PM fits any evening time).
///   * void addCoverRide(DateTime pickupAt, DateTime dropAt)  (test hook) gives
///     the demo driver another ride then; a ride of ours overlapping it
///     (with the 10-minute buffer) no longer fits.
///   * pause: from today on; back on 1..90 days after the start (bad_range);
///     one running/upcoming pause (pause_exists); rides past the cutoff stay
///     booked; the series is `paused` while today is inside the pause; ride
///     rows beyond the 14-day horizon are created early, already skipped.
///   * dates beyond the horizon in schedule() come back with id null.
///
/// Keys (labelKey of the label, as every button; see ui/widgets.dart):
///   skip, undo_skip, change_time (day sheet, one per ride, morning first);
///   change_anyway; pause_instead link: away_for_longer_pause_instead;
///   pause_commute, change_times (Schedule); change, end_early, cancel_pause
///   (Schedule's pause banner); end_pause_early, view_schedule (Home's paused
///   card); previous_month, next_month (Schedule's arrows);
///   pick_me_up_at / get_me_there_by: the time field, which opens the R1
///   5-minute picker (time.HH:MM); pause_from, back_on: the date fields.
///   New non-label keys:
///   schedule.day.YYYY-MM-DD  a date in Schedule's grid; its Semantics label
///                            names its style: Ridden, Booked, Skipped, Paused,
///                            Needs driver, Missed (and Today for today).
///   date.YYYY-MM-DD          a day in the app's date picker (like time.HH:MM);
///                            tapping it picks and closes. (A Material
///                            DatePickerDialog also works: see [pickDate].)
///   Buttons whose label carries data are found by label prefix:
///   "Skip {n} ride(s) on …", "Change to {time}", "Keep {old time}",
///   "Pause {from} – {last day}". Rows to tick on R3.1 are tapped by their text
///   ("Morning · …" / "Return · …"); the whole row toggles.
/// Behaviour the tests assume (beyond the spec's copy):
///   * The day sheet's Skip skips that one ride at once (rides.skip); its Undo
///     skip unskips at once when the preview fits. Change time opens
///     ChangeTimeScreen for that ride.
///   * R3.1 decides "Too close to pickup" with the app clock whenever it
///     draws a day (switching the Day chip redraws it); a 409
///     too_close_to_pickup keeps the screen open, shows "Too close to pickup"
///     and reloads the day.
///   * "Keep {old time}" leaves without changing anything; "Change to {time}"
///     and "Change anyway" save and leave.
///   * The pause screen's button is a PrimaryButton "Pause {from} – {last day}";
///     the range errors keep it disabled (or absent).
///   * Home's "End pause early" opens the date picker; picking a date ends the
///     pause (a PrimaryButton starting "End pause" is tapped if one appears).
///   * The day cell keys exist for every date drawn in the grid (days with no
///     ride too); today's label includes "Today".
/// Everything else is found by the spec's copy.
class R3Robot {
  R3Robot._(this.r2);

  final R2Robot r2;

  WidgetTester get tester => r2.tester;
  FakeRiderApi get api => r2.api;
  TestClock get clock => r2.clock;
  DateTime get now => clock.value;

  /// The demo commute with Ravi, on Home at Wed 21 Oct 9:15 AM.
  static Future<R3Robot> start(
    WidgetTester tester, {
    Size size = phoneSize,
    PushService push = const NoPush(),
    FakeRiderApi Function(DateTime Function() now)? backend,
  }) async =>
      R3Robot._(await R2Robot.start(tester, size: size, push: push, backend: backend));

  // ------------------------------------------------------------ finders

  Finder key(String k) => find.byKey(Key(k));

  /// A screen or sheet by its class name (see the header).
  static Finder screen(String typeName) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == typeName, description: typeName);

  Finder inScreen(String typeName, Finder f) => find.descendant(of: screen(typeName).first, matching: f);

  /// The [PrimaryButton] whose label starts with [prefix].
  static Finder buttonStarting(String prefix) =>
      find.byWidgetPredicate((w) => w is PrimaryButton && w.label.startsWith(prefix), description: 'PrimaryButton "$prefix…"');

  bool tappable(Finder f) => isTappable(tester, f);

  // ------------------------------------------------------------ pumping

  Future<void> settle([int frames = 10]) => r2.settle(frames);

  Future<void> tap(String k) => r2.tap(k);
  Future<void> tapFinder(Finder f) => r2.tapFinder(f);
  Future<void> tapText(String text) => r2.tapFinder(find.text(text).last);

  /// Waits (bounded) for [f] and scrolls it into view if it's in a list.
  Future<void> see(Finder f) async {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (f.evaluate().isEmpty) {
      final scrollables = find.byType(Scrollable);
      if (scrollables.evaluate().isNotEmpty) {
        try {
          await tester.scrollUntilVisible(f, 200, scrollable: scrollables.first, maxScrolls: 30);
        } on StateError {
          // not in that list
        }
      }
    }
    if (f.evaluate().isNotEmpty) {
      await tester.ensureVisible(f.first);
      await settle(3);
    }
  }

  Future<void> reopenHome() => r2.reopenHome();

  /// Sets the shared clock and opens Home again.
  Future<void> at(DateTime t) async {
    clock.value = t;
    await reopenHome();
  }

  /// Reads the demo backend outside the fake async zone.
  Future<T> read<T>(Future<T> Function() call) => r2.read(call);

  // ------------------------------------------------------------ backend

  String get seriesId => api.series!.id;

  /// The ride of [day] in [direction] as the backend has it now.
  Future<Ride> rideOn(DateTime day, [RideDirection direction = RideDirection.outbound]) async {
    final list = await read(() => api.rides(from: day, days: 1));
    return list.firstWhere((r) => r.direction == direction && r.date.year == day.year && r.date.month == day.month && r.date.day == day.day);
  }

  // ------------------------------------------------------------ screens

  /// tab.schedule → ScheduleScreen.
  Future<void> openSchedule() async {
    await tap('tab.schedule');
    await waitFor(screen('ScheduleScreen'));
  }

  /// Taps [day] in the grid (moving months with the arrows if needed) → day sheet.
  Future<void> openDay(DateTime day) async {
    final cell = key(dayKey(day));
    for (var i = 0; i < 3 && cell.evaluate().isEmpty; i++) {
      if (key('next_month').evaluate().isEmpty) break;
      await tap('next_month');
    }
    await tapFinder(cell);
    await waitFor(screen('RideActionsSheet'));
  }

  /// Closes the day sheet (drag it down / tap outside).
  Future<void> closeSheet() async {
    if (screen('RideActionsSheet').evaluate().isEmpty) return;
    await tester.tapAt(const Offset(20, 40));
    await settle();
  }

  static String dayKey(DateTime d) => 'schedule.day.${ymd(d)}';

  /// "Too close to pickup", Skip / Undo skip / Change time of the day sheet:
  /// [index] 0 is the morning ride, the last the return.
  Finder sheetButton(String k, {int index = 0}) {
    final all = inScreen('RideActionsSheet', key(k));
    return index < 0 ? all.last : all.at(index);
  }

  /// The Semantics label of [day]'s cell, which names its style.
  String dayLabel(DateTime day) {
    final f = key(dayKey(day));
    expect(f, findsOneWidget, reason: 'cell ${dayKey(day)}');
    final node = tester.getSemantics(f);
    final parts = <String>[node.label, node.value];
    node.visitChildren((c) {
      parts
        ..add(c.label)
        ..add(c.value);
      return true;
    });
    return parts.join(' ');
  }

  /// Opens the time field ([field]: pick_me_up_at or get_me_there_by) and picks [hhmm].
  Future<void> pickTime(String hhmm, {String field = 'pick_me_up_at'}) async {
    await tap(field);
    final option = key('time.$hhmm');
    for (var i = 0; i < 20 && option.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (option.evaluate().isEmpty || !_onScreen(option)) {
      final list = find.descendant(of: key('time.list'), matching: find.byType(Scrollable));
      await tester.scrollUntilVisible(option, 200, scrollable: list.first, maxScrolls: 60);
    }
    await tapFinder(option);
    await settle();
  }

  bool _onScreen(Finder f) {
    final r = tester.getRect(f.first);
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    return r.top >= 0 && r.bottom <= size.height;
  }

  /// Opens the date field [field] (pause_from, back_on, or Home's
  /// end_pause_early) and picks [d]: the app's picker (date.YYYY-MM-DD), or
  /// a Material date picker (month arrows, the day, OK).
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
    final dayText = find.descendant(of: dialog, matching: find.text('${d.day}'));
    final title = '${_months[d.month - 1]} ${d.year}';
    for (var i = 0; i < 6 && find.descendant(of: dialog, matching: find.textContaining(title)).evaluate().isEmpty; i++) {
      await tester.tap(find.byTooltip('Next month'));
      await settle(5);
    }
    await tester.tap(dayText.last);
    await settle(3);
    await tester.tap(find.descendant(of: dialog, matching: find.text('OK')));
    await settle();
  }

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  /// Waits (bounded, 3 s) for [f].
  Future<void> waitFor(Finder f) async {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(f, findsWidgets);
  }

  /// A row "{label} … {value}" as one text or as two texts in one Row.
  bool rowShows(String label, String value) {
    if (find.textContaining(RegExp('${RegExp.escape(label)}\\D*\\b${RegExp.escape(value)}\\b')).evaluate().isNotEmpty) {
      return true;
    }
    final labels = find.textContaining(label);
    for (final e in labels.evaluate()) {
      final row = find.ancestor(of: find.byWidget(e.widget), matching: find.byType(Row));
      if (row.evaluate().isEmpty) continue;
      if (find.descendant(of: row.first, matching: find.text(value)).evaluate().isNotEmpty) return true;
    }
    return false;
  }
}

// ------------------------------------------------------------ dates and names

/// Days of the demo story (2026).
final wed21Oct = DateTime(2026, 10, 21);
final thu22Oct = DateTime(2026, 10, 22);
final fri23Oct = DateTime(2026, 10, 23);
final mon26Oct = DateTime(2026, 10, 26);
final tue27Oct = DateTime(2026, 10, 27);
final wed28Oct = DateTime(2026, 10, 28);
final thu29Oct = DateTime(2026, 10, 29);
final fri30Oct = DateTime(2026, 10, 30);
final mon2Nov = DateTime(2026, 11, 2);
final wed4Nov = DateTime(2026, 11, 4);
final mon9Nov = DateTime(2026, 11, 9);
final wed11Nov = DateTime(2026, 11, 11);

/// 8:40 AM and 6:30 PM: the demo commute's times, in minutes.
const morningTime = 520;
const returnTime = 1110;

/// In the demo backend, 08:45 / 08:15 / 07:45 fit Ravi's day, 09:30 doesn't.
const fitsTime = 525; // 08:45
const earlierFits = 495; // 08:15
const notFitTime = 570; // 09:30

/// "2026-10-28"
String ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The local time of [day] at [minutes] after midnight.
DateTime atTime(DateTime day, int minutes) => DateTime(day.year, day.month, day.day, minutes ~/ 60, minutes % 60);

/// "8:40 AM" for 520.
String clock12(int minutes) {
  final h24 = minutes ~/ 60;
  final h = h24 % 12 == 0 ? 12 : h24 % 12;
  return '$h:${(minutes % 60).toString().padLeft(2, '0')} ${h24 < 12 ? 'AM' : 'PM'}';
}

/// "28 Oct"
String dayMonth(DateTime d) => '${d.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]}';

/// The name of an enum value or a string, flattened: needsDriver,
/// 'needs_driver' and 'Needs driver' all become 'needsdriver'.
String? flat(Object? v) {
  if (v == null) return null;
  final s = v is Enum ? v.name : v.toString();
  return s.replaceAll(RegExp(r'[_\s-]'), '').toLowerCase();
}

/// Whether [v] (enum or string) is [name] ('needs_driver', 'pause', …).
bool isNamed(Object? v, String name) => flat(v) == flat(name);

/// A matcher for an [ApiException] with [code].
Matcher apiError(String code) => isA<ApiException>().having((e) => e.code, 'code', code);

/// The code an API call fails with, or null.
Future<String?> errorCode(Future<Object?> Function() call) async {
  try {
    await call();
    return null;
  } on ApiException catch (e) {
    return e.code;
  }
}
