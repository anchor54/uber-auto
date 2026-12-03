import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/models.dart';
import 'package:rider/core/push.dart';

import 'app_harness.dart';
import 'r3_robot.dart';
import 'series_fixtures.dart';

export 'r3_robot.dart';
export 'series_fixtures.dart';

/// Drives flow R5 ("R5: Account and Cancelling", rider side) the way a rider
/// would, on top of the R2/R3 demo commute (Home → Embassy Tech Village,
/// every weekday 8:40 AM, back 6:30 PM, a sedan with Ravi, first ride Thu 22
/// Oct 2026; the clock starts Wed 21 Oct 9:15 AM once Ravi is picked).
///
/// The spec's Priya example (Fri 27 Nov) maps onto the demo week: Priya ends
/// on Wed 21 Oct with Fri 23 Oct 6:30 PM as her last ride, so "Ends Fri 23
/// Oct"; End now on Wed 21 Oct gives "Ended 21 Oct".
///
/// =====================================================================
/// NAMES THE R5 TESTS RELY ON
/// (agreed: screen classes, RiderApi methods, model class names and
/// EndPreview.lastRideChoices; the fields below are this file's assumption,
/// kept in this one header so a different choice is fixed in one place)
/// =====================================================================
///
/// Screens / sheets, found by class NAME only (no import of their files):
///   AccountScreen       R5.1, opened by tab.account (the bottom bar's Account).
///   RideHistoryScreen   R5.2, opened by Account's "View" (key view).
///   EndCommuteScreen    R5.3 "End your commute", opened from a series card's
///                       sheet (End commute, key end_commute).
///   UsualPaymentSheet   "Change payment", opened by Account's "Change" (key change).
///   R5.4 is a state of the series card on Home and Account (no new class).
///   Kept: PauseScreen (R3.4), WelcomeScreen (R1.1, key welcome.phone),
///   home.empty / home.commute (Home's card).
///
/// RiderApi (core/api.dart), on FakeRiderApi and HttpRiderApi:
///   Future<AccountSummary> account();                 GET  /v1/account
///   Future<HistoryMonth> history(DateTime month);     GET  /v1/rides/history?month=YYYY-MM
///       (month: any DateTime in the month) 422 bad_month
///   Future<Series> setUsualPayment(String seriesId, PaymentMethod method);
///                                                     POST /v1/series/{id}/usual-payment {usual_payment}
///       409 ended
///   Future<EndPreview> endPreview(String seriesId);   POST /v1/series/{id}/end/preview
///       409 wrong_status
///   endSeries(String seriesId, {String? lastRideId, bool now = false, String? reason})
///                                                     POST /v1/series/{id}/end
///       body {last_ride_id, reason} or {now: true, reason}; reason = API code
///       (changing_job, working_from_home, too_expensive, unhappy_with_rides,
///       something_else). 409 too_close_to_pickup, wrong_status; 422 not_a_future_ride.
///       Returns an object with: series (Series), endsOn (DateTime?), ended (bool),
///       ridesCancelled (List<String>).
///   keepSeries(String seriesId)                       POST /v1/series/{id}/keep
///       Returns an object with: series, ridesRestored, ridesOffered (List<String>).
///       409 already_ended, no_end_scheduled.
///   Future<void> signOut();                           POST /v1/auth/sign-out → 204
///       afterwards restoreSession() is null.
///   markPaid (R2) now also: 409 too_late more than 7 days after the ride ended.
///
/// Models (core/models.dart), fields used:
///   Series.endsOn (DateTime?), Series.endReason (String?), Series.endedAt (DateTime?)
///   Ride.cancelReason ('series_ended'), RideStatus.cancelled
///   AccountSummary{name, phone, usualPayment (PaymentMethod?), series, past}
///       series / past: lists of cards; a card has id (the series id),
///       chip (String: "Active", "Paused until Mon 26 Oct", "Finding your driver",
///       "No driver yet", "Ends Fri 23 Oct", "Ended 21 Oct"), lastRideLine (String?)
///   EndPreview{driverName, lastRideChoices}
///       a choice: rideId, pickupAt (DateTime), label, buttonLabel ("End after Fri 23 Oct"),
///       cancelCount (int)
///   HistoryMonth{rides}; a row: id, outcome (enum or String: completed,
///       skipped, missed, no_driver; compared with isNamed), paidMark
///       (PaymentMethod?), paidLabel ("UPI" | "Cash" | "Not marked"), canMarkPaid (bool)
///
/// FakeRiderApi R5 rules (as backend/API.md "Account and ending a series"):
///   * last-ride choices: rides assigned or needs_driver more than 1 h away, in
///     pickup order (never skipped or cancelled); choosing one less than 1 h
///     away → too_close_to_pickup; a skipped/past/foreign ride → not_a_future_ride.
///   * end with a last ride: ends_on = its date, rides after it cancelled
///     (series_ended), rider-skipped rides stay skipped; the series stays
///     active until the first read after local midnight past ends_on (the
///     sweep runs on every read, as pauses do), then `ended`.
///   * End now: every booked ride ahead cancelled, `ended` at once, ends_on today.
///   * keep: cancelled rides back to assigned when they still fit Ravi's day
///     (addCoverRide makes one not fit → needs_driver, in ridesOffered).
///   * history: past rides with an outcome only, newest first; bad_month for a
///     future month or more than 5 months back.
///   No new hooks are needed: the R2 hooks (driverOnMyWay/arrive/start/end with
///   rideId) complete rides, and moving the shared clock ends series.
///
/// Keys (labelKey of the label; the rest by the spec's copy):
///   tab.home / tab.schedule / tab.account; change (usual payment), view (ride
///   history), sign_out (Account and its confirm dialog: the last one is the
///   dialog's); change_times, pause_commute, end_commute (the series sheet);
///   keep_my_commute (R5.3 and the R5.4 card); mark_paid, paid_by_upi,
///   paid_in_cash (R5.2); pause_instead (R5.3's link, else its text);
///   back. The R5.3 end button is the PrimaryButton whose label starts with
///   "End after" / is "End now"; a confirm dialog, if shown, is confirmed by its
///   button starting "End". Last-ride choices are tapped by their text
///   ("{day} {date}, {time}", time as 18:30 or 6:30 PM); "End now (no more
///   rides)" by its text. Reasons and payment options by their text. The
///   series card opens its sheet when its chip is tapped.
class R5Robot {
  R5Robot._(this.r3) : seriesId = r3.seriesId;

