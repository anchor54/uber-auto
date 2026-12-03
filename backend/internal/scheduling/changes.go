package scheduling

// R3's pure rules: the 1-hour change cutoff, the fit check of one changed
// ride against the driver's day, and the pause date rules.

import (
	"time"

	"commute-backend/internal/travel"
)

// ChangeCutoff: any change is allowed until 1 hour before the earlier of the
// old and the new pickup.
const ChangeCutoff = time.Hour

// MaxPauseDays is how long one pause may be (back on at most 90 days after
// the start).
const MaxPauseDays = 90

// ChangeCutoffAt is when changing a ride from [oldPickup] to [newPickup]
// stops being allowed. For a skip or an undo, pass the same time twice.
func ChangeCutoffAt(oldPickup, newPickup time.Time) time.Time {
	earlier := oldPickup
	if newPickup.Before(earlier) {
		earlier = newPickup
	}
	return earlier.Add(-ChangeCutoff)
}

// ChangeAllowed is now < LEAST(old, new) − 1 hour.
func ChangeAllowed(now, oldPickup, newPickup time.Time) bool {
	return now.Before(ChangeCutoffAt(oldPickup, newPickup))
}

// Fit reasons.
const (
	FitDayOff   = "day_off"
	FitLeave    = "leave"
	FitPrevious = "previous_ride"
	FitNext     = "next_ride"
	FitNoDriver = "no_driver"
)

// FitInput is one ride at its new time and the driver's day around it.
type FitInput struct {
	// The ride at its new time.
	Ride Trip
	// Its local date.
	Date time.Time
	// The driver's weekly day off (ISO weekday), if any.
	DayOff *int
	// The driver's leave days (local dates).
	Leave []time.Time
	// Everything else the driver drives around that day (assigned rides and
	// regular slots), not including this ride.
	Others []Trip
	Travel TravelFunc
}

// FitResult is the fit check's answer. Clash is the trip that is in the
// way when Reason is previous_ride or next_ride.
type FitResult struct {
	Fits   bool
	Reason string
	Clash  *Trip
}

// Fit asks whether the driver can still do the ride at its new time: not on
// their day off or a leave day; their previous ride's drop-off + travel to
// the new pickup + 10 minutes ≤ new pickup; the new drop-off + travel to
// their next pickup + 10 minutes ≤ that pickup.
func Fit(in FitInput) FitResult {
	wd := ISOWeekday(in.Date)
	if in.DayOff != nil && *in.DayOff == wd {
		return FitResult{Reason: FitDayOff}
	}
	for _, l := range in.Leave {
		if FormatDate(l) == FormatDate(in.Date) {
			return FitResult{Reason: FitLeave}
		}
	}
	tf := in.Travel
	if tf == nil {
		tf = func(a, b travel.Point) int { return 0 }
	}
	for _, o := range in.Others {
		if absDur(o.Pickup.Sub(in.Ride.Pickup)) > 24*time.Hour {
			continue
		}
		if Clash(in.Ride, o, tf) {
			o := o
			reason := FitNext
			if o.Pickup.Before(in.Ride.Pickup) || o.Pickup.Equal(in.Ride.Pickup) && o.Drop.Before(in.Ride.Drop) {
				reason = FitPrevious
			}
			return FitResult{Reason: reason, Clash: &o}
		}
	}
	return FitResult{Fits: true}
}

// Spare is the minutes left between the ride and the driver's next ride
// (travel and buffer included), or -1 when there is no next ride that day.
func Spare(ride Trip, others []Trip, tf TravelFunc) int {
	best := -1
	for _, o := range others {
		if !o.Pickup.After(ride.Pickup) || o.Pickup.Sub(ride.Pickup) > 24*time.Hour {
			continue
		}
		free := ride.Drop.Add(time.Duration(tf(ride.To, o.From))*time.Minute + Buffer)
		m := int(o.Pickup.Sub(free) / time.Minute)
		if best < 0 || m < best {
			best = m
		}
	}
	return best
}

// Pause range errors.
const (
	PauseStartsInPast = "Pause from today or later."
	PauseBackOnEarly  = "Back on must be after the start."
	PauseTooLong      = "Up to 90 days."
)

// CheckPauseRange is the rule for a new pause: from today or later; back on
// at least one day after the start and at most 90 days later. Empty when
// the range is fine.
func CheckPauseRange(today, from, backOn time.Time) string {
	switch {
	case from.Before(today):
		return PauseStartsInPast
	case !backOn.After(from):
		return PauseBackOnEarly
	case backOn.After(AddDays(from, MaxPauseDays)):
		return PauseTooLong
	}
	return ""
}

// CheckEndPause is the rule for ending a pause early: the new back-on date
// is tomorrow or later, after the pause's start and before its current
// back-on date. Empty when fine.
func CheckEndPause(today, from, backOn, newBackOn time.Time) string {
	switch {
	case newBackOn.Before(AddDays(today, 1)):
		return "The new back-on date must be tomorrow or later."
	case !newBackOn.After(from):
		return "The new back-on date must be after the pause starts. Cancel the pause instead."
	case !newBackOn.Before(backOn):
		return "The back-on date must be before the current one."
	}
	return ""
}

// InPause tells whether [date] falls in a pause from [from] to the day
// before [backOn].
func InPause(date, from, backOn time.Time) bool {
	return !date.Before(from) && date.Before(backOn)
}
