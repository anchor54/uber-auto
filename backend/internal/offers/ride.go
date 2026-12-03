package offers

// The daily ride (R2 + D3): the ride row, how riders and drivers see it,
// and the shared helpers of the ride endpoints and the sweeper's ride tasks.

import (
	"context"
	"math"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/onetime"
	"commute-backend/internal/scheduling"
)

type rideRow struct {
	ID               uuid.UUID
	SeriesID         *uuid.UUID
	SlotID           *uuid.UUID
	RiderID          uuid.UUID
	DriverID         *uuid.UUID
	PreviousDriverID *uuid.UUID
	LocalDate        time.Time
	PickupAt         time.Time
	DropAt           time.Time
	BusyUntil        time.Time
	Status           string
	ReminderSentAt   *time.Time
	OnTheWayAt       *time.Time
	ArrivedAt        *time.Time
	PickedUpAt       *time.Time
	CompletedAt      *time.Time
	NoShowAt         *time.Time
	FailedAt         *time.Time
	Pin              *string
	LateNoticeAt     *time.Time
	GiveUpReason     *string
	FailReason       *string
	CloseReason      *string
	DriverPaidMark   *string
	DriverPaidAt     *time.Time
	RiderPaidMark    *string
	RiderPaidAt      *time.Time
	RiderStars       *int
	RiderTags        []string
	RiderNote        *string
	RatedAt          *time.Time
	DriverFlags      []string
	FlaggedAt        *time.Time
	Fare             int
	Version          int
	SkipReason       *string
	RiderChanged     bool
	// R4: driven by someone other than the slot's driver; why it needs (or
	// needed) a driver.
	IsCover           bool
	NeedsDriverReason *string
	// R6: 'series' or 'one_time'. A one-time ride carries its own route,
	// type and trip (series rides leave these null and read their series).
	Kind         string
	City         *string
	PickupLat    *float64
	PickupLng    *float64
	PickupLabel  *string
	DropLat      *float64
	DropLng      *float64
	DropLabel    *string
	VehicleType  *string
	DistanceKm   *float64
	TripMinutes  *int
	UsualPayment *string
	BookedFor    *string
	CancelReason *string
	CancelledAt  *time.Time
	CancelledBy  *string
	RetryOf      *uuid.UUID
	CreatedAt    time.Time
}

// oneTime is a one-time ride (R6).
func (r rideRow) oneTime() bool { return r.Kind == "one_time" }

// bookedNow is a one-time ride booked for now (30-second rounds, assigned
// straight to on_the_way).
func (r rideRow) bookedNow() bool { return r.oneTime() && r.BookedFor != nil && *r.BookedFor == "now" }

const rideCols = `id, series_id, slot_id, rider_id, driver_id, previous_driver_id, local_date, pickup_at, drop_at, busy_until,
	status, reminder_sent_at, on_the_way_at, arrived_at, picked_up_at, completed_at, no_show_at, failed_at, pin,
	late_notice_at, give_up_reason, fail_reason, close_reason, driver_paid_mark, driver_paid_at, rider_paid_mark,
	rider_paid_at, rider_stars, rider_tags, rider_note, rated_at, driver_flags, flagged_at, fare_snapshot, version,
	skip_reason, rider_changed, is_cover, needs_driver_reason, kind, city, pickup_lat, pickup_lng, pickup_label,
	drop_lat, drop_lng, drop_label, vehicle_type, distance_km::float8, trip_minutes, usual_payment, booked_for,
	cancel_reason, cancelled_at, cancelled_by, retry_of, created_at`

