package drivers

// D5.1 Earnings (earnings.month): this month's fares as the driver marked
// them, commission ₹0, the unpaid rides and each regular rider with fare.

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"commute-backend/internal/scheduling"
)

// Payment marks (rides.driver_paid_mark).
const (
	MarkUPI     = "upi"
	MarkCash    = "cash"
	MarkNotPaid = "not_paid"
)

// EarningsRide is one completed ride for the totals.
type EarningsRide struct {
	Fare int
	Mark string // "" when unmarked
}

// Totals are earnings by payment mark.
type Totals struct {
	UPI, Cash, NotPaid                int
	UPICount, CashCount, NotPaidCount int
}

// EarningsTotals adds up completed rides by the driver's mark; an unmarked
// ride counts as not paid.
func EarningsTotals(rides []EarningsRide) Totals {
	var t Totals
	for _, r := range rides {
		switch r.Mark {
		case MarkUPI:
			t.UPI += r.Fare
			t.UPICount++
		case MarkCash:
			t.Cash += r.Fare
			t.CashCount++
		default:
			t.NotPaid += r.Fare
			t.NotPaidCount++
		}
	}
	return t
}

// UnpaidRide is a completed ride not marked paid.
type UnpaidRide struct {
	ID              uuid.UUID `json:"id"`
	RideID          uuid.UUID `json:"ride_id"`
	LocalDate       string    `json:"local_date"`
	LocalPickupTime string    `json:"local_pickup_time"`
	RiderID         uuid.UUID `json:"rider_id"`
	RiderName       string    `json:"rider_name"`
	Fare            int       `json:"fare"`
	Mark            *string   `json:"driver_paid_mark"`
}

// RegularRider is one "Regular riders" row.
type RegularRider struct {
	RiderID  uuid.UUID `json:"rider_id"`
	Name     string    `json:"name"`
	Initials string    `json:"initials"`
	SeriesID uuid.UUID `json:"series_id"`
	Days     string    `json:"days"`
	Ways     string    `json:"ways"`
	Since    string    `json:"since"`
	Fare     int       `json:"fare"`
	// "Mon, Wed, Fri · one way · since Nov"
	Line string `json:"line"`
}

// Earnings is earnings.month's answer.
type Earnings struct {
	Month         string         `json:"month"`
	MonthName     string         `json:"month_name"`
	Total         int            `json:"total"`
	UPI           int            `json:"upi"`
	Cash          int            `json:"cash"`
	UPICount      int            `json:"upi_count"`
	CashCount     int            `json:"cash_count"`
	Commission    int            `json:"commission"`
	NotPaid       int            `json:"not_paid"`
	NotPaidCount  int            `json:"not_paid_count"`
	Rides         int            `json:"rides"`
	UnpaidRides   []UnpaidRide   `json:"unpaid_rides"`
	RegularRiders []RegularRider `json:"regular_riders"`
}

var shortDay = []string{"", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}

func initials(name string) string {
	var b strings.Builder
	for _, w := range strings.Fields(name) {
		b.WriteString(strings.ToUpper(w[:1]))
		if b.Len() >= 2 {
			break
		}
	}
	return b.String()
}

