package scheduling

// R4 + D4's pure rules: a driver's leave range, which rides leave takes
// away, and the one-ride offer's round and too-late limits.

import "time"

// MaxLeaveDays is how long one leave may be (From and To both counted).
const MaxLeaveDays = 30

// LeaveKeepsBefore: rides already on the way, or whose pickup is within
// this of now, stay with the driver (Can't do this ride or support).
const LeaveKeepsBefore = 15 * time.Minute

// RideTooLateBefore: a one-ride offer opens no new round once pickup is
// less than this away; the ride fails instead.
const RideTooLateBefore = 10 * time.Minute

// Leave range errors.
const (
	LeaveInPast    = "Time off starts today or later."
	LeaveToBefore  = "To must be on or after From."
	LeaveTooLong   = "Up to 30 days at a time."
	LeaveNewToBad  = "The new To date must be on or after From and today."
	LeaveNoChange  = "Choose a new To date or cancel."
	LeaveEndedText = "This time off has ended."
)

// CheckLeaveRange is the rule for new leave: from today on, To on or after
// From, at most 30 days. Empty when fine.
func CheckLeaveRange(today, from, to time.Time) string {
	switch {
	case from.Before(today):
		return LeaveInPast
	case to.Before(from):
		return LeaveToBefore
	case LeaveDays(from, to) > MaxLeaveDays:
		return LeaveTooLong
	}
	return ""
}

// CheckLeaveChange is the rule for a new To date of leave [from]..[to]: not
// before From or today (yesterday is fine when the leave already started:
// it ends it), not the same, at most 30 days in all. Empty when fine.
func CheckLeaveChange(today, from, to, newTo time.Time) string {
	switch {
	case newTo.Equal(to):
		return LeaveNoChange
	case newTo.Before(from):
		return LeaveNewToBad
	case newTo.Before(AddDays(today, -1)):
		return LeaveNewToBad
	case LeaveDays(from, newTo) > MaxLeaveDays:
		return LeaveTooLong
	}
	return ""
}

// LeaveDays counts the days of [from]..[to], both included.
func LeaveDays(from, to time.Time) int {
	return int(to.Sub(from).Hours()/24+0.5) + 1
}

// InLeave tells whether [date] is within [from]..[to] (both included).
func InLeave(date, from, to time.Time) bool {
	return !date.Before(from) && !date.After(to)
}

// LeaveTakesRide tells whether taking leave now moves a ride of the driver's
// on that date to a cover: only an assigned ride more than 15 minutes away.
func LeaveTakesRide(status string, pickup, now time.Time) bool {
	return status == "assigned" && pickup.Sub(now) > LeaveKeepsBefore
}

// RideRoundAllowed tells whether a one-ride offer may open round [round] for
// a ride at [pickup]: round 1 while pickup is ahead; later rounds only while
// pickup is at least 10 minutes away.
func RideRoundAllowed(round int, pickup, now time.Time) bool {
	if !now.Before(pickup) {
		return false
	}
	if round <= 1 {
		return true
	}
	return pickup.Sub(now) >= RideTooLateBefore
}

// RemovedLeaveDates is what shortening (or cancelling, newTo = from − 1)
// leave [from]..[to] gives back: the dates after newTo, from today on.
func RemovedLeaveDates(today, from, to, newTo time.Time) (lo, hi time.Time, ok bool) {
	lo = AddDays(newTo, 1)
	if lo.Before(from) {
		lo = from
	}
	if lo.Before(today) {
		lo = today
	}
	hi = to
	return lo, hi, !lo.After(hi)
}