func scanRide(row pgx.Row) (rideRow, error) {
	var r rideRow
	err := row.Scan(&r.ID, &r.SeriesID, &r.SlotID, &r.RiderID, &r.DriverID, &r.PreviousDriverID, &r.LocalDate, &r.PickupAt,
		&r.DropAt, &r.BusyUntil, &r.Status, &r.ReminderSentAt, &r.OnTheWayAt, &r.ArrivedAt, &r.PickedUpAt, &r.CompletedAt,
		&r.NoShowAt, &r.FailedAt, &r.Pin, &r.LateNoticeAt, &r.GiveUpReason, &r.FailReason, &r.CloseReason,
		&r.DriverPaidMark, &r.DriverPaidAt, &r.RiderPaidMark, &r.RiderPaidAt, &r.RiderStars, &r.RiderTags, &r.RiderNote,
		&r.RatedAt, &r.DriverFlags, &r.FlaggedAt, &r.Fare, &r.Version, &r.SkipReason, &r.RiderChanged, &r.IsCover, &r.NeedsDriverReason,
		&r.Kind, &r.City, &r.PickupLat, &r.PickupLng, &r.PickupLabel, &r.DropLat, &r.DropLng, &r.DropLabel, &r.VehicleType,
		&r.DistanceKm, &r.TripMinutes, &r.UsualPayment, &r.BookedFor, &r.CancelReason, &r.CancelledAt, &r.CancelledBy,
		&r.RetryOf, &r.CreatedAt)
	return r, err
}

func readRide(ctx context.Context, q querier, id uuid.UUID) (rideRow, error) {
	return scanRide(q.QueryRow(ctx, "select "+rideCols+" from rides where id = $1", id))
}

func lockRide(ctx context.Context, q querier, id uuid.UUID) (rideRow, error) {
	return scanRide(q.QueryRow(ctx, "select "+rideCols+" from rides where id = $1 for update", id))
}

// rideCtx is what a ride's messages and views need besides the ride: its
// series, direction, rider and driver names.
type rideCtx struct {
	Series     seriesRow
	Direction  string
	From, To   Place
	RiderName  string
	RiderPhone string
	Driver     *driverInfo
	// The driver who had the ride before it needed a driver.
	PreviousName string
}

type driverInfo struct {
	ID            uuid.UUID
	Name          string
	Phone         string
	VehicleType   string
	VehicleNumber string
	VehicleDesc   string
	Rating        float64
	UpiID         *string
}

func readDriverInfo(ctx context.Context, q querier, id uuid.UUID) (*driverInfo, error) {
	d := &driverInfo{}
	err := q.QueryRow(ctx, `select d.user_id, d.name, u.phone, d.vehicle_type, d.vehicle_number, d.vehicle_desc, d.rating::float8, d.upi_id
		from drivers d join users u on u.id = d.user_id where d.user_id = $1`, id).
		Scan(&d.ID, &d.Name, &d.Phone, &d.VehicleType, &d.VehicleNumber, &d.VehicleDesc, &d.Rating, &d.UpiID)
	return d, err
}

func (s *Service) rideContext(ctx context.Context, q querier, r rideRow) (rideCtx, error) {
	var c rideCtx
	if r.SeriesID != nil {
		se, err := readSeries(ctx, q, *r.SeriesID)
		if err != nil {
			return c, err
		}
		c.Series = se
	}
	if r.oneTime() {
		// No series: the ride's own route stands in for one.
		c.Series = seriesRow{RiderID: r.RiderID, Status: "active", City: deref(r.City), VehicleType: deref(r.VehicleType),
			Preferences: []string{}, TimeZone: s.cfg().TimeZone, StartDate: r.LocalDate, SuggestedFare: r.Fare,
			UsualPayment: label(deref(r.UsualPayment), "upi"), Attempt: 1, Version: 1,
			Pickup: Place{Lat: derefF(r.PickupLat), Lng: derefF(r.PickupLng), Label: deref(r.PickupLabel)},
			Drop:   Place{Lat: derefF(r.DropLat), Lng: derefF(r.DropLng), Label: deref(r.DropLabel)}}
		if r.DistanceKm != nil {
			c.Series.DistanceKm = *r.DistanceKm
		}
		if r.TripMinutes != nil {
			c.Series.TravelMinutes = *r.TripMinutes
		}
	}
	c.Direction = "outbound"
	if r.SlotID != nil {
		if err := q.QueryRow(ctx, "select direction from series_slots where id = $1", *r.SlotID).Scan(&c.Direction); err != nil && !noRows(err) {
			return c, err
		}
	}
	c.From, c.To = c.Series.Pickup, c.Series.Drop
	if c.Direction == "return" {
		c.From, c.To = c.To, c.From
	}
	if err := q.QueryRow(ctx, "select coalesce(rd.name, ''), u.phone from users u left join riders rd on rd.user_id = u.id where u.id = $1",
		r.RiderID).Scan(&c.RiderName, &c.RiderPhone); err != nil && !noRows(err) {
		return c, err
	}
	if r.DriverID != nil {
		d, err := readDriverInfo(ctx, q, *r.DriverID)
		if err != nil {
			return c, err
		}
		c.Driver = d
	}
	if r.PreviousDriverID != nil && (r.Status == lifecycle.NeedsDriver || r.Status == lifecycle.Failed) {
		if err := q.QueryRow(ctx, "select name from drivers where user_id = $1", *r.PreviousDriverID).Scan(&c.PreviousName); err != nil && !noRows(err) {
			return c, err
		}
	}
	return c, nil
}

