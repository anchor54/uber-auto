import 'package:driver/core/fake_api.dart';
import 'package:driver/ui/widgets.dart' show PrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'd1_robot.dart' show rupees;
import 'd4_robot.dart';
import 'driver_harness.dart';

export 'd1_robot.dart' show rupees;
export 'd4_robot.dart';

/// Drives flow D5 ("D5: Subscription Renewal", driver side) the way Ravi
/// would: the Earnings tab and its plan card (D5.1), Renewal due (D5.2),
/// Account paused (D5.3) and the Today chip. Shared by the D5 widget tests,
/// test/flows/d5_flow_test.dart and the fake-backend rule tests.
///
/// The running example (spec "The monthly calendar"): Ravi, auto, ₹1199 a
/// month, paid through Mon 30 Nov 2026; Priya Mon/Wed/Fri 08:30 and Ankit
/// every weekday 09:50 (D3's seeded run, 14 days from the clock's today).
///   27 Nov  paid, may already claim December (4 days before the month)
///   28 Nov  due ("December fee due · 6 days left", chip "Due · 6 days left")
///   1 Dec   due, 3 days left; no new offers, rides go ahead
///   4 Dec   "December fee due today", chip "Due today"; grace ends 23:59
///   5 Dec   first sweep: paused, hold until Fri 11 Dec
///   12 Dec  hold passed: "Your riders have been offered to other drivers."
/// Day counts follow the Go backend (internal/drivers/renewal.go DaysLeft:
/// whole days from today to the grace end, the 4th).
///
/// =====================================================================
/// NAMES THE D5 TESTS RELY ON (agreed with the implementer)
/// =====================================================================
///
/// Screens and widgets (found by runtimeType NAME, so file paths don't matter):
///   EarningsScreen   D5.1, the Earnings tab of DriverShell (replaces the
///                    "coming soon" placeholder); reads earnings(month) and
///                    plan() each time it opens.
///   PausedBanner     D5.3's content (or its banner) shown on the Today tab
///                    instead of the run while the driver is paused.
///   D5.2 Renewal due is PlanScreen (extended) or RenewalScreen: the tests
///   don't use the class name, only its copy, opened by "Pay now" on the
///   plan card. D5.3 also opens from "Pay and reactivate" on the plan card.
///   TodayScreen (D3) shows the header chip from plan().renewal.label while
///   the renewal is due.
///
/// DriverApi (core/api.dart), on FakeDriverApi and HttpDriverApi:
///   plan()  GET /v1/driver/plan → Plan (the D1 PlanQuote, extended or
///           renamed; the tests never name the class) with D1's fields
///           (label, monthlyPrice, amountDue, periodStart, periodEnd,
///           reference, payeeUpi, status, latestPayment) plus
///             state            RenewalState (enum or String): paid | due | claimed | paused
///                              (null / pre-live allowed for approved drivers)
///             subscriptionUntil DateTime?   dueDate DateTime?   graceEnd DateTime?
///             holdUntil        DateTime?    latestClaim SubscriptionPayment?
///             renewal          Renewal?  (NULLABLE: null before live)
///   Renewal: state (RenewalState), month (String "December"), label
///           (String), chip (String?), daysLeftToPay (int?), payByLabel
///           (String "Fri 4 Dec, 11:59 PM"), holdPassed (bool), riders
///           (List<PausedRider>, never null, [] when not paused), claimOpen
///           (bool), canClaim (bool), warning (String or String?).
///   PausedRider (renewal.riders): name, firstName, rides (int), covered (int), coverLine
///           (String "2 of 4 rides covered").
///   claimPayment({DateTime? periodStart})  POST /v1/driver/payments
///           {period_start: "YYYY-MM-DD"} (D1's call; live and paused drivers
///           may claim: 409 not_due, already_claimed; 422 bad_period).
///   earnings([DateTime? month])  GET /v1/driver/earnings?month=YYYY-MM → Earnings:
///           monthName (String), total, upi, cash, upiCount, cashCount,
///           commission, notPaid, notPaidCount, rides (all int),
///           unpaidRides (List: rideId, date, pickupTime (minutes), riderName,
///           fare, mark PaymentMark? (null: unmarked)),
///           regularRiders (List: name, initials, days, ways, since, fare, line).
///           422 bad_month.
///
/// FakeDriverApi D5 behaviour (backend/API.md "Subscription renewal (D5)" on
/// the injected clock; the D5 state is worked out from the clock whenever it
/// is read, like the D4 catch-ups):
///   state / labels / chip / days left / warning / riders as the Go backend
///   writes them (see the calendar above). offers() is 403 not_eligible while
///   paused AND during grace (subscription_until before today). A paused
///   driver's assigned rides from the pause day to hold_until leave run()
///   (they go to one-ride offers, so D4's coverTaken works on them); his
///   slots keep him. adminConfirmPayment() on a renewal claim: confirmed,
///   subscription_until = the month's end, paused → live, held rides with no
///   cover come back to run(); covered rides stay with the cover. Pushes on
///   [pushes]: `driver_payment_confirmed` (live renewal),
///   `driver_reactivated` (paused → live), `driver_paused` (lapse).
///   Hooks (synchronous, like D1's admin hooks):
///     void setSubscriptionUntil(DateTime until)  sets the demo driver Ravi's
///                                     subscription_until (callable right after
///                                     construction, before sign-in)
///     void lapseNow()                 runs subscription_lapse now: pauses the
///                                     signed-in driver iff live, today >
///                                     subscription_until + 4 days, no confirmed
///                                     payment for the month and no claim under
///                                     72 h old; paused_at = now, hold_until =
///                                     today + 6. Idempotent; no-op otherwise.
///     adminConfirmPayment(), adminRejectPayment(String reason)   (D1's)
///     coverTaken(String rideId, String name), Offer addRideOffer()   (D4's)
///   (setToday is not used: the tests move the shared ManualClock.)
///
/// Keys: labelKey of the label: pay_now, pay_and_reactivate, manage (plan
///   card); the D2/D3 keys tab.today / tab.requests / tab.earnings /
///   tab.account, requests.interested.{offerId}, back. The "I've paid ₹1199"
///   buttons are found as a PrimaryButton whose label starts with "I've paid"
///   (straight or curly apostrophe). Everything else by the spec's copy.
class D5Robot extends D4Robot {
  D5Robot(super.tester, super.h);

