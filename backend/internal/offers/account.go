package offers

// R5, the Account tab: the rider's series cards, how they usually pay, this
// month's ride and unpaid counts, and ride history by month with the
// rider's paid marks.

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/ending"
	"commute-backend/internal/lifecycle"
	"commute-backend/internal/scheduling"
)

// SeriesCard is one series on Account (and Home).
type SeriesCard struct {
	SeriesView
	// "Koramangala ⇄ Whitefield", "Mon, Wed and Fri".
	Route string `json:"route"`
	Days  string `json:"days"`
	// "Per ride, paid to Ravi" / "paid to your drivers".
	Fare      int    `json:"fare"`
	PaidTo    string `json:"paid_to"`
	FareLine  string `json:"fare_line"`
	LastLine  string `json:"last_ride_line,omitempty"`
	CanEnd    bool   `json:"can_end"`
	CanKeep   bool   `json:"can_keep"`
	IsPast    bool   `json:"is_past"`
	EndedLine string `json:"ended_line,omitempty"`
	// The status chip (R5.1).
	Chip string `json:"chip"`
	// The series' driver when every weekday has the same one.
	Driver *DriverView `json:"driver"`
}

// MonthCounts is "{n} rides · ₹{amount} marked paid · {m} not marked".
type MonthCounts struct {
	Month           string `json:"month"`
	Rides           int    `json:"rides"`
	Completed       int    `json:"completed"`
	MarkedPaid      int    `json:"marked_paid"`
	PaidAmount      int    `json:"paid_amount"`
	NotMarked       int    `json:"not_marked"`
	NotMarkedAmount int    `json:"not_marked_amount"`
	Line            string `json:"line"`
}

// Account is account.get.
type Account struct {
	ID           uuid.UUID    `json:"id"`
	Name         string       `json:"name"`
	Phone        string       `json:"phone"`
	UsualPayment string       `json:"usual_payment"`
	Series       []SeriesCard `json:"series"`
	Past         []SeriesCard `json:"past"`
	ThisMonth    MonthCounts  `json:"month"`
	// Flattened for the "Ride history · {month}" line.
	MonthRides     int  `json:"month_rides"`
	MonthNotMarked int  `json:"month_not_marked"`
	HasSeries      bool `json:"has_series"`
}

func (s *Service) seriesCard(ctx context.Context, q querier, id uuid.UUID, now time.Time) (SeriesCard, error) {
	v, err := s.seriesView(ctx, q, id)
	if err != nil {
		return SeriesCard{}, err
	}
	c := SeriesCard{SeriesView: v, Fare: v.SuggestedFare}
	c.Route = fmt.Sprintf("%s ⇄ %s", label(v.Pickup.Label, "Pickup"), label(v.Drop.Label, "Drop-off"))
	var days []int
	drivers := map[uuid.UUID]string{}
	for _, sl := range v.Slots {
		if !slices.Contains(days, sl.Weekday) {
			days = append(days, sl.Weekday)
		}
		if sl.Driver != nil {
			drivers[sl.Driver.ID] = FirstName(sl.Driver.Name)
		}
	}
	slices.Sort(days)
	c.Days = dayList(days)
	switch len(drivers) {
	case 0:
		c.PaidTo = "your driver"
	case 1:
		for _, n := range drivers {
			c.PaidTo = n
		}
		for _, sl := range v.Slots {
			if sl.Driver != nil {
				c.Driver = sl.Driver
				break
			}
		}
	default:
		c.PaidTo = "your drivers"
	}
	c.FareLine = "Per ride, paid to " + c.PaidTo
	c.CanEnd = ending.CanEnd(v.Status) && v.EndsOn == nil
	c.CanKeep = v.Status != "ended" && v.EndsOn != nil
	if v.LastRide != nil && v.Status != "ended" {
		d, _ := scheduling.ParseDate(v.LastRide.Date)
		c.LastLine = fmt.Sprintf("Your last ride is %s %s, %s.", d.Format("Mon"), d.Format("2 Jan"), v.LastRide.LocalPickupTime)
	}
	c.Chip = v.StatusLabel
	if v.Status == "ended" {
		c.IsPast = true
		if v.EndedAt != nil {
			c.Chip = "Ended " + scheduling.DateOf(*v.EndedAt, istZone).Format("2 Jan")
		}
		c.EndedLine = c.Chip
	}
	return c, nil
}