func (c rideCtx) riderFirst() string { return label(FirstName(c.RiderName), "your rider") }

func (c rideCtx) driverFirst() string {
	if c.Driver == nil {
		return "Your driver"
	}
	return label(FirstName(c.Driver.Name), "Your driver")
}

// localClock is "08:30" in the ride's zone.
func (s *Service) localClock(t time.Time, tz string) string {
	l := t.In(s.loc(tz))
	return scheduling.FormatClock(l.Hour()*60 + l.Minute())
}

// ---------------------------------------------------------------- views

// RidePerson is the other side of a ride.
type RidePerson struct {
	ID        uuid.UUID `json:"id"`
	Name      string    `json:"name"`
	FirstName string    `json:"first_name"`
	Phone     string    `json:"phone"`
}

// RideDriver is the driver as the rider sees them.
type RideDriver struct {
	RidePerson
	VehicleType   string  `json:"vehicle_type"`
	VehicleNumber string  `json:"vehicle_number"`
	Plate         string  `json:"plate"`
	VehicleDesc   string  `json:"vehicle_desc"`
	Rating        float64 `json:"rating"`
	UpiID         *string `json:"upi_id"`
}

// RideView is a ride as either side sees it. The PIN is only in the
// rider's view, and only once the ride is on the way.
type RideView struct {
	ID              uuid.UUID   `json:"id"`
	SeriesID        *uuid.UUID  `json:"series_id"`
	SlotID          *uuid.UUID  `json:"slot_id"`
	LocalDate       string      `json:"local_date"`
	Weekday         int         `json:"weekday"`
	Day             string      `json:"day"`
	Direction       string      `json:"direction"`
	PickupAt        time.Time   `json:"pickup_at"`
	DropAt          time.Time   `json:"drop_at"`
	BusyUntil       time.Time   `json:"busy_until"`
	LocalPickupTime string      `json:"local_pickup_time"`
	LocalDropTime   string      `json:"local_drop_time"`
	TimeZone        string      `json:"time_zone"`
	Status          string      `json:"status"`
	StateLabel      string      `json:"state_label"`
	Fare            int         `json:"fare"`
	UsualPayment    string      `json:"usual_payment"`
	VehicleType     string      `json:"vehicle_type"`
	TravelMinutes   int         `json:"travel_minutes"`
	DistanceKm      float64     `json:"distance_km"`
	Pickup          Place       `json:"pickup"`
	Drop            Place       `json:"drop"`
	RiderID         uuid.UUID   `json:"rider_id"`
	Rider           *RidePerson `json:"rider"`
	DriverID        *uuid.UUID  `json:"driver_id"`
	Driver          *RideDriver `json:"driver"`
	Version         int         `json:"version"`
	SkipReason      *string     `json:"skip_reason"`
	RiderChanged    bool        `json:"rider_changed"`

	ReminderSentAt *time.Time `json:"reminder_sent_at"`
	OnTheWayAt     *time.Time `json:"on_the_way_at"`
	ArrivedAt      *time.Time `json:"arrived_at"`
	PickedUpAt     *time.Time `json:"picked_up_at"`
	CompletedAt    *time.Time `json:"completed_at"`
	NoShowAt       *time.Time `json:"no_show_at"`
	FailedAt       *time.Time `json:"failed_at"`
	LateNoticeAt   *time.Time `json:"late_notice_at"`
	RunningLate    bool       `json:"running_late"`

	OnMyWayOpensAt time.Time  `json:"on_my_way_opens_at"`
	SetsOffBy      time.Time  `json:"sets_off_by"`
	NoShowOpensAt  *time.Time `json:"no_show_opens_at"`

	Pin *string `json:"pin,omitempty"`

	GiveUpReason   *string  `json:"give_up_reason"`
	FailReason     *string  `json:"fail_reason"`
	CloseReason    *string  `json:"close_reason"`
	DriverPaidMark *string  `json:"driver_paid_mark"`
	RiderPaidMark  *string  `json:"rider_paid_mark"`
	PaymentStatus  string   `json:"payment_status"`
	RiderStars     *int     `json:"rider_stars"`
	RiderTags      []string `json:"rider_tags"`
	RiderNote      *string  `json:"rider_note"`
	DriverFlags    []string `json:"driver_flags"`
	// For a driver: false when the ride was handed to another driver.
	Mine *bool `json:"mine,omitempty"`

	// R4: a cover drives it (not the slot's driver); why it needs a driver
	// and the rider's R4.1 line; an offer (one-ride, or the slot's) is
	// running for it; the slot's regular driver and their next ride date.
	IsCover               bool        `json:"is_cover"`
	NeedsDriverReason     *string     `json:"needs_driver_reason"`
	ReasonLine            *string     `json:"reason_line"`
	Finding               bool        `json:"finding"`
	Offer                 *OfferBrief `json:"offer"`
	RegularDriver         *RidePerson `json:"regular_driver"`
	RegularDriverNextDate *string     `json:"regular_driver_next_date"`

	// R6: 'series' or 'one_time'; for one-time rides "now" or "later",
	// whether the rider can cancel now (and needs a reason: the driver has
	// arrived), the driver's minutes away, the cancel, the ride it retries,
	// and once complete the "make it weekly" prefill.
	Kind              string      `json:"kind"`
	BookedFor         *string     `json:"booked_for"`
	CabClass          *string     `json:"cab_class,omitempty"`
	CanCancel         bool        `json:"can_cancel"`
	CancelNeedsReason bool        `json:"cancel_needs_reason"`
	CancelUntil       *time.Time  `json:"cancel_until"`
	EtaMinutes        *int        `json:"eta_minutes"`
	RideType          string      `json:"ride_type"`
	CancelReason      *string     `json:"cancel_reason"`
	CancelledAt       *time.Time  `json:"cancelled_at"`
	CancelledBy       *string     `json:"cancelled_by"`
	RetryOf           *uuid.UUID  `json:"retry_of"`
	MakeWeekly        *MakeWeekly `json:"make_it_weekly"`
	// R4.3 / R6.3: "Book a one-time ride" / "Try again" shows (failed
	// rides, while one-time rides are on).
	BookOneTime bool `json:"book_one_time"`
}

