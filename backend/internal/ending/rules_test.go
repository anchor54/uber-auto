package ending

import (
	"testing"
	"time"
)

var ist = time.FixedZone("IST", 330*60)

func at(day, h, m int) time.Time { return time.Date(2026, 11, day, h, m, 0, 0, ist) }

func TestCheckLastRide(t *testing.T) {
	now := at(23, 10, 0)
	cases := []struct {
		name string
		r    Ride
		want string
	}{
		{"assigned, days ahead", Ride{PickupAt: at(27, 18, 30), Status: Assigned}, OK},
		{"return leg is fine", Ride{PickupAt: at(23, 18, 30), Status: Assigned}, OK},
		{"needs a driver", Ride{PickupAt: at(25, 8, 30), Status: NeedsDriver}, OK},
		{"61 minutes away", Ride{PickupAt: now.Add(61 * time.Minute), Status: Assigned}, OK},
		{"exactly 60 minutes", Ride{PickupAt: now.Add(60 * time.Minute), Status: Assigned}, TooCloseToPickup},
		{"30 minutes", Ride{PickupAt: now.Add(30 * time.Minute), Status: Assigned}, TooCloseToPickup},
		{"past", Ride{PickupAt: at(23, 8, 30), Status: Assigned}, NotAFutureRide},
		{"skipped", Ride{PickupAt: at(25, 8, 30), Status: Skipped, SkipReason: "rider"}, NotAFutureRide},
		{"paused", Ride{PickupAt: at(25, 8, 30), Status: Skipped, SkipReason: "pause"}, NotAFutureRide},
		{"cancelled", Ride{PickupAt: at(25, 8, 30), Status: Cancelled}, NotAFutureRide},
		{"on the way", Ride{PickupAt: at(23, 10, 30), Status: OnTheWay}, NotAFutureRide},
	}
	for _, c := range cases {
		if got := CheckLastRide(c.r, now); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

func TestLastRideChoices(t *testing.T) {
	now := at(23, 7, 40)
	rides := []Ride{
		{PickupAt: at(23, 8, 30), Status: Assigned},
		{PickupAt: at(23, 18, 30), Status: Assigned},
		{PickupAt: at(25, 8, 30), Status: Skipped, SkipReason: "rider"},
		{PickupAt: at(25, 18, 30), Status: NeedsDriver},
	}
	got := LastRideChoices(rides, now)
	if len(got) != 2 || got[0] != 1 || got[1] != 3 {
		t.Errorf("choices %v, want [1 3]", got)
	}
}

func TestCancels(t *testing.T) {
	now := at(23, 10, 0)
	last := at(27, 18, 30)
	cases := []struct {
		name      string
		r         Ride
		last, now bool
	}{
		{"before the last ride", Ride{PickupAt: at(25, 8, 30), Status: Assigned}, false, true},
		{"the last ride itself", Ride{PickupAt: last, Status: Assigned}, false, true},
		{"after, assigned", Ride{PickupAt: at(30, 8, 30), Status: Assigned}, true, true},
		{"after, needs a driver", Ride{PickupAt: at(30, 8, 30), Status: NeedsDriver}, true, true},
		{"after, rider skipped", Ride{PickupAt: at(30, 8, 30), Status: Skipped, SkipReason: "rider"}, false, false},
		{"after, paused", Ride{PickupAt: at(30, 8, 30), Status: Skipped, SkipReason: "pause"}, true, true},
		{"on the way", Ride{PickupAt: at(23, 10, 30), Status: OnTheWay}, false, false},
		{"inside the hour (end now has no cutoff)", Ride{PickupAt: at(23, 10, 30), Status: Assigned}, false, true},
		{"already past", Ride{PickupAt: at(23, 8, 30), Status: Assigned}, false, false},
		{"completed", Ride{PickupAt: at(23, 8, 30), Status: Completed}, false, false},
	}
	for _, c := range cases {
		if got := Cancels(c.r, &last, now); got != c.last {
			t.Errorf("%s with a last ride: %v, want %v", c.name, got, c.last)
		}
		if got := Cancels(c.r, nil, now); got != c.now {
			t.Errorf("%s, end now: %v, want %v", c.name, got, c.now)
		}
	}
}

func TestRestoreDecision(t *testing.T) {
	now := at(24, 10, 0)
	ended := Ride{PickupAt: at(30, 8, 30), Status: Cancelled, CancelReason: CancelReasonSeriesEnded}
	if got := RestoreDecision(ended, now, false, true, true); got != BackAssigned {
		t.Errorf("fits: %s", got)
	}
	if got := RestoreDecision(ended, now, false, true, false); got != BackOffered {
		t.Errorf("doesn't fit: %s", got)
	}
	if got := RestoreDecision(ended, now, false, false, false); got != BackOffered {
		t.Errorf("no slot driver: %s", got)
	}
	if got := RestoreDecision(ended, now, true, true, true); got != BackPaused {
		t.Errorf("in a pause: %s", got)
	}
	close := ended
	close.PickupAt = now.Add(45 * time.Minute)
	if got := RestoreDecision(close, now, false, true, true); got != StayCancelled {
		t.Errorf("past the cutoff: %s", got)
	}
	other := ended
	other.CancelReason = "rider"
	if got := RestoreDecision(other, now, false, true, true); got != StayCancelled {
		t.Errorf("cancelled for another reason: %s", got)
	}
}

func TestStatusesAndWindows(t *testing.T) {
	for st, want := range map[string]bool{"active": true, "paused": true, "no_driver_found": true, "finding_driver": false, "ended": false} {
		if CanEnd(st) != want {
			t.Errorf("CanEnd(%s) = %v", st, !want)
		}
	}
	d27 := time.Date(2026, 11, 27, 0, 0, 0, 0, time.UTC)
	d28 := time.Date(2026, 11, 28, 0, 0, 0, 0, time.UTC)
	if DueToEnd("active", &d27, d27) || !DueToEnd("active", &d27, d28) || DueToEnd("ended", &d27, d28) || DueToEnd("active", nil, d28) {
		t.Error("DueToEnd")
	}
	done := at(20, 9, 30)
	if !PaidMarkOpen(&done, done, done.Add(6*24*time.Hour)) || PaidMarkOpen(&done, done, done.Add(8*24*time.Hour)) {
		t.Error("PaidMarkOpen")
	}
	today := time.Date(2026, 11, 23, 0, 0, 0, 0, time.UTC)
	for m, want := range map[string]bool{"2026-11": true, "2026-06": true, "2026-05": false, "2026-12": false, "2025-11": false} {
		mm, _ := time.Parse("2006-01", m)
		if MonthAllowed(mm, today) != want {
			t.Errorf("MonthAllowed(%s) = %v", m, !want)
		}
	}
	ended := at(1, 10, 0)
	if !ShowAsPast(&ended, at(23, 10, 0)) || ShowAsPast(&ended, ended.Add(31*24*time.Hour)) || ShowAsPast(nil, ended) {
		t.Error("ShowAsPast")
	}
}
