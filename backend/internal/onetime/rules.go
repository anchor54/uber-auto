// Package onetime holds the pure rules of one-time rides (R6 + D6): the
// booking window, the per-round radius, which drivers get a now-ride, the
// now-ride's times at assignment, the rider's cancel cutoff and when a
// driver's requests stop. No database, no clock: callers pass now.
package onetime

import (
	"time"

	"commute-backend/internal/scheduling"
	"commute-backend/internal/travel"
)

const (
	// Later rides: 1 hour to 7 days ahead, in 5-minute steps.
	MinAhead = time.Hour
	MaxAhead = 7 * 24 * time.Hour
	Step     = 5 * time.Minute

	// Offer windows: 30 seconds for a ride now, 5 minutes for later.
	NowWindow   = 30 * time.Second
	LaterWindow = 5 * time.Minute

	// A now-ride recipient sent a location within this.
	LocationFresh = 2 * time.Minute
	// The sweeper turns the switch off after this long without a location.
	SwitchOffAfter = 10 * time.Minute

	// Later rides can be cancelled until 1 hour before pickup (the regular
	// rides' cutoff).
	CancelCutoff = time.Hour

	// The spare time kept before the next ride (travel + 10 minutes).
	Buffer = scheduling.Buffer
)

// Radii are the now-ride radius in km for rounds 1, 2 and 3.
var Radii = []float64{5, 8, 12}

// RadiusKm is the now-ride radius for [round] (1-based; past the last, the last).
func RadiusKm(round int) float64 {
	if round < 1 {
		round = 1
	}
	if round > len(Radii) {
		round = len(Radii)
	}
	return Radii[round-1]
}

// Booking kinds.
const (
	Now   = "now"
	Later = "later"
)

// CheckLater tells whether [pickup] is a valid later time at [now]: from 1
// hour to 7 days ahead, on a 5-minute step. Returns "" or a reason.
func CheckLater(now, pickup time.Time) string {
	switch {
	case pickup.Sub(now) < MinAhead:
		return "Book at least 1 hour ahead."
	case pickup.Sub(now) > MaxAhead:
		return "Book up to 7 days ahead."
	case pickup.Second() != 0 || pickup.Nanosecond() != 0 || pickup.Minute()%5 != 0:
		return "Choose a time in 5-minute steps."
	}
	return ""
}

// Trip is a ride's route and time: road distance (straight line × 1.4) and
// minutes at the ride type's speed.
func Trip(from, to travel.Point, speedKmh float64) (roadKm float64, minutes int) {
	km := travel.RoadKm(from, to)
	return km, travel.Minutes(km, speedKmh)
}

// NowTimes is a now-ride's times at assignment: pickup = now + the driver's
// travel to the pickup; drop = pickup + trip; busy until drop + 10 minutes.
func NowTimes(now time.Time, toPickupMinutes, tripMinutes int) (pickup, drop, busyUntil time.Time) {
	pickup = now.Add(time.Duration(toPickupMinutes) * time.Minute)
	drop = pickup.Add(time.Duration(tripMinutes) * time.Minute)
	return pickup, drop, drop.Add(Buffer)
}

// Driver is what the recipient filter knows about one driver.
type Driver struct {
	SwitchOn bool
	// Last location; nil when none.
	Location   *travel.Point
	LocationAt time.Time
	// Has a ride on_the_way.
	OnARide bool
	// Day off or leave today.
	Off bool
	// Rides and regular slots around now (from the clash check).
	Trips []scheduling.Trip
	Speed float64
}

// Ride is the now-ride being offered.
type Ride struct {
	From, To    travel.Point
	TripMinutes int
}

// Why a driver isn't a recipient.
const (
	NotSwitchOn    = "switch_off"
	NotLocated     = "no_location"
	NotFresh       = "stale_location"
	NotInRadius    = "too_far"
	NotFreeNow     = "on_a_ride"
	NotOffToday    = "off_today"
	NotTimeToSpare = "no_time_to_spare"
)

// Recipient tells whether [d] gets the now-ride [r] in a round with
// [radiusKm]: switch on, a location within 2 minutes, within the radius
// (straight line), not on a ride, not off today, and time to spare: travel
// to pickup + trip + travel to the next ride's pickup + 10 minutes must end
// before that pickup (and the ride must start after the previous one ends
// the same way). Returns the travel minutes to pickup, or why not.
func Recipient(now time.Time, d Driver, r Ride, radiusKm float64) (toPickup int, why string) {
	switch {
	case !d.SwitchOn:
		return 0, NotSwitchOn
	case d.Location == nil:
		return 0, NotLocated
	case now.Sub(d.LocationAt) > LocationFresh:
		return 0, NotFresh
	case travel.HaversineKm(*d.Location, r.From) > radiusKm:
		return 0, NotInRadius
	case d.OnARide:
		return 0, NotFreeNow
	case d.Off:
		return 0, NotOffToday
	}
	toPickup = travel.MinutesBetween(*d.Location, r.From, d.Speed)
	if !Fits(now, d, r, toPickup) {
		return toPickup, NotTimeToSpare
	}
	return toPickup, ""
}

// Fits is the time check alone (also the clash check at the pick): the
// ride, starting after [toPickup] minutes, fits between the driver's trips.
func Fits(now time.Time, d Driver, r Ride, toPickup int) bool {
	pickup, drop, _ := NowTimes(now, toPickup, r.TripMinutes)
	cand := scheduling.Trip{Pickup: pickup, Drop: drop, From: r.From, To: r.To, Label: "one-time"}
	speed := d.Speed
	tf := func(a, b travel.Point) int { return travel.MinutesBetween(a, b, speed) }
	_, _, clash := scheduling.FirstClash(d.Trips, []scheduling.Trip{cand}, tf)
	return !clash
}

// Cancel outcomes for the rider.
const (
	CancelFree        = ""
	CancelWrongStatus = "wrong_status"
	CancelTooClose    = "too_close_to_pickup"
	CancelNeedsReason = "reason_required"
)

// CancelCheck is the rider's cancel rule for a one-time ride: searching is
// free; a later ride can be cancelled until 1 hour before pickup (while it
// waits for or has a driver); once on the way, free until the driver
// arrives, then only with a reason; never once picked up or over.
func CancelCheck(bookedFor, status string, pickup, now time.Time, arrived, pickedUp bool, reason string) string {
	switch status {
	case "needs_driver":
		if bookedFor == Later && pickup.Sub(now) < CancelCutoff {
			return CancelTooClose
		}
		return CancelFree
	case "assigned":
		if pickup.Sub(now) < CancelCutoff {
			return CancelTooClose
		}
		return CancelFree
	case "on_the_way":
		if pickedUp {
			return CancelWrongStatus
		}
		if arrived && reason == "" {
			return CancelNeedsReason
		}
		return CancelFree
	}
	return CancelWrongStatus
}

// RequestsStopAt is when a driver's one-time requests stop before their
// next regular pickup: that pickup minus the travel from where they are
// to it, minus 10 minutes, minus the shortest ride worth sending (10
// minutes). With no location, the travel is taken as 20 minutes.
func RequestsStopAt(nextPickup time.Time, travelToNext *int) time.Time {
	t := 20
	if travelToNext != nil {
		t = *travelToNext
	}
	return nextPickup.Add(-time.Duration(t)*time.Minute - Buffer - MinRide)
}

// MinRide is the shortest one-time ride RequestsStopAt leaves room for.
const MinRide = 10 * time.Minute