// MakeWeekly prefills regular-ride setup from a completed one-time ride.
type MakeWeekly struct {
	Pickup          Place  `json:"pickup"`
	Drop            Place  `json:"drop"`
	RideType        string `json:"ride_type"`
	Weekday         int    `json:"weekday"`
	LocalPickupTime string `json:"local_pickup_time"`
}

// OfferBrief is the progress of the offer running for a ride.
type OfferBrief struct {
	ID        uuid.UUID `json:"id"`
	Kind      string    `json:"kind"`
	Round     int       `json:"round"`
	Status    string    `json:"status"`
	ExpiresAt time.Time `json:"expires_at"`
}

func (s *Service) rideView(ctx context.Context, q querier, r rideRow, forRider bool) (RideView, error) {
	c, err := s.rideContext(ctx, q, r)
	if err != nil {
		return RideView{}, err
	}
	v := s.buildRideView(r, c, forRider)
	return v, s.coverFields(ctx, q, r, c, &v)
}

// coverFields fills R4's fields that need the database: the running offer,
// the slot's regular driver and (for a cover) their next ride.
func (s *Service) coverFields(ctx context.Context, q querier, r rideRow, c rideCtx, v *RideView) error {
	if r.Status == lifecycle.NeedsDriver {
		var o OfferBrief
		err := q.QueryRow(ctx, `select id, kind, round, status, expires_at from offers
			where status in ('open', 'closing') and ((kind = 'ride' and ride_id = $1) or (kind = 'slot' and slot_id = $2))
			order by opened_at desc limit 1`, r.ID, r.SlotID).Scan(&o.ID, &o.Kind, &o.Round, &o.Status, &o.ExpiresAt)
		if err == nil {
			v.Finding, v.Offer = true, &o
		} else if !noRows(err) {
			return err
		}
	}
	sl, err := slotOf(ctx, q, r)
	if err != nil || sl == nil || sl.DriverID == nil {
		return err
	}
	reg, err := readDriverInfo(ctx, q, *sl.DriverID)
	if err != nil {
		return err
	}
	v.RegularDriver = &RidePerson{ID: reg.ID, Name: reg.Name, FirstName: FirstName(reg.Name), Phone: reg.Phone}
	if !r.IsCover && (r.DriverID == nil || *r.DriverID == reg.ID) {
		if r.Status != lifecycle.NeedsDriver && r.Status != lifecycle.Failed {
			return nil
		}
	}
	var next time.Time
	err = q.QueryRow(ctx, `select local_date from rides where series_id = $1 and driver_id = $2 and local_date > $3
		and status in ('assigned', 'on_the_way') order by local_date limit 1`, r.SeriesID, reg.ID, r.LocalDate).Scan(&next)
	if err == nil {
		v.RegularDriverNextDate = ptr(scheduling.FormatDate(next))
	} else if !noRows(err) {
		return err
	}
	return nil
}

