package onetime

import (
	"testing"
	"time"

	"commute-backend/internal/scheduling"
	"commute-backend/internal/travel"
)

var ist = time.FixedZone("IST", 330*60)

func at(h, m, s int) time.Time { return time.Date(2026, 11, 24, h, m, s, 0, ist) }

func TestCheckLater(t *testing.T) {
	now := at(11, 10, 0)
	cases := []struct {
		pickup time.Time
		ok     bool
	}{
		{at(12, 10, 0), true},               // exactly 1 hour
		{at(12, 5, 0), false},               // under 1 hour
		{now.Add(7 * 24 * time.Hour), true}, // exactly 7 days
		{now.Add(7*24*time.Hour + 5*time.Minute), false},
		{at(14, 3, 0), false},  // off the 5-minute step
		{at(14, 0, 30), false}, // seconds
		{at(15, 0, 0), true},
	}
	for _, c := range cases {
		if got := CheckLater(now, c.pickup) == ""; got != c.ok {
			t.Errorf("CheckLater(%s) ok = %v, want %v", c.pickup.Format("Jan 2 15:04:05"), got, c.ok)
		}
	}
}

func TestRadiusKm(t *testing.T) {
	for round, want := range map[int]float64{0: 5, 1: 5, 2: 8, 3: 12, 4: 12} {
		if got := RadiusKm(round); got != want {
			t.Errorf("RadiusKm(%d) = %v, want %v", round, got, want)
		}
	}
}

func TestTripAndFare(t *testing.T) {
	from, to := travel.Point{Lat: 12.9116, Lng: 77.6389}, travel.Point{Lat: 12.9420, Lng: 77.6080}
	km, mins := Trip(from, to, 18)
	if want := travel.HaversineKm(from, to) * 1.4; km != want {
		t.Errorf("road km %v, want straight x 1.4 = %v", km, want)
	}
	if mins != 23 {
		t.Errorf("trip minutes %d, want 23", mins)
	}
	if fare := travel.Fare(travel.FareRule{Base: 30, PerKm: 11, Minimum: 40}, km); fare != 103 {
		t.Errorf("auto fare %d, want 103", fare)
	}
}

func TestNowTimes(t *testing.T) {
	p, d, b := NowTimes(at(11, 10, 31), 6, 22)
	if !p.Equal(at(11, 16, 31)) || !d.Equal(at(11, 38, 31)) || !b.Equal(at(11, 48, 31)) {
		t.Errorf("NowTimes = %s %s %s", p, d, b)
	}
}

func TestRecipient(t *testing.T) {
	now := at(11, 10, 0)
	pickup := travel.Point{Lat: 12.9116, Lng: 77.6389}
	drop := travel.Point{Lat: 12.9420, Lng: 77.6080}
	ride := Ride{From: pickup, To: drop, TripMinutes: 22}
	south := func(km float64) *travel.Point { return &travel.Point{Lat: pickup.Lat - km/111.2, Lng: pickup.Lng} }
	hsr := travel.Point{Lat: 12.9121, Lng: 77.6446}
	next := func(h, m int) []scheduling.Trip {
		p := at(h, m, 0)
		return []scheduling.Trip{{Pickup: p, Drop: p.Add(20 * time.Minute), From: hsr, To: drop}}
	}
	fresh := now.Add(-15 * time.Second)
	base := Driver{SwitchOn: true, Location: south(1.4), LocationAt: fresh, Speed: 18, Trips: next(17, 30)}

	if _, why := Recipient(now, base, ride, 5); why != "" {
		t.Errorf("Imran: %s", why)
	}
	cases := map[string]struct {
		d      func(Driver) Driver
		radius float64
		want   string
	}{
		"switch off":    {func(d Driver) Driver { d.SwitchOn = false; return d }, 5, NotSwitchOn},
		"no location":   {func(d Driver) Driver { d.Location = nil; return d }, 5, NotLocated},
		"stale":         {func(d Driver) Driver { d.LocationAt = now.Add(-2*time.Minute - time.Second); return d }, 5, NotFresh},
		"beyond 5 km":   {func(d Driver) Driver { d.Location = south(7); return d }, 5, NotInRadius},
		"7 km, round 2": {func(d Driver) Driver { d.Location = south(7); return d }, 8, ""},
		"on a ride":     {func(d Driver) Driver { d.OnARide = true; return d }, 5, NotFreeNow},
		"off today":     {func(d Driver) Driver { d.Off = true; return d }, 5, NotOffToday},
		"next at 11:40": {func(d Driver) Driver { d.Location = south(4); d.Trips = next(11, 40); return d }, 5, NotTimeToSpare},
		"next at 12:30": {func(d Driver) Driver { d.Location = south(4); d.Trips = next(12, 30); return d }, 5, ""},
	}
	for name, c := range cases {
		if _, why := Recipient(now, c.d(base), ride, c.radius); why != c.want {
			t.Errorf("%s: %q, want %q", name, why, c.want)
		}
	}
}

func TestCancelCheck(t *testing.T) {
	now := at(13, 30, 0)
	cases := []struct {
		name, bookedFor, status string
		pickup                  time.Time
		arrived, pickedUp       bool
		reason, want            string
	}{
		{"searching now", Now, "needs_driver", now, false, false, "", CancelFree},
		{"later, 2 h ahead", Later, "assigned", at(15, 30, 0), false, false, "", CancelFree},
		{"later, 30 min ahead", Later, "assigned", at(14, 0, 0), false, false, "", CancelTooClose},
		{"later searching, 30 min", Later, "needs_driver", at(14, 0, 0), false, false, "", CancelTooClose},
		{"on the way", Now, "on_the_way", now, false, false, "", CancelFree},
		{"arrived, no reason", Now, "on_the_way", now, true, false, "", CancelNeedsReason},
		{"arrived, reason", Now, "on_the_way", now, true, false, "changed_plans", CancelFree},
		{"in the ride", Now, "on_the_way", now, true, true, "x", CancelWrongStatus},
		{"failed", Now, "failed", now, false, false, "", CancelWrongStatus},
	}
	for _, c := range cases {
		if got := CancelCheck(c.bookedFor, c.status, c.pickup, now, c.arrived, c.pickedUp, c.reason); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

func TestRequestsStopAt(t *testing.T) {
	twenty := 20
	if got := RequestsStopAt(at(17, 30, 0), &twenty); !got.Equal(at(16, 50, 0)) {
		t.Errorf("stop %s, want 16:50", got.Format("15:04"))
	}
	if got := RequestsStopAt(at(17, 30, 0), nil); !got.Equal(at(16, 50, 0)) {
		t.Errorf("stop without location %s, want 16:50", got.Format("15:04"))
	}
}