  final R3Robot r3;

  WidgetTester get tester => r3.tester;
  FakeRiderApi get api => r3.api;
  TestClock get clock => r3.clock;
  DateTime get now => clock.value;
  /// The demo commute's id, fixed at start (series added later don't change it).
  final String seriesId;

  /// The demo commute with Ravi, on Home at Wed 21 Oct 9:15 AM.
  static Future<R5Robot> start(
    WidgetTester tester, {
    Size size = phoneSize,
    PushService push = const NoPush(),
    FakeRiderApi Function(DateTime Function() now)? backend,
  }) async =>
      R5Robot._(await R3Robot.start(tester, size: size, push: push, backend: backend));

  // ------------------------------------------------------------ finders

  static Finder screen(String typeName) => R3Robot.screen(typeName);
  static Finder get account => screen('AccountScreen');
  static Finder get history => screen('RideHistoryScreen');
  static Finder get endScreen => screen('EndCommuteScreen');
  static Finder get paymentSheet => screen('UsualPaymentSheet');

  Finder key(String k) => find.byKey(Key(k));

  /// `Text` widgets only (not the RichText inside them), exact or containing.
  static Finder text(String s) => find.byWidgetPredicate((w) => w is Text && (w.data ?? w.textSpan?.toPlainText()) == s, description: 'Text "$s"');
  static Finder textHas(Pattern p) => find.byWidgetPredicate(
      (w) => w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').contains(p),
      description: 'Text containing "$p"');

  /// A last-ride choice for [day] at [minutes] after midnight: "Fri 23 Oct, 18:30"
  /// or "Fri 23 Oct, 6:30 PM" (any separator).
  static Finder choice(DateTime day, int minutes) {
    final d = RegExp.escape('${shortWeekday(day)} ${dayMonth(day)}');
    final re = RegExp('$d\\D{0,4}(${RegExp.escape(hhmm(minutes))}|${RegExp.escape(clock12(minutes))})');
    return textHas(re);
  }

  bool tappable(Finder f) => isTappable(tester, f);

  // ------------------------------------------------------------ pumping

  Future<void> settle([int frames = 10]) => r3.settle(frames);
  Future<void> tap(String k) => r3.tap(k);
  Future<void> tapFinder(Finder f) => r3.tapFinder(f);
  Future<void> see(Finder f) => r3.see(f);
  Future<void> waitFor(Finder f) => r3.waitFor(f);
  Future<T> read<T>(Future<T> Function() call) => r3.read(call);

  /// Taps the Back button of the top screen (pushed screens cover the tab bar).
  Future<void> back() async {
    await tapFinder(key('back').last);
    await settle();
  }

  /// Goes Back until the tab bar is there, then opens [tab].
  Future<void> openTab(String tab) async {
    for (var i = 0; i < 4 && (endScreen.evaluate().isNotEmpty || history.evaluate().isNotEmpty); i++) {
      await back();
    }
    await tap('tab.$tab');
    await settle();
  }

  // ------------------------------------------------------------ screens

  Future<void> openAccount() async {
    await openTab('account');
    await waitFor(account);
  }

  Future<void> openHome() async {
    await openTab('home');
    await settle();
  }

  /// Sets the shared clock and opens [where] again so it reads the backend.
  Future<void> at(DateTime t, {bool accountTab = true}) async {
    clock.value = t;
    await openTab('home');
    if (accountTab) await openAccount();
  }

  /// Account → tap the series card with [chip] → its sheet.
  Future<void> openSeriesSheet({String chip = 'Active'}) async {
    final f = find.descendant(of: account.first, matching: text(chip));
    await see(f);
    await tapFinder(f.first);
    await waitFor(key('end_commute'));
  }