// reasonLine is R4.1's reason for a ride that needs (or failed to find) a
// driver.
func reasonLine(r rideRow, prev string) *string {
	if r.Status != lifecycle.NeedsDriver && r.Status != lifecycle.Failed {
		return nil
	}
	day := dayWord(r.LocalDate)
	switch deref(r.NeedsDriverReason) {
	case "leave":
		return ptr(prev + " is off on " + day)
	case "gave_up":
		return ptr(prev + " can't make this ride")
	case "no_on_my_way":
		return ptr(prev + " hasn't started yet")
	case "rider_change":
		return ptr("Your new time doesn't fit " + prev + "'s day")
	case "slot_released":
		return ptr(prev + " has stopped driving you on " + day + "s")
	case "day_off_change":
		return ptr(prev + "'s day off is now " + day)
	case "no_slot_driver":
		return ptr("No regular driver on " + day + "s yet")
	case ReasonDriverPaused:
		// D5: the reason isn't shared with riders.
		return ptr(prev + " isn't available")
	}
	return nil
}

func (s *Service) buildRideView(r rideRow, c rideCtx, forRider bool) RideView {
	tz := c.Series.TimeZone
	v := RideView{
		ID: r.ID, SeriesID: r.SeriesID, SlotID: r.SlotID, LocalDate: scheduling.FormatDate(r.LocalDate),
		Weekday: scheduling.ISOWeekday(r.LocalDate), Day: scheduling.WeekdayName(scheduling.ISOWeekday(r.LocalDate)),
		Direction: c.Direction, PickupAt: r.PickupAt, DropAt: r.DropAt, BusyUntil: r.BusyUntil,
		LocalPickupTime: s.localClock(r.PickupAt, tz), LocalDropTime: s.localClock(r.DropAt, tz), TimeZone: label(tz, s.cfg().TimeZone),
		Status: r.Status, Fare: r.Fare, UsualPayment: label(c.Series.UsualPayment, "upi"), VehicleType: c.Series.VehicleType,
		TravelMinutes: c.Series.TravelMinutes, DistanceKm: c.Series.DistanceKm, Pickup: c.From, Drop: c.To,
		RiderID: r.RiderID, DriverID: r.DriverID, Version: r.Version, SkipReason: r.SkipReason, RiderChanged: r.RiderChanged,
		ReminderSentAt: r.ReminderSentAt, OnTheWayAt: r.OnTheWayAt, ArrivedAt: r.ArrivedAt, PickedUpAt: r.PickedUpAt,
		CompletedAt: r.CompletedAt, NoShowAt: r.NoShowAt, FailedAt: r.FailedAt, LateNoticeAt: r.LateNoticeAt,
		RunningLate:    r.LateNoticeAt != nil,
		OnMyWayOpensAt: lifecycle.OnMyWayOpensAt(r.PickupAt), SetsOffBy: lifecycle.CheckAt(r.PickupAt),
		GiveUpReason: r.GiveUpReason, FailReason: r.FailReason, CloseReason: r.CloseReason,
		DriverPaidMark: r.DriverPaidMark, RiderPaidMark: r.RiderPaidMark,
		PaymentStatus: lifecycle.PaymentStatus(deref(r.RiderPaidMark), deref(r.DriverPaidMark)),
		RiderStars:    r.RiderStars, RiderTags: nonNil(r.RiderTags), RiderNote: r.RiderNote, DriverFlags: nonNil(r.DriverFlags),
	}
	if r.Status == lifecycle.OnTheWay && r.PickedUpAt == nil {
		v.NoShowOpensAt = ptr(lifecycle.NoShowOpensAt(r.PickupAt, r.ArrivedAt))
	}
	v.Rider = &RidePerson{ID: r.RiderID, Name: c.RiderName, FirstName: FirstName(c.RiderName), Phone: c.RiderPhone}
	if c.Driver != nil {
		d := c.Driver
		v.Driver = &RideDriver{RidePerson: RidePerson{ID: d.ID, Name: d.Name, FirstName: FirstName(d.Name), Phone: d.Phone},
			VehicleType: d.VehicleType, VehicleNumber: d.VehicleNumber, Plate: d.VehicleNumber, VehicleDesc: d.VehicleDesc,
			Rating: d.Rating, UpiID: d.UpiID}
	}
	if forRider && r.Status == lifecycle.OnTheWay {
		v.Pin = r.Pin // null while there is no PIN step (HLD)
	}
	v.StateLabel = stateLabel(r, c)
	v.IsCover, v.NeedsDriverReason = r.IsCover, r.NeedsDriverReason
	prev := "Your driver"
	if c.PreviousName != "" {
		prev = FirstName(c.PreviousName)
	}
	v.ReasonLine = reasonLine(r, prev)
	v.RideType = v.VehicleType
	v.Kind, v.BookedFor, v.CancelReason, v.CancelledAt, v.CancelledBy, v.RetryOf = r.Kind, r.BookedFor, r.CancelReason, r.CancelledAt, r.CancelledBy, r.RetryOf
	v.BookOneTime = r.Status == lifecycle.Failed && s.OneTimeEnabled()
	if r.oneTime() {
		s.oneTimeViewFields(r, c, &v)
	}
	return v
}