// AccountFor is account.get: name, phone, the series (newest first; ended
// ones under past for 30 days), the usual payment and this month's counts.
func (s *Service) AccountFor(ctx context.Context, riderID uuid.UUID) (Account, error) {
	now := s.Clock.Now()
	out := Account{ID: riderID, Series: []SeriesCard{}, Past: []SeriesCard{}}
	err := s.DB.QueryRow(ctx, `select coalesce(r.name, ''), u.phone, coalesce(r.usual_payment, 'upi')
		from users u left join riders r on r.user_id = u.id where u.id = $1`, riderID).Scan(&out.Name, &out.Phone, &out.UsualPayment)
	if noRows(err) {
		return out, errNotFound("rider")
	}
	if err != nil {
		return out, err
	}
	rows, err := s.DB.Query(ctx, `select id, status, ended_at, usual_payment from series where rider_id = $1
		order by requested_at desc, created_at desc, id`, riderID)
	if err != nil {
		return out, err
	}
	type brief struct {
		id      uuid.UUID
		status  string
		endedAt *time.Time
		pay     string
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (brief, error) {
		var b brief
		err := r.Scan(&b.id, &b.status, &b.endedAt, &b.pay)
		return b, err
	})
	if err != nil {
		return out, err
	}
	usualSet := false
	for _, b := range list {
		if b.status == "ended" {
			if !ending.ShowAsPast(b.endedAt, now) {
				continue
			}
			c, err := s.seriesCard(ctx, s.DB, b.id, now)
			if err != nil {
				return out, err
			}
			out.Past = append(out.Past, c)
			continue
		}
		c, err := s.seriesCard(ctx, s.DB, b.id, now)
		if err != nil {
			return out, err
		}
		out.Series = append(out.Series, c)
		if !usualSet {
			// The newest live series' method is the one shown.
			out.UsualPayment, usualSet = b.pay, true
		}
	}
	out.HasSeries = len(out.Series) > 0
	h, err := s.history(ctx, riderID, s.monthOf(now), now)
	if err != nil {
		return out, err
	}
	out.ThisMonth = h.Summary
	out.MonthRides, out.MonthNotMarked = h.Summary.Rides, h.Summary.NotMarked
	return out, nil
}

func (s *Service) monthOf(now time.Time) time.Time {
	t := s.today(now)
	return time.Date(t.Year(), t.Month(), 1, 0, 0, 0, 0, time.UTC)
}

// HistoryRide is one row of ride history.
type HistoryRide struct {
	ID              uuid.UUID   `json:"id"`
	SeriesID        *uuid.UUID  `json:"series_id"`
	Kind            string      `json:"kind"`
	Date            string      `json:"date"`
	LocalDate       string      `json:"local_date"`
	Day             string      `json:"day"`
	PickupAt        time.Time   `json:"pickup_at"`
	LocalPickupTime string      `json:"local_pickup_time"`
	Direction       string      `json:"direction"`
	From            string      `json:"from"`
	To              string      `json:"to"`
	Route           string      `json:"route"`
	Driver          *DriverView `json:"driver"`
	DriverName      *string     `json:"driver_name"`
	Status          string      `json:"status"`
	// completed, skipped, missed (rider no-show), no_driver (failed).
	Outcome      string     `json:"outcome"`
	OutcomeLabel string     `json:"outcome_label"`
	Fare         int        `json:"fare"`
	PaidMark     *string    `json:"paid_mark"`
	RiderPaid    *string    `json:"rider_paid_mark"`
	PaidLabel    string     `json:"paid_label"`
	PaidAt       *time.Time `json:"paid_at"`
	CanMarkPaid  bool       `json:"can_mark_paid"`
	MarkUntil    *time.Time `json:"mark_until"`
}

// History is rides.history.
type History struct {
	Month   string        `json:"month"`
	Months  []string      `json:"months"`
	Summary MonthCounts   `json:"summary"`
	Rides   []HistoryRide `json:"rides"`
}

// historyOutcome is a ride's outcome on history, or "" when it has none
// yet (booked, on the way, cancelled).
func historyOutcome(status string) (string, string) {
	switch status {
	case lifecycle.Completed:
		return "completed", "Completed"
	case lifecycle.Skipped:
		return "skipped", "Skipped"
	case lifecycle.RiderNoShow:
		return "missed", "Missed"
	case lifecycle.Failed:
		return "no_driver", "No driver"
	}
	return "", ""
}

