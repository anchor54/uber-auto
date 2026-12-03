package scheduling

import (
	"testing"
	"time"

	"commute-backend/internal/travel"
)

// The spec's running example: Priya's 51-minute trip, Ravi's next pickup
// (Ankit, 09:50) 14 minutes from her drop-off.
var (
	kora   = travel.Point{Lat: 1, Lng: 1}
	white  = travel.Point{Lat: 2, Lng: 2}
	brooke = travel.Point{Lat: 3, Lng: 3}
)

func fourteen(a, b travel.Point) int {
	if a == white && b == brooke {
		return 14
	}
	return 0
}

func wed(hh, mm int) time.Time { return time.Date(2026, 11, 18, hh, mm, 0, 0, ist) }

func priyaAt(hh, mm int) Trip {
	p := wed(hh, mm)
	return Trip{Pickup: p, Drop: p.Add(51 * time.Minute), From: kora, To: white, Label: "priya"}
}

var ankit = Trip{Pickup: wed(9, 50), Drop: wed(10, 20), From: brooke, To: kora, Label: "ankit"}

func TestFitFiveMinutesToSpare(t *testing.T) {
	ride := priyaAt(8, 30)
	r := Fit(FitInput{Ride: ride, Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen})
	if !r.Fits {
		t.Fatalf("08:30 should fit: %+v", r)
	}
	if got := Spare(ride, []Trip{ankit}, fourteen); got != 5 {
		t.Errorf("spare = %d, want 5", got)
	}
}

func TestFitFailsByOneMinute(t *testing.T) {
	// 08:36: drop-off 09:27 + 14 + 10 = 09:51 > 09:50.
	r := Fit(FitInput{Ride: priyaAt(8, 36), Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen})
	if r.Fits || r.Reason != FitNext || r.Clash == nil || r.Clash.Label != "ankit" {
		t.Fatalf("08:36 should miss Ankit by a minute: %+v", r)
	}
	if r := Fit(FitInput{Ride: priyaAt(8, 35), Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen}); !r.Fits {
		t.Errorf("08:35 fits exactly: %+v", r)
	}
	if r := Fit(FitInput{Ride: priyaAt(9, 30), Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen}); r.Fits {
		t.Errorf("09:30 doesn't fit (worked example)")
	}
}

func TestFitPreviousRide(t *testing.T) {
	// A ride before Priya's: 07:00–07:50 ending at Koramangala; 08:00 is 0 travel + 10 buffer → fits.
	early := Trip{Pickup: wed(7, 0), Drop: wed(7, 50), From: white, To: kora, Label: "early"}
	if r := Fit(FitInput{Ride: priyaAt(8, 0), Date: date("2026-11-18"), Others: []Trip{early}, Travel: fourteen}); !r.Fits {
		t.Errorf("08:00 after a 07:50 drop-off should fit: %+v", r)
	}
	r := Fit(FitInput{Ride: priyaAt(7, 55), Date: date("2026-11-18"), Others: []Trip{early}, Travel: fourteen})
	if r.Fits || r.Reason != FitPrevious {
		t.Errorf("07:55 should clash with the previous ride: %+v", r)
	}
}

func TestFitFirstAndLastRideAndNoOthers(t *testing.T) {
	// First ride of the day (only a later one), last ride of the day (only an earlier one).
	if r := Fit(FitInput{Ride: priyaAt(6, 0), Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen}); !r.Fits {
		t.Errorf("first ride: %+v", r)
	}
	if r := Fit(FitInput{Ride: priyaAt(18, 30), Date: date("2026-11-18"), Others: []Trip{ankit}, Travel: fourteen}); !r.Fits {
		t.Errorf("last ride: %+v", r)
	}
	if r := Fit(FitInput{Ride: priyaAt(9, 30), Date: date("2026-11-18")}); !r.Fits {
		t.Errorf("no other rides: %+v", r)
	}
	if got := Spare(priyaAt(9, 30), nil, fourteen); got != -1 {
		t.Errorf("spare with no next ride = %d", got)
	}
}