// EarningsMonth is earnings.month for "YYYY-MM" (default this month).
func (s *Service) EarningsMonth(ctx context.Context, id uuid.UUID, month string) (Earnings, error) {
	out := Earnings{UnpaidRides: []UnpaidRide{}, RegularRiders: []RegularRider{}}
	var m time.Time
	if strings.TrimSpace(month) == "" {
		m = MonthStart(s.today(s.now()))
	} else {
		t, err := time.Parse("2006-01", strings.TrimSpace(month))
		if err != nil {
			return out, errf(422, "bad_month", "month must be YYYY-MM")
		}
		m = date(t.Year(), t.Month(), 1)
	}
	if _, err := readDriver(ctx, s.DB, id, false); err != nil {
		if noRows(err) {
			return out, errf(404, "not_registered", "Sign up as a driver first.")
		}
		return out, err
	}
	out.Month, out.MonthName = m.Format("2006-01"), monthName(m)
	rows, err := s.DB.Query(ctx, `select r.id, r.local_date, r.pickup_at, r.rider_id, coalesce(rd.name, ''), r.fare_snapshot, r.driver_paid_mark
		from rides r left join riders rd on rd.user_id = r.rider_id
		where r.driver_id = $1 and r.status = 'completed' and r.local_date between $2 and $3
		order by r.pickup_at, r.id`, id, m, MonthEnd(m))
	if err != nil {
		return out, err
	}
	var list []EarningsRide
	for rows.Next() {
		var u UnpaidRide
		var d, pickup time.Time
		if err := rows.Scan(&u.ID, &d, &pickup, &u.RiderID, &u.RiderName, &u.Fare, &u.Mark); err != nil {
			rows.Close()
			return out, err
		}
		mark := ""
		if u.Mark != nil {
			mark = *u.Mark
		}
		list = append(list, EarningsRide{Fare: u.Fare, Mark: mark})
		if mark != MarkUPI && mark != MarkCash {
			u.RideID = u.ID
			u.LocalDate = scheduling.FormatDate(d)
			u.LocalPickupTime = pickup.In(s.location()).Format("15:04")
			out.UnpaidRides = append(out.UnpaidRides, u)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return out, err
	}
	t := EarningsTotals(list)
	out.UPI, out.Cash, out.NotPaid = t.UPI, t.Cash, t.NotPaid
	out.UPICount, out.CashCount, out.NotPaidCount = t.UPICount, t.CashCount, t.NotPaidCount
	out.Total, out.Rides = t.UPI+t.Cash, len(list)
	out.RegularRiders, err = regularRiders(ctx, s.DB, id)
	return out, err
}

func regularRiders(ctx context.Context, q querier, id uuid.UUID) ([]RegularRider, error) {
	out := []RegularRider{}
	rows, err := q.Query(ctx, `select se.id, se.rider_id, coalesce(rd.name, ''), se.suggested_fare, se.start_date, sl.weekday, sl.direction
		from series_slots sl join series se on se.id = sl.series_id left join riders rd on rd.user_id = se.rider_id
		where sl.driver_id = $1 and sl.active and se.status in ('active', 'paused')
		order by coalesce(rd.name, ''), se.id, sl.weekday`, id)
	if err != nil {
		return out, err
	}
	type acc struct {
		r    RegularRider
		days []int
		dirs map[string]bool
	}
	var order []uuid.UUID
	by := map[uuid.UUID]*acc{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var sid, rider uuid.UUID
			var name, dir string
			var fare, wd int
			var start time.Time
			if err := rows.Scan(&sid, &rider, &name, &fare, &start, &wd, &dir); err != nil {
				return err
			}
			a, ok := by[sid]
			if !ok {
				a = &acc{r: RegularRider{RiderID: rider, Name: name, Initials: initials(name), SeriesID: sid, Fare: fare,
					Since: start.Format("Jan")}, dirs: map[string]bool{}}
				by[sid] = a
				order = append(order, sid)
			}
			if !slices.Contains(a.days, wd) {
				a.days = append(a.days, wd)
			}
			a.dirs[dir] = true
		}
		return rows.Err()
	}()
	if err != nil {
		return out, err
	}
	for _, sid := range order {
		a := by[sid]
		names := make([]string, len(a.days))
		for i, d := range a.days {
			names[i] = shortDay[d]
		}
		a.r.Days = strings.Join(names, ", ")
		a.r.Ways = "one way"
		if len(a.dirs) > 1 {
			a.r.Ways = "both ways"
		}
		a.r.Line = fmt.Sprintf("%s · %s · since %s", a.r.Days, a.r.Ways, a.r.Since)
		out = append(out, a.r)
	}
	return out, nil
}
