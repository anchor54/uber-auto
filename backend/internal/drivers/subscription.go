package drivers

// D5, subscription renewal: the plan card's renewal state, renewal claims,
// the sweeper's renewal_reminders, subscription_lapse and
// release_held_slots, and earnings.month. The rules are in renewal.go; what
// a pause does to rides and slots is offers' (renewal.go there).

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/offers"
	"commute-backend/internal/scheduling"
)

// lockDriverNK takes the schedule lock (FOR NO KEY UPDATE, as offers'
// lockDriver): the pause, reactivation and the pick all start with it.
func lockDriverNK(ctx context.Context, tx pgx.Tx, id uuid.UUID) (driverRow, error) {
	var d driverRow
	err := tx.QueryRow(ctx, driverSelect+" for no key update of d", id).Scan(&d.ID, &d.Name, &d.Phone, &d.City, &d.Status,
		&d.RejectReason, &d.Reference, &d.UPI, &d.DayOff, &d.DayOffSet, &d.SubscriptionUntil, &d.Rating, &d.Version,
		&d.SubmittedAt, &d.ApprovedAt, &d.CreatedAt)
	return d, err
}

// pauseInfo is drivers.paused_at and hold_until.
type pauseInfo struct {
	PausedAt  *time.Time
	HoldUntil *time.Time
}

func readPause(ctx context.Context, q querier, id uuid.UUID) (pauseInfo, error) {
	var p pauseInfo
	err := q.QueryRow(ctx, "select paused_at, hold_until from drivers where user_id = $1", id).Scan(&p.PausedAt, &p.HoldUntil)
	return p, err
}

// monthName is "December".
func monthName(d time.Time) string { return d.Month().String() }

// shortDate is "Fri 4 Dec".
func shortDate(d time.Time) string { return d.Format("Mon 2 Jan") }

// dayMonth is "31 Dec".
func dayMonth(d time.Time) string { return d.Format("2 Jan") }

// ---------------------------------------------------------------- subscription.get

// Renewal is the D5 part of plans.get (subscription.get) for a live or
// paused driver.
type Renewal struct {
	State string `json:"state"`
	// The month paid for next.
	Month      string `json:"month"`
	MonthStart string `json:"month_start"`
	DueDate    string `json:"due_date"`
	GraceEnd   string `json:"grace_end"`
	PayBy      string `json:"pay_by"`
	// "Fri 4 Dec, 11:59 PM"
	PayByLabel string `json:"pay_by_label"`
	// Whole days to the grace end (0: "Due today"); null unless due.
	DaysLeftToPay *int `json:"days_left_to_pay"`
	// "December fee due · 3 days left", "Due today", "Paid till 30 Nov ·
	// next fee due 1 Dec", "Checking your payment · paid on 2 Dec",
	// "Paused since 5 Dec".
	Label     string  `json:"label"`
	Chip      *string `json:"chip"`
	PaidTill  *string `json:"paid_till"`
	NextDueOn string  `json:"next_due_on"`
	// While paused.
	PausedAt    *time.Time           `json:"paused_at"`
	PausedSince *string              `json:"paused_since"`
	HoldUntil   *string              `json:"hold_until"`
	HoldPassed  bool                 `json:"hold_passed"`
	Riders      []offers.PausedRider `json:"riders"`
	LatestClaim *PaymentView         `json:"latest_claim"`
	ClaimOpen   bool                 `json:"claim_open"`
	CanClaim    bool                 `json:"can_claim"`
	Warning     string               `json:"warning,omitempty"`
}

