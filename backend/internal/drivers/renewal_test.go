package drivers

import (
	"testing"
	"time"
)

func d(y int, m time.Month, day int) time.Time { return date(y, m, day) }

func TestReminderDays(t *testing.T) {
	cases := []struct {
		period    time.Time
		beforeDue time.Time
	}{
		{d(2026, 12, 1), d(2026, 11, 28)}, // 30-day November
		{d(2027, 1, 1), d(2026, 12, 29)},  // 31-day December
		{d(2027, 3, 1), d(2027, 2, 26)},   // 28-day February
		{d(2028, 3, 1), d(2028, 2, 27)},   // 29-day February
	}
	for _, c := range cases {
		if got := ReminderDay(c.period, ReminderBeforeDue); !got.Equal(c.beforeDue) {
			t.Errorf("%v before_due %v, want %v", c.period, got, c.beforeDue)
		}
		if got := ReminderDay(c.period, ReminderDue); !got.Equal(c.period) {
			t.Errorf("due %v", got)
		}
		if got := ReminderDay(c.period, ReminderLastDay); !got.Equal(c.period.AddDate(0, 0, 2)) {
			t.Errorf("last_day %v", got)
		}
	}
}

func TestDueReminder(t *testing.T) {
	p := d(2026, 12, 1)
	cases := []struct {
		today  time.Time
		minute int
		want   string
	}{
		{d(2026, 11, 27), 12 * 60, ""},
		{d(2026, 11, 28), 9*60 + 59, ""},
		{d(2026, 11, 28), 10 * 60, ReminderBeforeDue},
		{d(2026, 11, 30), 23 * 60, ReminderBeforeDue},
		{d(2026, 12, 1), 10 * 60, ReminderDue},
		{d(2026, 12, 3), 10 * 60, ReminderLastDay},
		{d(2026, 12, 4), 23 * 60, ReminderLastDay},
		{d(2026, 12, 5), 10 * 60, ""},
	}
	for _, c := range cases {
		if got := DueReminder(p, c.today, c.minute); got != c.want {
			t.Errorf("%v %d: %q, want %q", c.today, c.minute, got, c.want)
		}
	}
	if got := ReminderPeriod(d(2026, 11, 28)); !got.Equal(p) {
		t.Errorf("period on 28 Nov %v", got)
	}
	if got := ReminderPeriod(d(2026, 12, 3)); !got.Equal(p) {
		t.Errorf("period on 3 Dec %v", got)
	}
	if got := ReminderPeriod(d(2027, 2, 26)); !got.Equal(d(2027, 3, 1)) {
		t.Errorf("period on 26 Feb %v", got)
	}
}

func TestDueAndGrace(t *testing.T) {
	for _, paid := range []time.Time{d(2026, 11, 30), d(2026, 12, 31), d(2027, 2, 28), d(2028, 2, 29)} {
		due := DueDate(paid)
		if due.Day() != 1 {
			t.Errorf("due after %v is %v", paid, due)
		}
		if g := GraceEnd(due); g.Day() != 4 || g.Month() != due.Month() {
			t.Errorf("grace end %v", g)
		}
	}
	if got := HoldUntil(d(2026, 12, 5)); !got.Equal(d(2026, 12, 11)) {
		t.Errorf("hold_until %v", got)
	}
	if got := HoldUntil(d(2026, 12, 7)); !got.Equal(d(2026, 12, 13)) {
		t.Errorf("hold_until (late) %v", got)
	}
	if !Releases(ptrT(d(2026, 12, 11)), d(2026, 12, 12)) || Releases(ptrT(d(2026, 12, 11)), d(2026, 12, 11)) {
		t.Error("release on the 12th, not the 11th")
	}
	if n := DaysLeft(d(2026, 12, 1), d(2026, 12, 1)); n != 3 {
		t.Errorf("days left on the 1st %d", n)
	}
	if n := DaysLeft(d(2026, 12, 1), d(2026, 12, 4)); n != 0 {
		t.Errorf("days left on the 4th %d", n)
	}
}

func ptrT(t time.Time) *time.Time { return &t }

func TestLapses(t *testing.T) {
	ist := time.FixedZone("IST", 330*60)
	paid := ptrT(d(2026, 11, 30))
	now5 := time.Date(2026, 12, 5, 0, 5, 0, 0, ist)
	if Lapses(paid, d(2026, 12, 4), time.Date(2026, 12, 4, 23, 59, 0, 0, ist), false, nil) {
		t.Error("lapsed during the grace")
	}
	if !Lapses(paid, d(2026, 12, 5), now5, false, nil) {
		t.Error("not lapsed on the 5th")
	}
	if Lapses(paid, d(2026, 12, 5), now5, true, nil) {
		t.Error("lapsed with a confirmed payment")
	}
	young := time.Date(2026, 12, 4, 23, 0, 0, 0, ist)
	if Lapses(paid, d(2026, 12, 5), now5, false, &young) {
		t.Error("a young claim didn't hold the pause")
	}
	old := time.Date(2026, 12, 1, 10, 0, 0, 0, ist)
	if !Lapses(paid, d(2026, 12, 5), now5, false, &old) {
		t.Error("a 4-day-old claim held the pause")
	}
	if Lapses(nil, d(2026, 12, 5), now5, false, nil) {
		t.Error("lapsed with no subscription")
	}
}

func TestClaimRulesAndState(t *testing.T) {
	if ClaimAllowed(d(2027, 1, 1), d(2026, 12, 20)) || !ClaimAllowed(d(2027, 1, 1), d(2026, 12, 28)) || ClaimAllowed(d(2027, 1, 1), d(2026, 12, 27)) {
		t.Error("January claims open on 28 Dec")
	}
	if !ClaimAllowed(d(2026, 12, 1), d(2026, 11, 27)) {
		t.Error("December claims open on 27 Nov")
	}
	paid := ptrT(d(2026, 11, 30))
	if s, e := NextPeriod(paid, d(2026, 11, 28)); !s.Equal(d(2026, 12, 1)) || !e.Equal(d(2026, 12, 31)) {
		t.Errorf("next period %v %v", s, e)
	}
	if s, _ := NextPeriod(paid, d(2027, 1, 15)); !s.Equal(d(2027, 1, 1)) {
		t.Errorf("next period long after %v", s)
	}
	for _, c := range []struct {
		status string
		today  time.Time
		claim  bool
		want   string
	}{
		{StatusLive, d(2026, 11, 27), false, StatePaid},
		{StatusLive, d(2026, 11, 28), false, StateDue},
		{StatusLive, d(2026, 12, 2), false, StateDue},
		{StatusLive, d(2026, 12, 2), true, StateClaimed},
		{StatusPaused, d(2026, 12, 6), true, StatePaused},
	} {
		if got := RenewalState(c.status, paid, c.today, c.claim); got != c.want {
			t.Errorf("%s %v claim=%v: %s, want %s", c.status, c.today, c.claim, got, c.want)
		}
	}
}

func TestEarningsTotals(t *testing.T) {
	got := EarningsTotals([]EarningsRide{{197, MarkUPI}, {197, MarkUPI}, {197, MarkCash}, {197, MarkNotPaid}, {197, ""}})
	if got.UPI != 394 || got.UPICount != 2 || got.Cash != 197 || got.CashCount != 1 || got.NotPaid != 394 || got.NotPaidCount != 2 {
		t.Errorf("%+v", got)
	}
}