  /// Account → series sheet → End commute → R5.3.
  Future<void> openEnd({String chip = 'Active'}) async {
    await openSeriesSheet(chip: chip);
    await tap('end_commute');
    await waitFor(endScreen);
  }

  Future<void> pickLastRide(DateTime day, int minutes) async {
    final f = choice(day, minutes);
    await see(f);
    await tapFinder(f.first);
  }

  Future<void> pickEndNow() async {
    final f = textHas('End now (no more rides)');
    await see(f);
    await tapFinder(f.first);
  }

  Future<void> pickReason(String label) async {
    final f = text(label);
    await see(f);
    await tapFinder(f.first);
  }

  /// Taps the orange end button ("End after …" / "End now") and confirms if asked.
  Future<void> tapEnd(String labelPrefix) async {
    final f = R3Robot.buttonStarting(labelPrefix);
    await see(f);
    await tapFinder(f.first);
    await confirmIfAsked();
  }

  /// Confirms a dialog whose button starts with "End", if one is open.
  Future<void> confirmIfAsked() async {
    final dialog = find.byWidgetPredicate((w) => w is AlertDialog || w is Dialog);
    if (dialog.evaluate().isEmpty) return;
    final btn = find.descendant(
      of: dialog.first,
      matching: find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith('End')),
    );
    if (btn.evaluate().isNotEmpty) {
      await tester.tap(btn.last);
      await settle();
    }
  }

  /// Ends the series with ([day], [minutes]) as the last ride.
  Future<void> endAfter(DateTime day, int minutes, {String? reason}) async {
    await openEnd();
    await pickLastRide(day, minutes);
    if (reason != null) await pickReason(reason);
    await tapEnd('End after');
  }

  Future<void> endNow({String? reason}) async {
    await openEnd();
    await pickEndNow();
    if (reason != null) await pickReason(reason);
    await tapEnd('End now');
  }

  /// Account → View → R5.2.
  Future<void> openHistory() async {
    await see(key('view'));
    await tap('view');
    await waitFor(history);
  }

  /// Account → Change → UsualPaymentSheet → [method]; saves if a save button shows.
  Future<void> changeUsualPayment(PaymentMethod method) async {
    await see(key('change'));
    await tap('change');
    await waitFor(paymentSheet);
    await tapFinder(find.descendant(of: paymentSheet.first, matching: text(method.label)).first);
    for (final k in const ['save', 'done', 'use_this']) {
      if (key(k).evaluate().isNotEmpty) {
        await tap(k);
        break;
      }
    }
    await settle();
  }

  /// Account → Sign out → confirm.
  Future<void> signOut() async {
    await see(key('sign_out'));
    await tap('sign_out');
    await settle();
    final confirm = key('sign_out');
    if (confirm.evaluate().length > 1) {
      await tester.tap(confirm.last);
    } else {
      final dlg = find.descendant(of: find.byType(AlertDialog), matching: text('Sign out'));
      if (dlg.evaluate().isNotEmpty) await tester.tap(dlg.last);
    }
    await settle();
  }

  // ------------------------------------------------------------ backend

  Future<Series> backendSeries([String? id]) => read(() => api.getSeries(id ?? seriesId));

  Future<Ride> rideOn(DateTime day, [RideDirection d = RideDirection.outbound]) => r3.rideOn(day, d);

  /// Plays [day]'s ride in [direction] through to completed with the R2 hooks,
  /// on the shared clock (left at the drop-off).
  Future<Ride> complete(DateTime day, [RideDirection d = RideDirection.outbound]) async {
    final minutes = d == RideDirection.outbound ? morningTime : returnTime;
    final id = (await rideOn(day, d)).id;
    clock.value = atTime(day, minutes - 10);
    api.driverOnMyWay(rideId: id);
    clock.value = atTime(day, minutes);
    api.arrive(rideId: id);
    clock.value = atTime(day, minutes + 2);
    api.start(rideId: id);
    clock.value = atTime(day, minutes + 45);
    return api.end(rideId: id);
  }

  /// A second series for the rider (a Saturday auto to Koramangala), as the
  /// backend made it: finding_driver (or no_driver_found when nobody is eligible).
  Future<Series> addSeries({RideType type = RideType.auto, Set<int> weekdays = const {6}, String dropId = 'koramangala'}) =>
      read(() => api.createSeries(commuteRequest(
            drop: demoPlaces.firstWhere((p) => p.id == dropId),
            weekdays: weekdays,
            time: 600,
            returnTrip: false,
            rideType: type,
          )));
}

// ------------------------------------------------------------ dates

final sat24Oct = DateTime(2026, 10, 24);
final sat31Oct = DateTime(2026, 10, 31);

/// "Fri"
String shortWeekday(DateTime d) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1];

/// "Fri 23 Oct"
String dayLabel(DateTime d) => '${shortWeekday(d)} ${dayMonth(d)}';