  // ------------------------------------------------------------ finders

  /// A PrimaryButton whose label (apostrophes straightened) starts with [prefix].
  static Finder button(String prefix) => find.byWidgetPredicate(
      (w) => w is PrimaryButton && w.label.replaceAll('’', "'").startsWith(prefix),
      description: 'PrimaryButton "$prefix…"');

  /// "I've paid ₹1199" (D5.2) or "I've paid ₹1199, reactivate" (D5.3).
  static Finder get ivePaid => button("I've paid");

  /// Text containing [s], with curly apostrophes read as straight ones.
  static Finder text(String s) => find.byWidgetPredicate((w) {
        String? t;
        // Text only: every Text builds a RichText too, which would count twice.
        if (w is Text) t = w.data ?? w.textSpan?.toPlainText();
        return t != null && t.replaceAll('’', "'").contains(s);
      }, description: 'text containing "$s"');

  /// The key [k] if it is there, else the visible text [label].
  Finder keyOrText(String k, String label) => key(k).evaluate().isNotEmpty ? key(k) : find.text(label);

  // ------------------------------------------------------------ backend

  /// Ravi's plan as the backend has it now (`plan()`'s type is inferred).
  Future<String?> planState() async => flat((await read(api.plan)).state);

  // ------------------------------------------------------------ navigation

  /// Pops pushed screens (NavigateScreen, D5.2, D5.3 …) until the bottom
  /// bar can be tapped again.
  Future<void> backToTabs() async {
    for (var i = 0; i < 4 && key('tab.today').hitTestable().evaluate().isEmpty; i++) {
      final navs = find.byType(Navigator);
      if (navs.evaluate().isEmpty) break;
      await tester.state<NavigatorState>(navs.last).maybePop();
      await settle(5);
    }
  }

  /// Opens tab [name] afresh (taps another tab first so it reads again).
  Future<void> openTab(String name) async {
    await backToTabs();
    await tap(name == 'tab.requests' ? 'tab.today' : 'tab.requests');
    await tap(name);
    await settle();
  }

  /// D5.1, read again.
  Future<void> openEarnings() async {
    await openTab('tab.earnings');
    await waitFor(D4Robot.screen('EarningsScreen'));
    expect(D4Robot.screen('EarningsScreen'), findsOneWidget);
  }

