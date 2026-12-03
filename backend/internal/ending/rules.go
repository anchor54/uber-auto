// Package ending holds R5's pure rules for ending a series: which rides can
// be chosen as the last one, which rides an end cancels, what "Keep my
// commute" does with each cancelled ride, and the rider's paid-mark and
// history windows. No database here: the offers service applies them under
// its locks.
package ending

import (
	"time"

	"commute-backend/internal/scheduling"
)

// Ride is what the rules need of a ride.
type Ride struct {
	PickupAt     time.Time
	Status       string
	SkipReason   string
	CancelReason string
}

// Statuses (as in lifecycle).
const (
	Assigned    = "assigned"
	NeedsDriver = "needs_driver"
	OnTheWay    = "on_the_way"
	Skipped     = "skipped"
	Cancelled   = "cancelled"
	Completed   = "completed"
)

// CancelReasonSeriesEnded is rides.cancel_reason for a ride an end cancelled.
const CancelReasonSeriesEnded = "series_ended"

// Last-ride check results.
const (
	OK               = ""
	NotAFutureRide   = "not_a_future_ride"
	TooCloseToPickup = "too_close_to_pickup"
)

// Bookable is a ride that will happen unless changed: assigned, or still
// looking for a driver. Skipped, cancelled, started or finished rides are
// not.
func Bookable(status string) bool { return status == Assigned || status == NeedsDriver }

// CheckLastRide tells whether [r] can be chosen as the last ride at [now]:
// it must be a ride that will happen (assigned or needs_driver; a skipped
// ride can't be the last one), outbound or return alike, and more than 1
// hour away (the rider-change cutoff, on the server clock).
func CheckLastRide(r Ride, now time.Time) string {
	if !Bookable(r.Status) || !r.PickupAt.After(now) {
		return NotAFutureRide
	}
	if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
		return TooCloseToPickup
	}
	return OK
}

// LastRideChoices is the rides (in pickup order) the rider may pick as the
// last one.
func LastRideChoices(rides []Ride, now time.Time) []int {
	var out []int
	for i, r := range rides {
		if CheckLastRide(r, now) == OK {
			out = append(out, i)
		}
	}
	return out
}

// Cancels tells whether an end cancels [r]: rides after the last one
// ([last] is its pickup; nil for "End now": every ride whose pickup is
// still ahead) that are assigned or need a driver, and rides a pause
// skipped. A ride the rider skipped stays skipped; a ride on the way is
// never cancelled.
func Cancels(r Ride, last *time.Time, now time.Time) bool {
	if !(Bookable(r.Status) || (r.Status == Skipped && r.SkipReason == "pause")) {
		return false
	}
	if last != nil {
		return r.PickupAt.After(*last)
	}
	return r.PickupAt.After(now)
}

// Restore outcomes for "Keep my commute".
const (
	StayCancelled = "stay_cancelled"
	BackAssigned  = "assigned"
	BackOffered   = "needs_driver"
	BackPaused    = "skipped"
)

// RestoreDecision is what "Keep my commute" does with a ride the end
// cancelled: one past the cutoff stays cancelled (too late to bring back);
// one inside a pause goes back to skipped; one that still fits its slot
// driver's day goes back to them; anything else needs a driver (a one-ride
// offer).
func RestoreDecision(r Ride, now time.Time, inPause, hasSlotDriver, fits bool) string {
	if r.Status != Cancelled || r.CancelReason != CancelReasonSeriesEnded {
		return StayCancelled
	}
	if !scheduling.ChangeAllowed(now, r.PickupAt, r.PickupAt) {
		return StayCancelled
	}
	if inPause {
		return BackPaused
	}
	if hasSlotDriver && fits {
		return BackAssigned
	}
	return BackOffered
}

// CanEnd tells whether a series in [status] can be ended here. A request
// still finding a driver is cancelled from the creation flow instead.
func CanEnd(status string) bool {
	return status == "active" || status == "paused" || status == "no_driver_found"
}

// DueToEnd tells whether the sweeper's end_series ends a series today:
// its last ride's date is before today and it isn't ended yet.
func DueToEnd(status string, endsOn *time.Time, today time.Time) bool {
	return endsOn != nil && endsOn.Before(today) && CanEnd(status)
}

// PaidMarkWindow is how long after a ride a rider can mark (or change the
// mark of) it paid.
const PaidMarkWindow = 7 * 24 * time.Hour

// PaidMarkOpen tells whether a completed ride can still be marked paid at
// [now]: within 7 days of when it ended (its pickup when that is unknown).
func PaidMarkOpen(completedAt *time.Time, pickupAt, now time.Time) bool {
	at := pickupAt
	if completedAt != nil {
		at = *completedAt
	}
	return !now.After(at.Add(PaidMarkWindow))
}

// HistoryMonths is how many months ride history goes back: this month and
// the 5 before.
const HistoryMonths = 6

// MonthAllowed tells whether ride history can show [month] (its first day)
// when today is [today].
func MonthAllowed(month, today time.Time) bool {
	m := month.Year()*12 + int(month.Month()) - 1
	t := today.Year()*12 + int(today.Month()) - 1
	return m <= t && t-m < HistoryMonths
}

// PastWindow is how long an ended series shows under "Past" on Account.
const PastWindow = 30 * 24 * time.Hour

// ShowAsPast tells whether an ended series still shows under "Past".
func ShowAsPast(endedAt *time.Time, now time.Time) bool {
	return endedAt != nil && now.Sub(*endedAt) <= PastWindow
}

// EndReasons are the choices of "Why are you leaving?".
var EndReasons = []string{"changing_job", "working_from_home", "too_expensive", "unhappy_with_rides", "something_else"}

// EndReasonLabels are the screen's words for each reason.
var EndReasonLabels = map[string]string{
	"changing_job":       "Changing job or office",
	"working_from_home":  "Working from home more",
	"too_expensive":      "Too expensive",
	"unhappy_with_rides": "Unhappy with the rides",
	"something_else":     "Something else",
}
