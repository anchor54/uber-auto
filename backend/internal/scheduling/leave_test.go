package scheduling

import (
	"testing"
	"time"
)

func d(s string) time.Time { t, _ := ParseDate(s); return t }

func TestCheckLeaveRange(t *testing.T) {
	today := d("2026-11-16")
	cases := []struct {
		from, to, want string
	}{
		{"2026-11-18", "2026-11-18", ""},
		{"2026-11-16", "2026-11-16", ""},
		{"2026-11-15", "2026-11-18", LeaveInPast},
		{"2026-11-18", "2026-11-17", LeaveToBefore},
		{"2026-11-18", "2026-12-17", ""}, // 30 days, both ends counted
		{"2026-11-18", "2026-12-18", LeaveTooLong},
	}
	for _, c := range cases {
		if got := CheckLeaveRange(today, d(c.from), d(c.to)); got != c.want {
			t.Errorf("%s..%s: %q, want %q", c.from, c.to, got, c.want)
		}
	}
}

func TestCheckLeaveChange(t *testing.T) {
	today := d("2026-11-16")
	from, to := d("2026-11-18"), d("2026-11-20")
	if got := CheckLeaveChange(today, from, to, d("2026-11-19")); got != "" {
		t.Errorf("shorten: %q", got)
	}
	if got := CheckLeaveChange(today, from, to, to); got != LeaveNoChange {
		t.Errorf("same: %q", got)
	}
	if got := CheckLeaveChange(today, from, to, d("2026-11-17")); got != LeaveNewToBad {
		t.Errorf("before from: %q", got)
	}
	if got := CheckLeaveChange(today, from, to, d("2026-12-30")); got != LeaveTooLong {
		t.Errorf("too long: %q", got)
	}
}

func TestLeaveTakesRide(t *testing.T) {
	now := time.Date(2026, 11, 18, 3, 0, 0, 0, time.UTC)
	if LeaveTakesRide("assigned", now.Add(15*time.Minute), now) {
		t.Error("15 minutes away is kept")
	}
	if !LeaveTakesRide("assigned", now.Add(16*time.Minute), now) {
		t.Error("16 minutes away is taken")
	}
	if LeaveTakesRide("on_the_way", now.Add(time.Hour), now) {
		t.Error("on the way is kept")
	}
}

func TestRideRoundAllowed(t *testing.T) {
	pickup := time.Date(2026, 11, 18, 3, 0, 0, 0, time.UTC)
	if !RideRoundAllowed(1, pickup, pickup.Add(-time.Minute)) {
		t.Error("round 1 opens while pickup is ahead")
	}
	if RideRoundAllowed(1, pickup, pickup) {
		t.Error("no round at pickup")
	}
	if !RideRoundAllowed(2, pickup, pickup.Add(-10*time.Minute)) {
		t.Error("round 2 at exactly pickup - 10 min")
	}
	if RideRoundAllowed(2, pickup, pickup.Add(-8*time.Minute)) {
		t.Error("no round 2 at pickup - 8 min")
	}
}

func TestRemovedLeaveDates(t *testing.T) {
	today := d("2026-11-19")
	from, to := d("2026-11-18"), d("2026-11-22")
	lo, hi, ok := RemovedLeaveDates(today, from, to, AddDays(from, -1)) // cancel a running leave
	if !ok || !lo.Equal(today) || !hi.Equal(to) {
		t.Errorf("cancel: %v %v %v", lo, hi, ok)
	}
	lo, hi, ok = RemovedLeaveDates(today, from, to, d("2026-11-20"))
	if !ok || !lo.Equal(d("2026-11-21")) || !hi.Equal(to) {
		t.Errorf("shorten: %v %v %v", lo, hi, ok)
	}
}

func TestFitLeave(t *testing.T) {
	date := d("2026-11-18")
	p := time.Date(2026, 11, 18, 3, 0, 0, 0, time.UTC)
	res := Fit(FitInput{Ride: Trip{Pickup: p, Drop: p.Add(51 * time.Minute)}, Date: date, Leave: []time.Time{date}})
	if res.Fits || res.Reason != FitLeave {
		t.Errorf("%+v, want leave", res)
	}
}