// RideHistory is rides.history: the rider's rides of [month] (YYYY-MM;
// empty for this month) that have an outcome, newest first, with fare and
// paid mark. 422 bad_month more than 6 months back (or ahead).
func (s *Service) RideHistory(ctx context.Context, riderID uuid.UUID, month string) (History, error) {
	now := s.Clock.Now()
	m := s.monthOf(now)
	if month = strings.TrimSpace(month); month != "" {
		t, err := time.Parse("2006-01", month)
		if err != nil {
			return History{}, errf(422, "bad_month", "Month is YYYY-MM.")
		}
		m = t
	}
	if !ending.MonthAllowed(m, s.today(now)) {
		return History{}, errf(422, "bad_month", "History goes back to this month and the 5 before.")
	}
	return s.history(ctx, riderID, m, now)
}

func (s *Service) history(ctx context.Context, riderID uuid.UUID, month, now time.Time) (History, error) {
	out := History{Month: month.Format("2006-01"), Rides: []HistoryRide{}, Months: []string{}}
	this := s.monthOf(now)
	for i := 0; i < ending.HistoryMonths; i++ {
		out.Months = append(out.Months, this.AddDate(0, -i, 0).Format("2006-01"))
	}
	last := month.AddDate(0, 1, -1)
	rows, err := s.DB.Query(ctx, "select "+rideCols+` from rides where rider_id = $1 and local_date between $2 and $3
		and status in ('completed', 'skipped', 'rider_no_show', 'failed') and pickup_at <= $4
		order by pickup_at desc, id`, riderID, month, last, now)
	if err != nil {
		return out, err
	}
	rides, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (rideRow, error) { return scanRide(r) })
	if err != nil {
		return out, err
	}
	drivers := map[uuid.UUID]*DriverView{}
	for _, r := range rides {
		c, err := s.rideContext(ctx, s.DB, r)
		if err != nil {
			return out, err
		}
		outcome, olabel := historyOutcome(r.Status)
		h := HistoryRide{ID: r.ID, SeriesID: r.SeriesID, Kind: r.Kind, Date: scheduling.FormatDate(r.LocalDate),
			LocalDate: scheduling.FormatDate(r.LocalDate), Day: r.LocalDate.Format("Mon"), PickupAt: r.PickupAt,
			LocalPickupTime: s.localClock(r.PickupAt, c.Series.TimeZone), Direction: c.Direction,
			From: label(c.From.Label, "Pickup"), To: label(c.To.Label, "Drop-off"), Status: r.Status, Outcome: outcome,
			OutcomeLabel: olabel, Fare: r.Fare, PaidMark: r.RiderPaidMark, RiderPaid: r.RiderPaidMark, PaidAt: r.RiderPaidAt}
		h.Route = h.From + " → " + h.To
		driverID := r.DriverID
		if driverID == nil && r.Status != lifecycle.Failed {
			driverID = r.PreviousDriverID
		}
		if driverID != nil {
			d, ok := drivers[*driverID]
			if !ok {
				d = &DriverView{}
				if err := s.DB.QueryRow(ctx, `select user_id, name, vehicle_type, vehicle_number, vehicle_desc, rating::float8 from drivers where user_id = $1`,
					*driverID).Scan(&d.ID, &d.Name, &d.VehicleType, &d.VehicleNumber, &d.VehicleDesc, &d.Rating); err != nil {
					d = nil
				}
				drivers[*driverID] = d
			}
			if d != nil {
				h.Driver, h.DriverName = d, ptr(d.Name)
			}
		}
		if r.Status == lifecycle.Completed {
			out.Summary.Completed++
			h.CanMarkPaid = ending.PaidMarkOpen(r.CompletedAt, r.PickupAt, now)
			at := r.PickupAt
			if r.CompletedAt != nil {
				at = *r.CompletedAt
			}
			h.MarkUntil = ptr(at.Add(ending.PaidMarkWindow))
			if r.RiderPaidMark != nil {
				out.Summary.MarkedPaid++
				out.Summary.PaidAmount += r.Fare
			} else {
				out.Summary.NotMarked++
				out.Summary.NotMarkedAmount += r.Fare
			}
		}
		switch deref(r.RiderPaidMark) {
		case "upi":
			h.PaidLabel = "UPI"
		case "cash":
			h.PaidLabel = "Cash"
		default:
			if r.Status == lifecycle.Completed {
				h.PaidLabel = "Not marked"
			}
		}
		out.Rides = append(out.Rides, h)
	}
	out.Summary.Month = out.Month
	out.Summary.Rides = len(out.Rides)
	out.Summary.Line = fmt.Sprintf("%d rides · ₹%d marked paid · %d not marked", out.Summary.Rides, out.Summary.PaidAmount, out.Summary.NotMarked)
	return out, nil
}