func (s *Service) oneTimeViewFields(r rideRow, c rideCtx, v *RideView) {
	now := s.Clock.Now()
	if cl, ok := strings.CutPrefix(v.VehicleType, "cab_"); ok {
		v.CabClass = &cl
	}
	switch onetime.CancelCheck(deref(r.BookedFor), r.Status, r.PickupAt, now, r.ArrivedAt != nil, r.PickedUpAt != nil, "") {
	case onetime.CancelFree:
		v.CanCancel = true
	case onetime.CancelNeedsReason:
		v.CanCancel, v.CancelNeedsReason = true, true
	}
	if deref(r.BookedFor) == onetime.Later && (r.Status == lifecycle.NeedsDriver || r.Status == lifecycle.Assigned) {
		v.CancelUntil = ptr(r.PickupAt.Add(-onetime.CancelCutoff))
	}
	if r.Status == lifecycle.OnTheWay && r.ArrivedAt == nil {
		m := int(math.Ceil(r.PickupAt.Sub(now).Minutes()))
		v.EtaMinutes = ptr(max(m, 0))
	}
	switch r.Status {
	case lifecycle.NeedsDriver:
		v.StateLabel = "Finding a driver"
	case lifecycle.Assigned:
		v.StateLabel = c.driverFirst() + " will pick you up"
	}
	if r.Status == lifecycle.Completed {
		l := r.PickupAt.In(s.loc(c.Series.TimeZone))
		v.MakeWeekly = &MakeWeekly{Pickup: c.From, Drop: c.To, RideType: c.Series.VehicleType,
			Weekday: scheduling.ISOWeekday(r.LocalDate), LocalPickupTime: scheduling.FormatClock(l.Hour()*60 + l.Minute())}
	}
}

