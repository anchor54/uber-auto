/// D5, the monthly renewal: the backend's pure rules
/// (backend/internal/drivers/renewal.go), for the demo backend. Dates are
/// local days. A driver paid through `subscription_until` owes the month
/// that starts the day after: due on its 1st, grace to the 4th at 23:59,
/// paused by the first sweep after that unless a claim younger than 3 days
/// waits. Riders are held for 7 days (the pause day and 6 more).
library;

import 'models.dart';
import 'schedule.dart';

/// The grace ends this many days after the 1st (the 4th).
const renewalGraceDays = 3;

/// The plan card turns "due" this many days before the 1st.
const renewalDueDaysBefore = 3;

/// A claim this young holds off the pause.
const claimHoldsFor = Duration(hours: 72);

/// hold_until = pause day + 6.
const renewalHoldDays = 6;

/// A month may be claimed from 4 days before it starts.
const claimEarlyDays = 4;

DateTime monthStartOf(DateTime d) => DateTime(d.year, d.month);

DateTime monthEndOf(DateTime d) => DateTime(d.year, d.month + 1, 0);

/// The last day to pay a fee due on [due] (the 4th).
DateTime renewalGraceEnd(DateTime due) => addDays(dateOnly(due), renewalGraceDays);

/// The month a live or paused driver pays for next: the month after
/// [paidUntil], or this month when that is further back.
(DateTime, DateTime) renewalPeriod(DateTime? paidUntil, DateTime today) {
  var start = monthStartOf(today);
  if (paidUntil != null) {
    final due = addDays(dateOnly(paidUntil), 1);
    if (due.isAfter(start)) start = due;
  }
  start = monthStartOf(start);
  return (start, monthEndOf(start));
}

/// Whether a live driver paid through [paidUntil] is paused on [today] at
/// [now]: the grace is over, the month isn't [confirmed], and no claim is
/// younger than 3 days ([latestClaim]: the newest claim still waiting).
bool renewalLapses(DateTime? paidUntil, DateTime today, DateTime now, {required bool confirmed, DateTime? latestClaim}) {
  if (paidUntil == null || confirmed) return false;
  if (!dateOnly(today).isAfter(renewalGraceEnd(addDays(dateOnly(paidUntil), 1)))) return false;
  if (latestClaim != null && now.difference(latestClaim) < claimHoldsFor) return false;
  return true;
}

/// Whether a claim for the month starting [periodStart] may be made on [today].
bool renewalClaimAllowed(DateTime periodStart, DateTime today) => !dateOnly(today).isBefore(addDays(periodStart, -claimEarlyDays));

/// The plan card's state for a live or paused driver.
RenewalState renewalStateOf(DriverStatus status, DateTime? paidUntil, DateTime today, {required bool claimWaiting}) {
  if (status == DriverStatus.paused) return RenewalState.paused;
  if (claimWaiting) return RenewalState.claimed;
  final (start, _) = renewalPeriod(paidUntil, today);
  return dateOnly(today).isBefore(addDays(start, -renewalDueDaysBefore)) ? RenewalState.paid : RenewalState.due;
}

/// Whole days from [today] to the grace end of a fee due on [due] (0 on the
/// 4th: "Due today").
int renewalDaysLeft(DateTime due, DateTime today) {
  final n = daysBetweenInclusive(dateOnly(today), renewalGraceEnd(due)) - 1;
  return n < 0 ? 0 : n;
}

/// "December".
String monthName(DateTime d) => formatMonth(d).split(' ').first;
