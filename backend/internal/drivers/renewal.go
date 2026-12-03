package drivers

// D5, the monthly renewal: pure rules. Dates are local dates at midnight UTC
// (as scheduling.DateOf gives them). A driver paid through
// subscription_until owes the month that starts the day after: it is due on
// its 1st, the grace runs to the 4th at 23:59, and the first sweep after
// that pauses an unpaid driver unless a claim younger than 3 days waits for
// the admin. Riders are held for the paused driver for 7 days (the pause day
// and 6 more), then released.

import (
	"time"
)

// Renewal timing.
const (
	// GraceDays: the grace ends this many days after the 1st (the 4th).
	GraceDays = 3
	// ReminderDaysBefore: the first reminder goes 3 days before the 1st.
	ReminderDaysBefore = 3
	// ReminderHour is when reminders go (local).
	ReminderHour = 10
	// ClaimHoldsFor: a claim this young holds off the pause.
	ClaimHoldsFor = 72 * time.Hour
	// HoldDays: hold_until = pause day + 6 (7 days in all).
	HoldDays = 6
	// ClaimEarlyDays: a claim for a month is allowed from 4 days before it.
	ClaimEarlyDays = 4
)

// Reminder kinds.
const (
	ReminderBeforeDue = "before_due"
	ReminderDue       = "due"
	ReminderLastDay   = "last_day"
)

// Renewal states (subscription.get).
const (
	StatePaid    = "paid"
	StateDue     = "due"
	StateClaimed = "claimed"
	StatePaused  = "paused"
)

func date(y int, m time.Month, d int) time.Time { return time.Date(y, m, d, 0, 0, 0, 0, time.UTC) }

// MonthStart is the first day of [d]'s month.
func MonthStart(d time.Time) time.Time { return date(d.Year(), d.Month(), 1) }

// MonthEnd is the last day of [d]'s month.
func MonthEnd(d time.Time) time.Time { return date(d.Year(), d.Month()+1, 0) }

// DueDate is the day the month after [paidUntil] is due: the next day (the
// 1st when paidUntil is a month's end).
func DueDate(paidUntil time.Time) time.Time { return paidUntil.AddDate(0, 0, 1) }

// GraceEnd is the last day of the grace for a fee due on [due]: the 4th.
func GraceEnd(due time.Time) time.Time { return due.AddDate(0, 0, GraceDays) }

// HoldUntil is the last day riders are held for a driver paused on [today].
func HoldUntil(today time.Time) time.Time { return today.AddDate(0, 0, HoldDays) }

// ReminderDay is the local date a reminder of [kind] goes for the month
// starting [periodStart]: 3 days before the 1st (the 28th of a 30-day month,
// the 26th of February), the 1st, and the 3rd.
func ReminderDay(periodStart time.Time, kind string) time.Time {
	switch kind {
	case ReminderBeforeDue:
		return periodStart.AddDate(0, 0, -ReminderDaysBefore)
	case ReminderDue:
		return periodStart
	case ReminderLastDay:
		return GraceEnd(periodStart).AddDate(0, 0, -1)
	}
	return time.Time{}
}

// ReminderKinds in the order they go.
var ReminderKinds = []string{ReminderBeforeDue, ReminderDue, ReminderLastDay}

// DueReminder is the reminder that should have gone by [now] (local wall
// clock as a date and minute of day) for the month starting [periodStart]:
// the latest kind whose day and 10:00 have passed, while the grace lasts.
// Only the latest one: a sweep down on the 28th doesn't send that reminder
// late on the 1st as well. "" when none is due.
func DueReminder(periodStart, today time.Time, minuteOfDay int) string {
	if today.After(GraceEnd(periodStart)) {
		return ""
	}
	out := ""
	for _, k := range ReminderKinds {
		day := ReminderDay(periodStart, k)
		if today.After(day) || (today.Equal(day) && minuteOfDay >= ReminderHour*60) {
			out = k
		}
	}
	return out
}

// ReminderPeriod is the month a reminder on [today] is about: the coming
// month from the 5th on (the first reminder is 3 days before the 1st), else
// this month.
func ReminderPeriod(today time.Time) time.Time {
	if today.Day() <= GraceDays+1 {
		return MonthStart(today)
	}
	return MonthStart(today).AddDate(0, 1, 0)
}

// Lapses tells whether a live driver paid through [paidUntil] is paused on
// [today] at [now]: the grace for the month after paidUntil is over, no
// payment for that month is confirmed, and no claim of theirs is younger
// than 3 days ([latestClaim] is the newest claim still waiting, or nil).
func Lapses(paidUntil *time.Time, today, now time.Time, confirmed bool, latestClaim *time.Time) bool {
	if paidUntil == nil || confirmed {
		return false
	}
	if !today.After(GraceEnd(DueDate(*paidUntil))) {
		return false
	}
	if latestClaim != nil && now.Sub(*latestClaim) < ClaimHoldsFor {
		return false
	}
	return true
}

// Releases tells whether a paused driver's held slots go on [today].
func Releases(holdUntil *time.Time, today time.Time) bool {
	return holdUntil != nil && today.After(*holdUntil)
}

// NextPeriod is the month a live or paused driver pays for next: the month
// after subscription_until, or this month when that is further back.
func NextPeriod(paidUntil *time.Time, today time.Time) (start, end time.Time) {
	start = MonthStart(today)
	if paidUntil != nil {
		if due := DueDate(*paidUntil); due.After(start) {
			start = due
		}
	}
	start = MonthStart(start)
	return start, MonthEnd(start)
}

// ClaimAllowed tells whether a claim for the month starting [periodStart] may
// be made on [today]: from 4 days before it starts.
func ClaimAllowed(periodStart, today time.Time) bool {
	return !today.Before(periodStart.AddDate(0, 0, -ClaimEarlyDays))
}

// RenewalState is the plan card's state for a live or paused driver.
// [claimWaiting]: a claim for the next period waits for the admin.
func RenewalState(status string, paidUntil *time.Time, today time.Time, claimWaiting bool) string {
	switch {
	case status == StatusPaused:
		return StatePaused
	case claimWaiting:
		return StateClaimed
	}
	start, _ := NextPeriod(paidUntil, today)
	if !today.Before(ReminderDay(start, ReminderBeforeDue)) {
		return StateDue
	}
	return StatePaid
}

// DaysLeft is "{n} days left" to pay a fee due on [due]: whole days from
// [today] to the grace end (0 on the 4th: "Due today").
func DaysLeft(due, today time.Time) int {
	n := int(GraceEnd(due).Sub(today).Hours() / 24)
	if n < 0 {
		return 0
	}
	return n
}