// stateLabel is the R2.1 chip.
func stateLabel(r rideRow, c rideCtx) string {
	d := c.driverFirst()
	switch r.Status {
	case lifecycle.Assigned:
		return "Driver confirmed"
	case lifecycle.OnTheWay:
		switch {
		case r.PickedUpAt != nil:
			return "In the ride"
		case r.ArrivedAt != nil:
			return d + " has arrived"
		}
		return d + " is on the way"
	case lifecycle.NeedsDriver:
		return "Finding another driver"
	case lifecycle.Failed:
		return "No driver found"
	case lifecycle.Skipped:
		return "Skipped"
	case lifecycle.Completed:
		return "Completed"
	case lifecycle.RiderNoShow:
		return "Missed"
	case lifecycle.Cancelled:
		return "Cancelled"
	}
	return r.Status
}

func derefF(f *float64) float64 {
	if f == nil {
		return 0
	}
	return *f
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}

func nonNil(s []string) []string {
	if s == nil {
		return []string{}
	}
	return s
}

// rideError is a 4xx carrying the ride as it is now.
func (s *Service) rideError(ctx context.Context, status int, code, msg string, rideID uuid.UUID, forRider bool) error {
	e := &Error{Status: status, Code: code, Message: msg}
	if r, err := readRide(ctx, s.DB, rideID); err == nil {
		if v, err := s.rideView(ctx, s.DB, r, forRider); err == nil {
			e.State = v
		}
	}
	return e
}

// rideEvent writes a ride's events row with its old and new status.
func rideEvent(ctx context.Context, q querier, now time.Time, actor *uuid.UUID, r rideRow, typ, newStatus string, extra map[string]any) error {
	data := map[string]any{"old_status": r.Status, "new_status": newStatus}
	if r.SeriesID != nil {
		data["series_id"] = *r.SeriesID
	}
	for k, v := range extra {
		data[k] = v
	}
	return event(ctx, q, now, actor, "ride", r.ID, typ, data)
}

// dayWord is "Wednesday" for the ride's local date.
func dayWord(date time.Time) string { return date.Weekday().String() }

// pushAdmins sends a message to every admin.
func (s *Service) pushAdmins(ctx context.Context, tx pgx.Tx, now time.Time, kind, title, body string, data map[string]string) error {
	rows, err := tx.Query(ctx, "select user_id from admins order by user_id")
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := s.push(ctx, tx, now, id, kind, title, body, data); err != nil {
			return err
		}
	}
	return nil
}

func rideData(r rideRow) map[string]string {
	d := map[string]string{"ride_id": r.ID.String()}
	if r.SeriesID != nil {
		d["series_id"] = r.SeriesID.String()
	}
	return d
}

func joinIDs(ids []uuid.UUID) string {
	parts := make([]string, len(ids))
	for i, id := range ids {
		parts[i] = id.String()
	}
	return strings.Join(parts, ",")
}