// renewal fills the D5 fields for a live or paused driver.
func (s *Service) renewal(ctx context.Context, q querier, d driverRow, out *PlanDue, today time.Time) error {
	start, _ := NextPeriod(d.SubscriptionUntil, today)
	grace := GraceEnd(start)
	r := Renewal{Month: monthName(start), MonthStart: scheduling.FormatDate(start), DueDate: scheduling.FormatDate(start),
		GraceEnd: scheduling.FormatDate(grace), PayBy: scheduling.FormatDate(grace),
		PayByLabel: shortDate(grace) + ", 11:59 PM", NextDueOn: scheduling.FormatDate(start), Riders: []offers.PausedRider{}}
	if d.SubscriptionUntil != nil {
		pt := scheduling.FormatDate(*d.SubscriptionUntil)
		r.PaidTill = &pt
	}
	var err error
	if r.LatestClaim, err = latestPayment(ctx, q, d.ID); err != nil {
		return err
	}
	var waiting int
	if err := q.QueryRow(ctx, `select count(*) from subscription_payments where driver_id = $1 and status = 'claimed'`, d.ID).Scan(&waiting); err != nil {
		return err
	}
	r.ClaimOpen = waiting > 0
	var confirmed int
	if err := q.QueryRow(ctx, `select count(*) from subscription_payments where driver_id = $1 and status = 'confirmed' and period_start = $2`,
		d.ID, start).Scan(&confirmed); err != nil {
		return err
	}
	r.State = RenewalState(d.Status, d.SubscriptionUntil, today, r.ClaimOpen)
	r.CanClaim = !r.ClaimOpen && confirmed == 0 && ClaimAllowed(start, today)
	switch r.State {
	case StateDue:
		n := DaysLeft(start, today)
		r.DaysLeftToPay = &n
		if n == 0 {
			r.Label = fmt.Sprintf("%s fee due today", r.Month)
			c := "Due today"
			r.Chip = &c
		} else {
			r.Label = fmt.Sprintf("%s fee due · %d %s left", r.Month, n, plural(n, "day", "days"))
			c := fmt.Sprintf("Due · %d %s left", n, plural(n, "day", "days"))
			r.Chip = &c
		}
		r.Warning = fmt.Sprintf("If we haven't received it by %s, your account pauses and your riders' rides go to other drivers until you pay.",
			dayMonth(grace))
	case StateClaimed:
		on := today
		if r.LatestClaim != nil {
			on = scheduling.DateOf(r.LatestClaim.ClaimedAt, s.location())
		}
		r.Label = "Checking your payment · paid on " + dayMonth(on)
	case StatePaid:
		paid := ""
		if r.PaidTill != nil {
			paid = dayMonth(*d.SubscriptionUntil)
		}
		r.Label = fmt.Sprintf("Paid till %s · next fee due %s", paid, dayMonth(start))
	case StatePaused:
		p, err := readPause(ctx, q, d.ID)
		if err != nil {
			return err
		}
		r.PausedAt = p.PausedAt
		since := today
		if p.PausedAt != nil {
			since = scheduling.DateOf(*p.PausedAt, s.location())
		}
		ps := scheduling.FormatDate(since)
		r.PausedSince = &ps
		r.Label = "Paused since " + dayMonth(since)
		c := r.Label
		r.Chip = &c
		if p.HoldUntil != nil {
			hu := scheduling.FormatDate(*p.HoldUntil)
			r.HoldUntil = &hu
			r.HoldPassed = Releases(p.HoldUntil, today)
			if r.HoldPassed {
				r.Warning = "Your riders have been offered to other drivers."
			} else {
				r.Warning = fmt.Sprintf("After %s, your riders are offered other regular drivers and may not come back.", dayMonth(*p.HoldUntil))
			}
			if s.Offers != nil {
				if r.Riders, err = s.Offers.PausedRiders(ctx, q, d.ID, since, *p.HoldUntil); err != nil {
					return err
				}
			}
		}
	}
	out.Renewal = &r
	out.State = r.State
	out.SubscriptionUntil = r.PaidTill
	out.DueDate, out.GraceEnd, out.HoldUntil = &r.DueDate, &r.GraceEnd, r.HoldUntil
	out.LatestClaim = r.LatestClaim
	out.Price = out.MonthlyPrice
	return nil
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// ---------------------------------------------------------------- claims

// parsePeriod reads "2026-12-01" or "2026-12".
func parsePeriod(s string) (time.Time, error) {
	s = strings.TrimSpace(s)
	if t, err := scheduling.ParseDate(s); err == nil {
		return t, nil
	}
	t, err := time.Parse("2006-01", s)
	if err != nil {
		return time.Time{}, errf(422, "bad_period", "period_start must be YYYY-MM-DD or YYYY-MM")
	}
	return t, nil
}

// claimRenewal is driver.claim_payment for a live or paused driver: the
// month after subscription_until (this month when that is further back),
// full price, allowed from 4 days before the month.
func (s *Service) claimRenewal(ctx context.Context, tx pgx.Tx, d driverRow, periodStart string, now, today time.Time) (uuid.UUID, *PaymentView, error) {
	start, end := NextPeriod(d.SubscriptionUntil, today)
	if periodStart != "" {
		ps, err := parsePeriod(periodStart)
		if err != nil {
			return uuid.Nil, nil, err
		}
		p := MonthStart(ps)
		switch {
		case p.Before(start):
			// A month already paid (or claimed): already_claimed.
			pay, err := scanPayment(tx.QueryRow(ctx, paymentSelect+`where p.driver_id = $1 and p.status in ('claimed', 'confirmed')
				and p.period_end >= $2 order by p.claimed_at desc limit 1`, d.ID, p))
			if err == nil {
				return uuid.Nil, &pay, errClaimed
			}
			if !noRows(err) {
				return uuid.Nil, nil, err
			}
			return uuid.Nil, nil, errf(422, "bad_period", "The month due now is %s.", monthName(start))
		case p.After(start):
			if !ClaimAllowed(p, today) {
				return uuid.Nil, nil, errf(409, "not_due", "You can pay for %s from %s.", monthName(p), dayMonth(p.AddDate(0, 0, -ClaimEarlyDays)))
			}
			return uuid.Nil, nil, errf(409, "not_due", "Pay for %s first.", monthName(start))
		}
	}
	// One open claim at a time, and one claimed or confirmed payment per month.
	pay, err := scanPayment(tx.QueryRow(ctx, paymentSelect+`where p.driver_id = $1 and (p.status = 'claimed'
		or (p.status = 'confirmed' and p.period_start = $2)) order by p.claimed_at desc limit 1`, d.ID, start))
	if err == nil {
		return uuid.Nil, &pay, errClaimed
	} else if !noRows(err) {
		return uuid.Nil, nil, err
	}
	if !ClaimAllowed(start, today) {
		return uuid.Nil, nil, errf(409, "not_due", "You can pay for %s from %s.", monthName(start), dayMonth(start.AddDate(0, 0, -ClaimEarlyDays)))
	}
	v, err := readVehicle(ctx, tx, d.ID)
	if err != nil {
		return uuid.Nil, nil, err
	}
	if v == nil {
		return uuid.Nil, nil, errf(409, "not_approved", "Choose a plan once you're approved.")
	}
	plan, err := readPlan(ctx, tx, v.Type, v.class())
	if err != nil {
		return uuid.Nil, nil, err
	}
	if plan == nil {
		return uuid.Nil, nil, fmt.Errorf("no plan for %s %s", v.Type, v.class())
	}
	amount := plan.MonthlyPrice
	var payID uuid.UUID
	err = tx.QueryRow(ctx, `insert into subscription_payments (driver_id, period_start, period_end, amount, reference, status, claimed_at, created_at)
		values ($1, $2, $3, $4, $5, 'claimed', $6, $6) returning id`, d.ID, start, end, amount, d.Reference, now).Scan(&payID)
	if uniqueViolation(err, "subscription_payments_one_per_period") {
		return uuid.Nil, nil, errClaimed
	}
	if err != nil {
		return uuid.Nil, nil, err
	}
	if err := event(ctx, tx, now, d.ID, "subscription_payment", payID, "payment_claimed", map[string]any{"old_status": nil, "new_status": "claimed",
		"driver_id": d.ID, "amount": amount, "period_start": scheduling.FormatDate(start), "period_end": scheduling.FormatDate(end), "renewal": true}); err != nil {
		return uuid.Nil, nil, err
	}
	return payID, nil, pushAdmins(ctx, tx, now, "admin_payment_claimed", "Payment to confirm",
		fmt.Sprintf("%s says they've paid ₹%d.", d.Name, amount), map[string]string{"payment_id": payID.String(), "driver_id": d.ID.String()})
}

// ---------------------------------------------------------------- sweeper

// RenewalCounts is what the renewal steps did in one sweep.
type RenewalCounts struct {
	Reminders int `json:"renewal_reminders"`
	Paused    int `json:"subscription_lapse"`
	Released  int `json:"release_held_slots"`
}

// RenewalReminders is the renewal_reminders step: at 10:00 local 3 days
// before the 1st, on the 1st and on the 3rd, each live driver with no claimed
// or confirmed payment for the month (and not paid through it) gets one push
// of that kind; the subscription_reminders row makes it go once.
func (s *Service) RenewalReminders(ctx context.Context) (int, error) {
	now := s.now()
	local := now.In(s.location())
	today := s.today(now)
	period := ReminderPeriod(today)
	kind := DueReminder(period, today, local.Hour()*60+local.Minute())
	if kind == "" {
		return 0, nil
	}
	end := MonthEnd(period)
	rows, err := s.DB.Query(ctx, `select d.user_id from drivers d
		where d.status = 'live' and d.subscription_until is not null and d.subscription_until < $1
		  and not exists (select 1 from subscription_payments p where p.driver_id = d.user_id and p.status in ('claimed', 'confirmed')
		                  and p.period_start between $1 and $2)
		  and not exists (select 1 from subscription_reminders r where r.driver_id = d.user_id and r.period_start = $1 and r.kind = $3)
		order by d.user_id`, period, end, kind)
	if err != nil {
		return 0, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return 0, err
	}
	sent := 0
	for _, id := range ids {
		err := s.tx(ctx, func(tx pgx.Tx) error {
			d, err := lockDriverNK(ctx, tx, id)
			if err != nil {
				return err
			}
			if d.Status != StatusLive || d.SubscriptionUntil == nil || !d.SubscriptionUntil.Before(period) {
				return nil
			}
			var claimed int
			if err := tx.QueryRow(ctx, `select count(*) from subscription_payments where driver_id = $1 and status in ('claimed', 'confirmed')
				and period_start between $2 and $3`, id, period, end).Scan(&claimed); err != nil {
				return err
			}
			if claimed > 0 {
				return nil
			}
			tag, err := tx.Exec(ctx, `insert into subscription_reminders (driver_id, period_start, kind, sent_at) values ($1, $2, $3, $4)
				on conflict do nothing`, id, period, kind, now)
			if err != nil || tag.RowsAffected() == 0 {
				return err
			}
			price := 0
			if v, err := readVehicle(ctx, tx, id); err != nil {
				return err
			} else if v != nil {
				if p, err := readPlan(ctx, tx, v.Type, v.class()); err != nil {
					return err
				} else if p != nil {
					price = p.MonthlyPrice
				}
			}
			title, body := reminderText(kind, period, price)
			if err := event(ctx, tx, now, id, "driver", id, "renewal_reminder", map[string]any{"kind": kind, "period_start": scheduling.FormatDate(period)}); err != nil {
				return err
			}
			sent++
			return push(ctx, tx, now, id, "renewal_reminder", title, body,
				map[string]string{"driver_id": id.String(), "reminder": kind, "period_start": scheduling.FormatDate(period)})
		})
		if err != nil {
			return sent, err
		}
	}
	return sent, nil
}

// reminderText is the reminder push for [kind].
func reminderText(kind string, period time.Time, price int) (title, body string) {
	m := monthName(period)
	switch kind {
	case ReminderBeforeDue:
		return "Plan fee due soon", fmt.Sprintf("Your %s fee of ₹%d is due on %s.", m, price, dayMonth(period))
	case ReminderDue:
		return "Plan fee due", fmt.Sprintf("Your %s fee of ₹%d is due. Pay by %s to keep getting requests.", m, price, dayMonth(GraceEnd(period)))
	}
	return "1 day left", fmt.Sprintf("1 day left to pay your %s fee.", m)
}

// SubscriptionLapse is the subscription_lapse step: a live driver whose
// grace is over, with no confirmed payment for the month and no claim
// younger than 3 days, is paused (hold_until = today + 6); their rides in
// the hold go to covers; pushes. One transaction per driver.
func (s *Service) SubscriptionLapse(ctx context.Context) (int, error) {
	now := s.now()
	today := s.today(now)
	// Grace over: today > subscription_until + 1 + 3.
	rows, err := s.DB.Query(ctx, `select user_id from drivers where status = 'live' and subscription_until is not null
		and subscription_until < $1 order by user_id`, today.AddDate(0, 0, -(GraceDays+1)))
	if err != nil {
		return 0, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return 0, err
	}
	paused := 0
	for _, id := range ids {
		err := s.tx(ctx, func(tx pgx.Tx) error {
			ok, err := s.pauseIfLapsed(ctx, tx, id, now, today)
			if ok {
				paused++
			}
			return err
		})
		if err != nil {
			s.log().Error("subscription_lapse", "driver", id, "err", err)
		}
	}
	return paused, nil
}

func (s *Service) log() interface{ Error(string, ...any) } {
	if s.Log == nil {
		return noLog{}
	}
	return s.Log
}

type noLog struct{}

func (noLog) Error(string, ...any) {}

func (s *Service) pauseIfLapsed(ctx context.Context, tx pgx.Tx, id uuid.UUID, now, today time.Time) (bool, error) {
	d, err := lockDriverNK(ctx, tx, id)
	if err != nil {
		return false, err
	}
	if d.Status != StatusLive || d.SubscriptionUntil == nil {
		return false, nil
	}
	start := DueDate(*d.SubscriptionUntil)
	var confirmed int
	if err := tx.QueryRow(ctx, `select count(*) from subscription_payments where driver_id = $1 and status = 'confirmed'
		and period_start <= $2 and period_end >= $2`, id, start).Scan(&confirmed); err != nil {
		return false, err
	}
	var claim *time.Time
	if err := tx.QueryRow(ctx, `select max(claimed_at) from subscription_payments where driver_id = $1 and status = 'claimed'`, id).Scan(&claim); err != nil {
		return false, err
	}
	if !Lapses(d.SubscriptionUntil, today, now, confirmed > 0, claim) {
		return false, nil
	}
	hold := HoldUntil(today)
	tag, err := tx.Exec(ctx, `update drivers set status = 'paused', paused_at = $2, hold_until = $3, one_time_on = false,
		version = version + 1, updated_at = $2 where user_id = $1 and status = 'live'`, id, now, hold)
	if err != nil {
		return false, err
	}
	if tag.RowsAffected() == 0 {
		return false, nil
	}
	if err := statusEvent(ctx, tx, now, id, id, StatusLive, StatusPaused, map[string]any{
		"reason": "subscription_lapse", "subscription_until": scheduling.FormatDate(*d.SubscriptionUntil),
		"hold_until": scheduling.FormatDate(hold)}); err != nil {
		return false, err
	}
	if s.Offers != nil {
		if _, err := s.Offers.PauseRides(ctx, tx, id, today, hold, now); err != nil {
			return false, err
		}
	}
	return true, push(ctx, tx, now, id, "driver_paused", "Account paused",
		fmt.Sprintf("Your account is paused. Your riders are held for you until %s.", dayMonth(hold)),
		map[string]string{"driver_id": id.String(), "hold_until": scheduling.FormatDate(hold)})
}

// ReleaseHeldSlots is the release_held_slots step: a driver still paused
// after hold_until who still has slots has each released with a slot offer.
func (s *Service) ReleaseHeldSlots(ctx context.Context) (int, error) {
	if s.Offers == nil {
		return 0, nil
	}
	now := s.now()
	today := s.today(now)
	rows, err := s.DB.Query(ctx, `select d.user_id from drivers d where d.status = 'paused' and d.hold_until < $1
		and exists (select 1 from series_slots sl join series se on se.id = sl.series_id
		            where sl.driver_id = d.user_id and sl.active and se.status in ('active', 'paused'))
		order by d.user_id`, today)
	if err != nil {
		return 0, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return 0, err
	}
	n := 0
	for _, id := range ids {
		err := s.tx(ctx, func(tx pgx.Tx) error {
			d, err := lockDriverNK(ctx, tx, id)
			if err != nil {
				return err
			}
			p, err := readPause(ctx, tx, id)
			if err != nil {
				return err
			}
			if d.Status != StatusPaused || !Releases(p.HoldUntil, today) {
				return nil
			}
			res, err := s.Offers.ReleaseHeldSlots(ctx, tx, id, now)
			if err != nil {
				return err
			}
			if len(res.Slots) > 0 {
				n++
				return event(ctx, tx, now, id, "driver", id, "held_slots_released", map[string]any{"slots": res.Slots})
			}
			return nil
		})
		if err != nil {
			s.log().Error("release_held_slots", "driver", id, "err", err)
		}
	}
	return n, nil
}

// RunRenewal runs the three renewal steps in order.
func (s *Service) RunRenewal(ctx context.Context) (RenewalCounts, error) {
	var c RenewalCounts
	var errs []error
	var err error
	c.Reminders, err = s.RenewalReminders(ctx)
	errs = append(errs, err)
	c.Paused, err = s.SubscriptionLapse(ctx)
	errs = append(errs, err)
	c.Released, err = s.ReleaseHeldSlots(ctx)
	errs = append(errs, err)
	return c, errors.Join(errs...)
}