  /// The Today tab, read again (while paused it shows D5.3 instead of the run).
  Future<void> openTodayTab() => openTab('tab.today');

  /// Earnings → "Pay now" on the plan card: D5.2.
  Future<void> openRenewalDue() async {
    await openEarnings();
    await see(keyOrText('pay_now', 'Pay now'));
    await tapFinder(keyOrText('pay_now', 'Pay now').first);
    await waitFor(text('plan fee is due'));
  }

  /// Earnings → "Pay and reactivate" on the plan card: D5.3.
  Future<void> openPausedFromEarnings() async {
    await openEarnings();
    await see(keyOrText('pay_and_reactivate', 'Pay and reactivate'));
    await tapFinder(keyOrText('pay_and_reactivate', 'Pay and reactivate').first);
    await waitFor(text('Your account is paused'));
  }

  /// Taps "I've paid ₹…" (D5.2 or D5.3) on the screen now open; ends on
  /// "Checking your payment".
  Future<void> claimInApp() async {
    await see(ivePaid);
    expect(enabledButton(ivePaid), isTrue, reason: "I've paid is active");
    await tapFinder(ivePaid.first);
    await waitFor(text('Checking your payment'));
  }

  /// Whether the first widget [f] finds (a PrimaryButton) can be tapped.
  bool enabledButton(Finder f) {
    if (f.evaluate().isEmpty) return false;
    final b = tester.widget<PrimaryButton>(f.first);
    return b.onPressed != null && !b.loading;
  }

  /// Whether some text on screen (scrolled to) contains [s].
  Future<bool> showsText(String s) async {
    final f = text(s);
    await see(f);
    return f.evaluate().isNotEmpty;
  }
}

// ---------------------------------------------------------------- dates

/// Fri 27 Nov 2026, 10:00: paid through 30 Nov, December may be claimed.
final d5Now = DateTime(2026, 11, 27, 10);
final nov26 = DateTime(2026, 11, 26, 10);
final nov28 = DateTime(2026, 11, 28, 10);
final nov30 = DateTime(2026, 11, 30);
final dec1 = DateTime(2026, 12, 1);
final dec4 = DateTime(2026, 12, 4);
final dec11 = DateTime(2026, 12, 11);
final dec31 = DateTime(2026, 12, 31);

/// The first sweep after the grace: Sat 5 Dec 00:05.
final dec5Sweep = DateTime(2026, 12, 5, 0, 5);

/// Sun 6 Dec 08:00: Ravi opens the app paused.
final dec6 = DateTime(2026, 12, 6, 8);

bool sameDate(DateTime? a, DateTime b) => a != null && a.year == b.year && a.month == b.month && a.day == b.day;

/// "₹1199" or "₹1,199".
RegExp get priceRe => rupees(1199);

/// The demo backend for D5: Ravi live and paid through [paidTill] (30 Nov),
/// his D3 run (Priya Mon/Wed/Fri 08:30, Ankit weekdays 09:50) from [now].
FakeDriverApi d5Backend(DateTime Function() now, {DateTime? paidTill, bool offers = false}) =>
    FakeDriverApi(now: now, seed: offers, seedRun: true)..setSubscriptionUntil(paidTill ?? nov30);

/// The driver app on [d5Now] (or [now]) with [d5Backend], not yet signed in.
Future<D5Robot> d5App(WidgetTester tester, {DateTime? now, Size size = phoneSize, DateTime? paidTill}) async {
  final h = await pumpDriverApp(tester, now: now ?? d5Now, size: size, backend: (clock) => d5Backend(clock, paidTill: paidTill));
  return D5Robot(tester, h);
}

/// [d5App], signed in as Ravi (while live), the clock then moved to [at].
Future<D5Robot> d5SignedIn(WidgetTester tester, {DateTime? now, DateTime? at, Size size = phoneSize}) async {
  final r = await d5App(tester, now: now, size: size);
  await r.signIn();
  if (at != null) await r.at(at);
  return r;
}

/// Signed in, unpaid, the 5 Dec sweep has paused Ravi; the clock at [at]
/// (6 Dec 08:00 by default).
Future<D5Robot> d5Paused(WidgetTester tester, {DateTime? at, Size size = phoneSize}) async {
  final r = await d5SignedIn(tester, size: size, at: dec5Sweep);
  r.api.lapseNow();
  await r.at(at ?? dec6);
  return r;
}
