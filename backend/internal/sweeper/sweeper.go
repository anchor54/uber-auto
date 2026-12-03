// Package sweeper is the timed work: one RunOnce per minute (Cloud Scheduler
// calls POST /internal/sweep). Each step selects what is due by comparing
// with now, so a missed run is caught up by the next.
package sweeper

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"time"

	"github.com/google/uuid"

	"commute-backend/internal/clock"
	"commute-backend/internal/drivers"
	"commute-backend/internal/notify"
	"commute-backend/internal/offers"

	"github.com/jackc/pgx/v5/pgxpool"
)

// Sweeper runs the steps in order.
type Sweeper struct {
	DB     *pgxpool.Pool
	Clock  clock.Clock
	Offers *offers.Service
	// D5: renewal_reminders, subscription_lapse, release_held_slots.
	Drivers *drivers.Service
	Outbox  *notify.Outbox
	// Optional: pinged after each run (Healthchecks.io); no ping for 5
	// minutes raises an alert there.
	HeartbeatURL string
	Log          *slog.Logger
}

// Counts is what one run did, per step.
type Counts struct {
	CloseOffers   offers.CloseCounts    `json:"close_offers"`
	Renewal       drivers.RenewalCounts `json:"renewal"`
	EndSeries     int                   `json:"end_series"`
	PauseStatus   int                   `json:"pause_status"`
	GenerateRides int                   `json:"generate_rides"`
	Rides         offers.RideCounts     `json:"rides"`
	SwitchOff     int                   `json:"one_time_switch_off"`
	SendOutbox    int                   `json:"send_outbox"`
}

func (s *Sweeper) log() *slog.Logger {
	if s.Log == nil {
		return slog.Default()
	}
	return s.Log
}

// RunOnce runs close_offers, renewal, end_series, pause_status, generate_rides, the ride tasks
// (on_my_way_check with its outage limit, unfilled rides, evening_reminder,
// close_stale_rides), one_time_switch_off and send_outbox once, and records the run in
// sweeper_runs.
func (s *Sweeper) RunOnce(ctx context.Context) (Counts, error) {
	var c Counts
	started := s.Clock.Now()
	var runID uuid.UUID
	if err := s.DB.QueryRow(ctx, "insert into sweeper_runs (started_at, created_at) values ($1, $1) returning id", started).Scan(&runID); err != nil {
		return c, err
	}
	var firstErr error
	note := func(step string, err error) {
		if err != nil {
			s.log().Error("sweep step failed", "step", step, "err", err)
			if firstErr == nil {
				firstErr = err
			}
		}
	}
	var err error
	c.CloseOffers, err = s.Offers.CloseDueOffers(ctx)
	note("close_offers", err)
	if s.Drivers != nil {
		c.Renewal, err = s.Drivers.RunRenewal(ctx)
		note("renewal", err)
	}
	// R5: series past their last ride's date end (before generation, so
	// nothing is made for them).
	c.EndSeries, err = s.Offers.EndDueSeries(ctx)
	note("end_series", err)
	c.PauseStatus, err = s.Offers.PauseStatuses(ctx)
	note("pause_status", err)
	c.GenerateRides, err = s.Offers.GenerateDueRides(ctx)
	note("generate_rides", err)
	c.Rides, err = s.Offers.RunRideTasks(ctx)
	note("ride_tasks", err)
	c.SwitchOff, err = s.Offers.SwitchOffStale(ctx)
	note("one_time_switch_off", err)
	c.SendOutbox, err = s.Outbox.SendDue(ctx)
	note("send_outbox", err)

	counts, _ := json.Marshal(c)
	var errText *string
	if firstErr != nil {
		e := firstErr.Error()
		errText = &e
	}
	if _, err := s.DB.Exec(ctx, "update sweeper_runs set finished_at = $2, counts = $3, error = $4 where id = $1",
		runID, s.Clock.Now(), counts, errText); err != nil && firstErr == nil {
		firstErr = err
	}
	if s.HeartbeatURL != "" && firstErr == nil {
		go s.ping()
	}
	return c, firstErr
}

func (s *Sweeper) ping() {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.HeartbeatURL, nil)
	if err != nil {
		return
	}
	if res, err := http.DefaultClient.Do(req); err == nil {
		res.Body.Close()
	}
}

// Loop runs RunOnce every [every] until ctx ends (the worker process).
func (s *Sweeper) Loop(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		if _, err := s.RunOnce(ctx); err != nil {
			s.log().Error("sweep failed", "err", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}