func TestFitDayOffAndLeave(t *testing.T) {
	wedOff := 3
	if r := Fit(FitInput{Ride: priyaAt(8, 30), Date: date("2026-11-18"), DayOff: &wedOff}); r.Fits || r.Reason != FitDayOff {
		t.Errorf("day off: %+v", r)
	}
	thu := 4
	if r := Fit(FitInput{Ride: priyaAt(8, 30), Date: date("2026-11-18"), DayOff: &thu}); !r.Fits {
		t.Errorf("another day off: %+v", r)
	}
	if r := Fit(FitInput{Ride: priyaAt(8, 30), Date: date("2026-11-18"), Leave: []time.Time{date("2026-11-18")}}); r.Fits || r.Reason != FitLeave {
		t.Errorf("leave day: %+v", r)
	}
}

func TestArriveByToPickup(t *testing.T) {
	// Arrive by 10:00 with a 51-minute trip: 10:00 − 51 − 10 = 08:59 → 08:55.
	p, ok := PickupForArrival(600, 51)
	if !ok || FormatClock(p) != "08:55" {
		t.Errorf("arrive 10:00 → %s, %v", FormatClock(p), ok)
	}
	if _, ok := PickupForArrival(30, 51); ok {
		t.Error("an arrival before the trip can start must be refused")
	}
}

func TestChangeCutoff(t *testing.T) {
	old := wed(8, 30)
	// Later new time: the cutoff is 1 hour before the old one.
	if got := ChangeCutoffAt(old, wed(9, 30)); !got.Equal(wed(7, 30)) {
		t.Errorf("later: %s", got)
	}
	// Earlier new time: 1 hour before the new one (06:45).
	if got := ChangeCutoffAt(old, wed(7, 45)); !got.Equal(wed(6, 45)) {
		t.Errorf("earlier: %s", got)
	}
	if ChangeAllowed(wed(6, 50), old, wed(7, 45)) {
		t.Error("06:50 moving 08:30 to 07:45 must be refused")
	}
	if !ChangeAllowed(wed(6, 44), old, wed(7, 45)) {
		t.Error("06:44 is in time")
	}
	if ChangeAllowed(wed(7, 30), old, old) || !ChangeAllowed(wed(7, 29), old, old) {
		t.Error("skip cutoff is pickup − 1 hour, exclusive")
	}
	if ChangeAllowed(time.Date(2026, 11, 18, 7, 30, 1, 0, ist), old, old) {
		t.Error("07:30:01 is too close")
	}
}

func TestPauseRange(t *testing.T) {
	today := date("2026-11-16")
	cases := []struct {
		from, back, want string
	}{
		{"2026-11-23", "2026-12-07", ""},
		{"2026-11-16", "2026-11-17", ""},
		{"2026-11-15", "2026-11-20", PauseStartsInPast},
		{"2026-11-23", "2026-11-23", PauseBackOnEarly},
		{"2026-11-23", "2026-11-22", PauseBackOnEarly},
		{"2026-11-23", "2027-02-21", ""}, // exactly 90 days
		{"2026-11-23", "2027-02-22", PauseTooLong},
	}
	for _, c := range cases {
		if got := CheckPauseRange(today, date(c.from), date(c.back)); got != c.want {
			t.Errorf("%s–%s: %q, want %q", c.from, c.back, got, c.want)
		}
	}
}

func TestEndPause(t *testing.T) {
	from, back := date("2026-11-23"), date("2026-12-07")
	if msg := CheckEndPause(date("2026-11-25"), from, back, date("2026-11-30")); msg != "" {
		t.Errorf("valid end: %s", msg)
	}
	// On its last day, tomorrow is the current back-on date: refused.
	if msg := CheckEndPause(date("2026-12-06"), from, back, date("2026-12-07")); msg == "" {
		t.Error("ending on the last day must be refused")
	}
	if msg := CheckEndPause(date("2026-11-25"), from, back, date("2026-11-25")); msg == "" {
		t.Error("today is too soon")
	}
	if msg := CheckEndPause(date("2026-11-20"), from, back, date("2026-11-23")); msg == "" {
		t.Error("back on the start date is a cancel")
	}
	if !InPause(date("2026-11-23"), from, back) || !InPause(date("2026-12-06"), from, back) || InPause(date("2026-12-07"), from, back) {
		t.Error("InPause bounds")
	}
}
