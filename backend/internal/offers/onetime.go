package offers

// One-time rides (R6 + D6): a rider books a single ride now or for later
// (1 hour to 7 days ahead). The ride is a rides row with no series (kind
// 'one_time') carrying its own route; from then on it is an ordinary ride
// (On my way, arrived, start, end, payment, rating, the sweeper's tasks).
// Finding a driver reuses the one-ride offer: a now-ride gets 30-second
// rounds to opted-in drivers near the pickup (5, 8, 12 km) and is assigned
// straight to on_the_way; a later ride gets 5-minute rounds to every
// eligible driver, like a cover ride.

import (
	"context"
	"errors"
	"fmt"
	"math"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"commute-backend/internal/lifecycle"
	"commute-backend/internal/onetime"
	"commute-backend/internal/scheduling"
	"commute-backend/internal/travel"
)

// FlowOneTime is the ride_type_config flow for one-time rides.
const FlowOneTime = "one_time"

// OneTimeEnabled is the feature switch (Config.OneTimeOff turns it off).
func (s *Service) OneTimeEnabled() bool { return !s.Config.OneTimeOff }

func (s *Service) requireOneTime() error {
	if !s.OneTimeEnabled() {
		return errf(409, "one_time_off", "One-time rides aren't available right now.")
	}
	return nil
}

// OneTimeRequest is one_time.quote's and one_time.book's body.
type OneTimeRequest struct {
	Pickup *Place `json:"pickup"`
	Drop   *Place `json:"drop"`
	// The ride type ("auto", "cab_sedan", ...); vehicle_type is an alias.
	RideType    string `json:"ride_type"`
	VehicleType string `json:"vehicle_type"`
	// "now" (default) or "later" with pickup_at.
	When     string     `json:"when"`
	PickupAt *time.Time `json:"pickup_at"`
	// "upi" or "cash"; default the rider's usual payment.
	PaymentMethod string `json:"payment_method"`
	UsualPayment  string `json:"usual_payment"`
}

func (r OneTimeRequest) rideType() string {
	t := strings.ToLower(strings.TrimSpace(r.RideType))
	if t == "" {
		t = strings.ToLower(strings.TrimSpace(r.VehicleType))
	}
	return t
}

// checked is a validated request.
type checked struct {
	From, To  Place
	BookedFor string
	PickupAt  time.Time // now for a now-ride
	RoadKm    float64
}

func (s *Service) checkRequest(req OneTimeRequest, now time.Time) (checked, error) {
	var c checked
	if req.Pickup == nil || req.Drop == nil {
		return c, errf(400, "invalid_request", "pickup and drop are required")
	}
	for _, pl := range []*Place{req.Pickup, req.Drop} {
		if pl.Lat < -90 || pl.Lat > 90 || pl.Lng < -180 || pl.Lng > 180 || (pl.Lat == 0 && pl.Lng == 0) {
			return c, errf(400, "invalid_request", "pickup and drop need a valid lat and lng")
		}
	}
	c.From, c.To = *req.Pickup, *req.Drop
	if travel.HaversineKm(c.From.point(), c.To.point()) < 0.2 {
		return c, errf(400, "invalid_request", "Pickup and drop-off are the same place")
	}
	c.RoadKm = travel.RoadKm(c.From.point(), c.To.point())
	when := strings.ToLower(strings.TrimSpace(req.When))
	switch {
	case when == onetime.Now || (when == "" && req.PickupAt == nil):
		c.BookedFor, c.PickupAt = onetime.Now, now
	case when == onetime.Later || when == "":
		if req.PickupAt == nil {
			return c, errf(422, "bad_time", "Choose a date and time.")
		}
		if why := onetime.CheckLater(now, *req.PickupAt); why != "" {
			return c, errf(422, "bad_time", "%s", why)
		}
		c.BookedFor, c.PickupAt = onetime.Later, req.PickupAt.UTC()
	default:
		return c, errf(400, "invalid_request", "when is now or later")
	}
	return c, nil
}

type oneTimeType struct {
	rideType
	Description string
	Rule        travel.FareRule
}

func (s *Service) oneTimeTypes(ctx context.Context, q querier, only string) ([]oneTimeType, error) {
	rows, err := q.Query(ctx, `select c.ride_type, c.label, c.description, c.seats, c.speed_kmh::float8,
			f.base::float8, f.per_km::float8, f.minimum::float8
		from ride_type_config c join fare_rules f on f.ride_type = c.ride_type and f.city = $1
		where $2 = any (c.flows) and $1 = any (c.cities) and ($3 = '' or c.ride_type = $3)
		order by c.sort, c.ride_type`, s.cfg().City, FlowOneTime, only)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (oneTimeType, error) {
		var t oneTimeType
		err := r.Scan(&t.Type, &t.Label, &t.Description, &t.Seats, &t.SpeedKmh, &t.Rule.Base, &t.Rule.PerKm, &t.Rule.Minimum)
		return t, err
	})
}

// ---------------------------------------------------------------- recipients

// nowRecipient is a driver a now-ride round goes to.
type nowRecipient struct {
	DriverID uuid.UUID
	Name     string
	ToPickup int
	Km       float64
}

// nowRecipients is the round's recipients for a now-ride (worked out when the
// round opens): eligible for the type, switch on, a fresh location within
// [radiusKm] of the pickup, no ride on the way, not off today, and time to
// spare before their next ride. [skip] drivers are left out.
func (s *Service) nowRecipients(ctx context.Context, tx pgx.Tx, vehicleType, city string, from, to Place, tripMinutes int,
	radiusKm float64, skip map[uuid.UUID]bool, now time.Time) ([]nowRecipient, error) {
	today := s.today(now)
	rows, err := tx.Query(ctx, `select d.user_id, d.name, l.lat, l.lng, l.recorded_at,
			exists (select 1 from rides r where r.driver_id = d.user_id and r.status = 'on_the_way'),
			d.day_off is not distinct from $4
			  or exists (select 1 from driver_leave lv where lv.driver_id = d.user_id and lv.cancelled_at is null
			             and lv.from_date <= $1 and lv.to_date >= $1)
		from drivers d left join driver_locations l on l.driver_id = d.user_id
		where d.status = 'live' and d.subscription_until >= $1 and d.vehicle_type = $2 and d.city = $3 and d.one_time_on
		order by d.name, d.user_id`, today, vehicleType, city, scheduling.ISOWeekday(today))
	if err != nil {
		return nil, err
	}
	type cand struct {
		id       uuid.UUID
		name     string
		lat, lng *float64
		at       *time.Time
		onRide   bool
		off      bool
	}
	var cands []cand
	for rows.Next() {
		var c cand
		if err := rows.Scan(&c.id, &c.name, &c.lat, &c.lng, &c.at, &c.onRide, &c.off); err != nil {
			rows.Close()
			return nil, err
		}
		if !skip[c.id] {
			cands = append(cands, c)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	speed, err := s.speed(ctx, tx, vehicleType)
	if err != nil {
		return nil, err
	}
	ride := onetime.Ride{From: from.point(), To: to.point(), TripMinutes: tripMinutes}
	var out []nowRecipient
	for _, c := range cands {
		d := onetime.Driver{SwitchOn: true, OnARide: c.onRide, Off: c.off, Speed: speed}
		if c.lat != nil && c.at != nil {
			d.Location, d.LocationAt = &travel.Point{Lat: *c.lat, Lng: *c.lng}, *c.at
		}
		// The cheap checks first; the trips only for drivers that pass them.
		if _, why := onetime.Recipient(now, d, onetime.Ride{From: ride.From, To: ride.To}, radiusKm); why != "" && why != onetime.NotTimeToSpare {
			continue
		}
		if d.Trips, err = s.driverTrips(ctx, tx, c.id, uuid.Nil, now.Add(-24*time.Hour), now.Add(24*time.Hour)); err != nil {
			return nil, err
		}
		toPickup, why := onetime.Recipient(now, d, ride, radiusKm)
		if why != "" {
			continue
		}
		out = append(out, nowRecipient{DriverID: c.id, Name: c.name, ToPickup: toPickup,
			Km: travel.RoundKm(travel.HaversineKm(*d.Location, ride.From))})
	}
	return out, nil
}

// ---------------------------------------------------------------- quote

// OneTimeOption is one ride type on R6.2.
type OneTimeOption struct {
	RideType    string  `json:"ride_type"`
	Label       string  `json:"label"`
	Description string  `json:"description"`
	Seats       int     `json:"seats"`
	Fare        int     `json:"fare"`
	TripMinutes int     `json:"trip_minutes"`
	DistanceKm  float64 `json:"distance_km"`
	// Now: false when nobody is near ("None nearby"); later: always true.
	Available  bool `json:"available"`
	NoneNearby bool `json:"none_nearby"`
	// Now only: the nearest available driver's minutes and km to the pickup.
	MinAway   *int     `json:"min_away"`
	NearestKm *float64 `json:"nearest_km"`
	// "6 min away", "None nearby", or "" for later rides.
	AwayLine string `json:"away_line"`
}

// OneTimeQuote is one_time.quote's answer.
type OneTimeQuote struct {
	BookedFor   string          `json:"booked_for"`
	PickupAt    *time.Time      `json:"pickup_at"`
	Pickup      Place           `json:"pickup"`
	Drop        Place           `json:"drop"`
	DistanceKm  float64         `json:"distance_km"`
	TripMinutes int             `json:"trip_minutes"`
	RideTypes   []OneTimeOption `json:"ride_types"`
}

// Quote is one_time.quote: every one-time ride type with its fare and, for
// now, the nearest available driver.
func (s *Service) Quote(ctx context.Context, riderID uuid.UUID, req OneTimeRequest) (OneTimeQuote, error) {
	var q OneTimeQuote
	if err := s.requireOneTime(); err != nil {
		return q, err
	}
	now := s.Clock.Now()
	c, err := s.checkRequest(req, now)
	if err != nil {
		return q, err
	}
	q = OneTimeQuote{BookedFor: c.BookedFor, Pickup: c.From, Drop: c.To, DistanceKm: travel.RoundKm(c.RoadKm), RideTypes: []OneTimeOption{}}
	if c.BookedFor == onetime.Later {
		q.PickupAt = &c.PickupAt
	}
	err = pgx.BeginTxFunc(ctx, s.DB, pgx.TxOptions{AccessMode: pgx.ReadOnly}, func(tx pgx.Tx) error {
		types, err := s.oneTimeTypes(ctx, tx, "")
		if err != nil {
			return err
		}
		for _, t := range types {
			_, mins := onetime.Trip(c.From.point(), c.To.point(), t.SpeedKmh)
			o := OneTimeOption{RideType: t.Type, Label: t.Label, Description: t.Description, Seats: t.Seats,
				Fare: travel.Fare(t.Rule, c.RoadKm), TripMinutes: mins, DistanceKm: travel.RoundKm(c.RoadKm), Available: true}
			if t.Type == "auto" || q.TripMinutes == 0 {
				q.TripMinutes = mins
			}
			if c.BookedFor == onetime.Now {
				list, err := s.nowRecipients(ctx, tx, t.Type, s.cfg().City, c.From, c.To, mins, onetime.RadiusKm(1), nil, now)
				if err != nil {
					return err
				}
				o.Available, o.NoneNearby, o.AwayLine = len(list) > 0, len(list) == 0, "None nearby"
				if len(list) > 0 {
					best := list[0]
					for _, r := range list[1:] {
						if r.ToPickup < best.ToPickup {
							best = r
						}
					}
					o.MinAway, o.NearestKm = ptr(best.ToPickup), ptr(best.Km)
					o.AwayLine = fmt.Sprintf("%d min away", best.ToPickup)
				}
			}
			q.RideTypes = append(q.RideTypes, o)
		}
		return nil
	})
	return q, err
}

// ---------------------------------------------------------------- book

// Book is one_time.book: the ride (needs_driver) and its first round.
// 409 none_nearby (now, nobody to ask), 409 active_one_time_exists (one
// now-ride at a time), 422 bad_time, 422 bad_ride_type.
func (s *Service) Book(ctx context.Context, riderID uuid.UUID, req OneTimeRequest) (RideView, error) {
	if err := s.requireOneTime(); err != nil {
		return RideView{}, err
	}
	now := s.Clock.Now()
	c, err := s.checkRequest(req, now)
	if err != nil {
		return RideView{}, err
	}
	typ := req.rideType()
	if typ == "" {
		return RideView{}, errf(422, "bad_ride_type", "Choose a ride type.")
	}
	pay := strings.ToLower(strings.TrimSpace(req.PaymentMethod))
	if pay == "" {
		pay = strings.ToLower(strings.TrimSpace(req.UsualPayment))
	}
	if pay != "" && pay != "upi" && pay != "cash" {
		return RideView{}, errf(422, "bad_payment_method", "Pay by upi or cash.")
	}
	return s.book(ctx, riderID, typ, c, pay, nil, now)
}

func (s *Service) book(ctx context.Context, riderID uuid.UUID, typ string, c checked, pay string, retryOf *uuid.UUID, now time.Time) (RideView, error) {
	var v RideView
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		// One booking at a time per rider: serialise on the rider's row.
		var usual string
		err := tx.QueryRow(ctx, "select usual_payment from riders where user_id = $1 for update", riderID).Scan(&usual)
		if noRows(err) {
			return errf(403, "riders_only", "This needs a rider account.")
		}
		if err != nil {
			return err
		}
		if pay == "" {
			pay = usual
		}
		types, err := s.oneTimeTypes(ctx, tx, typ)
		if err != nil {
			return err
		}
		if len(types) == 0 {
			return errf(422, "bad_ride_type", "%q can't be booked as a one-time ride here.", typ)
		}
		t := types[0]
		if c.BookedFor == onetime.Now {
			var active *uuid.UUID
			err := tx.QueryRow(ctx, `select id from rides where rider_id = $1 and kind = 'one_time' and booked_for = 'now'
				and status in ('needs_driver', 'on_the_way') limit 1`, riderID).Scan(&active)
			if err != nil && !noRows(err) {
				return err
			}
			if active != nil {
				e := errf(409, "active_one_time_exists", "You already have a ride on its way or being searched for.")
				if r, err := readRide(ctx, tx, *active); err == nil {
					if rv, err := s.rideView(ctx, tx, r, true); err == nil {
						e.State = rv
					}
				}
				return e
			}
		}
		km, mins := onetime.Trip(c.From.point(), c.To.point(), t.SpeedKmh)
		fare := travel.Fare(t.Rule, km)
		var cabClass *string
		if cl, ok := strings.CutPrefix(t.Type, "cab_"); ok {
			cabClass = &cl
		}
		drop := c.PickupAt.Add(time.Duration(mins) * time.Minute)
		date := scheduling.DateOf(c.PickupAt, s.loc(""))
		var id uuid.UUID
		err = tx.QueryRow(ctx, `insert into rides (kind, rider_id, local_date, pickup_at, drop_at, busy_until, status, fare_snapshot,
				city, pickup_lat, pickup_lng, pickup_label, drop_lat, drop_lng, drop_label, vehicle_type, cab_class,
				distance_km, trip_minutes, usual_payment, booked_for, retry_of, created_at, updated_at)
			values ('one_time', $1, $2, $3, $4, $5, 'needs_driver', $6, $7, $8, $9, $10, $11, $12, $13, $14, $15,
				$16, $17, $18, $19, $20, $21, $21) returning id`,
			riderID, date, c.PickupAt, drop, drop.Add(onetime.Buffer), fare, s.cfg().City,
			c.From.Lat, c.From.Lng, c.From.Label, c.To.Lat, c.To.Lng, c.To.Label, t.Type, cabClass,
			travel.RoundKm(km), mins, pay, c.BookedFor, retryOf, now).Scan(&id)
		var pg *pgconn.PgError
		if errors.As(err, &pg) && pg.Code == "23505" {
			return errf(409, "active_one_time_exists", "You already have a ride on its way or being searched for.")
		}
		if err != nil {
			return err
		}
		r, err := readRide(ctx, tx, id)
		if err != nil {
			return err
		}
		if err := rideEvent(ctx, tx, now, &riderID, r, "ride.created", lifecycle.NeedsDriver, map[string]any{
			"kind": "one_time", "booked_for": c.BookedFor, "ride_type": t.Type, "fare": fare, "retry_of": retryOf}); err != nil {
			return err
		}
		rc, err := s.rideContext(ctx, tx, r)
		if err != nil {
			return err
		}
		opened, err := s.openOneTimeRound(ctx, tx, r, rc, 1, now, true)
		if err != nil {
			return err
		}
		if !opened {
			return errf(409, "none_nearby", "No %s available near you right now.", strings.ToLower(t.Label))
		}
		r, err = readRide(ctx, tx, id)
		if err != nil {
			return err
		}
		v, err = s.rideView(ctx, tx, r, true)
		return err
	})
	return v, err
}

// Booking is one_time.book's (and one_time.retry's) answer: the ride and
// its first round.
type Booking struct {
	Ride  RideView    `json:"ride"`
	Offer *OfferBrief `json:"offer"`
}

// AsBooking wraps a booked ride.
func AsBooking(v RideView) Booking { return Booking{Ride: v, Offer: v.Offer} }

// RetryOneTime is one_time.retry: a failed one-time ride's "Try again" makes a new
// ride and offer with the same details; the failed one stays as it is.
func (s *Service) RetryOneTime(ctx context.Context, riderID, rideID uuid.UUID) (RideView, error) {
	if err := s.requireOneTime(); err != nil {
		return RideView{}, err
	}
	now := s.Clock.Now()
	r, err := s.riderRide(ctx, s.DB, riderID, rideID, false)
	if err != nil {
		return RideView{}, err
	}
	if !r.oneTime() || r.Status != lifecycle.Failed {
		return RideView{}, s.rideError(ctx, 409, "not_failed", "Only a ride with no driver found can be tried again.", rideID, true)
	}
	c := checked{From: Place{Lat: derefF(r.PickupLat), Lng: derefF(r.PickupLng), Label: deref(r.PickupLabel)},
		To: Place{Lat: derefF(r.DropLat), Lng: derefF(r.DropLng), Label: deref(r.DropLabel)}, BookedFor: deref(r.BookedFor)}
	c.RoadKm = travel.RoadKm(c.From.point(), c.To.point())
	if c.BookedFor == onetime.Later {
		if why := onetime.CheckLater(now, r.PickupAt); why != "" {
			return RideView{}, errf(422, "bad_time", "%s", why)
		}
		c.PickupAt = r.PickupAt
	} else {
		c.PickupAt = now
	}
	return s.book(ctx, riderID, deref(r.VehicleType), c, deref(r.UsualPayment), &r.ID, now)
}

// ---------------------------------------------------------------- rounds

// openOneTimeRound opens round [round] of a one-time ride's offer (the ride
// locked or just made). A now-ride goes to nowRecipients within the round's
// radius for 30 seconds; a round with nobody in it moves on to the next
// radius. A later ride goes to every eligible driver free that date for 5
// minutes. With nobody left: at booking ([booking]) nothing is opened and
// false returned; otherwise the ride fails (no_driver).
func (s *Service) openOneTimeRound(ctx context.Context, tx pgx.Tx, r rideRow, c rideCtx, round int, now time.Time, booking bool) (bool, error) {
	if !r.bookedNow() {
		if booking {
			// A later ride's first round: the generic one-ride offer.
			n, err := s.openLaterRound(ctx, tx, r, c, round, now)
			return n > 0, err
		}
		_, err := s.openLaterRound(ctx, tx, r, c, round, now)
		return true, err
	}
	// Drivers who said "Not for me", clashed or withdrew in an earlier round.
	rows, err := tx.Query(ctx, `select distinct rr.driver_id from offer_recipients rr join offers o on o.id = rr.offer_id
		where o.ride_id = $1 and o.kind = 'ride' and (rr.dismissed_at is not null or rr.result in ('clashed', 'withdrew', 'ineligible'))`, r.ID)
	if err != nil {
		return false, err
	}
	ex, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return false, err
	}
	skip := map[uuid.UUID]bool{}
	for _, id := range ex {
		skip[id] = true
	}
	trip := 0
	if r.TripMinutes != nil {
		trip = *r.TripMinutes
	}
	maxRounds := s.cfg().MaxRounds
	for ; round <= maxRounds; round++ {
		radius := onetime.RadiusKm(round)
		list, err := s.nowRecipients(ctx, tx, c.Series.VehicleType, c.Series.City, c.From, c.To, trip, radius, skip, now)
		if err != nil {
			return false, err
		}
		if len(list) == 0 {
			if booking {
				return false, nil
			}
			continue
		}
		return true, s.insertNowRound(ctx, tx, r, round, radius, list, now)
	}
	return false, s.failRide(ctx, tx, r, c, "no_driver", now)
}

func (s *Service) insertNowRound(ctx context.Context, tx pgx.Tx, r rideRow, round int, radius float64, list []nowRecipient, now time.Time) error {
	window := s.cfg().NowWindow
	expires := now.Add(window)
	var offerID uuid.UUID
	if err := tx.QueryRow(ctx, `insert into offers (kind, ride_id, round, status, opened_at, expires_at, window_seconds, radius_km, created_at)
		values ('ride', $1, $2, 'open', $3, $4, $5, $6, $3) returning id`, r.ID, round, now, expires, int(window/time.Second), radius).Scan(&offerID); err != nil {
		return err
	}
	carried, err := carriedInterest(ctx, tx, r.ID, round)
	if err != nil {
		return err
	}
	data := rideData(r)
	data["offer_id"], data["booked_for"], data["priority"], data["sound"] = offerID.String(), "now", "high", "ring"
	for _, d := range list {
		var interested *time.Time
		if at, ok := carried[d.DriverID]; ok {
			interested = &at
		}
		if _, err := tx.Exec(ctx, `insert into offer_recipients (offer_id, driver_id, notified_at, interested_at, created_at) values ($1, $2, $3, $4, $3)`,
			offerID, d.DriverID, now, interested); err != nil {
			return err
		}
		if interested != nil {
			continue
		}
		if err := s.push(ctx, tx, now, d.DriverID, "offer_ride_now", "Ride now",
			fmt.Sprintf("Ride now: %s km away, ₹%d", fmtKm(d.Km), r.Fare), data); err != nil {
			return err
		}
	}
	return event(ctx, tx, now, nil, "offer", offerID, "offer.opened", map[string]any{
		"kind": "ride", "one_time": "now", "ride_id": r.ID, "round": round, "radius_km": radius, "recipients": len(list), "expires_at": expires,
	})
}

func fmtKm(km float64) string {
	if km == math.Trunc(km) {
		return fmt.Sprintf("%.0f", km)
	}
	return fmt.Sprintf("%.1f", km)
}

// carriedInterest is interest still standing from the previous round.
func carriedInterest(ctx context.Context, tx pgx.Tx, rideID uuid.UUID, round int) (map[uuid.UUID]time.Time, error) {
	carried := map[uuid.UUID]time.Time{}
	if round <= 1 {
		return carried, nil
	}
	rows, err := tx.Query(ctx, `select rr.driver_id, rr.interested_at from offer_recipients rr join offers o on o.id = rr.offer_id
		where o.ride_id = $1 and o.kind = 'ride' and o.round < $2 and rr.interested_at is not null
		  and rr.withdrawn_at is null and rr.result is null
		order by o.opened_at desc`, rideID, round)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var d uuid.UUID
		var at time.Time
		if err := rows.Scan(&d, &at); err != nil {
			return nil, err
		}
		if _, ok := carried[d]; !ok {
			carried[d] = at
		}
	}
	return carried, rows.Err()
}

// openLaterRound is a later ride's round: the one-ride offer to the free
// pool (every eligible driver of the type not off that date), 5 minutes.
// A round is opened even with nobody in it: the ride is booked and fails
// when its rounds run out (riders are told days ahead).
func (s *Service) openLaterRound(ctx context.Context, tx pgx.Tx, r rideRow, c rideCtx, round int, now time.Time) (int, error) {
	return s.openGenericRideOffer(ctx, tx, r, c, round, now)
}

// ---------------------------------------------------------------- the pick

// nowFit is the clash check for a now-ride after the driver lock: not on a
// ride, not off today, a known location, and the ride (starting after the
// travel to the pickup) fits between their trips. Returns the travel minutes.
func (s *Service) nowFit(ctx context.Context, tx pgx.Tx, d driverRow, r rideRow, c rideCtx, now time.Time) (bool, string, int, error) {
	var onRide bool
	if err := tx.QueryRow(ctx, "select exists (select 1 from rides where driver_id = $1 and status = 'on_the_way')", d.ID).Scan(&onRide); err != nil {
		return false, "", 0, err
	}
	if onRide {
		return false, "on a ride", 0, nil
	}
	today := s.today(now)
	if d.DayOff != nil && *d.DayOff == scheduling.ISOWeekday(today) {
		return false, "day off", 0, nil
	}
	if on, err := onLeave(ctx, tx, d.ID, today); err != nil || on {
		return false, "leave", 0, err
	}
	var lat, lng float64
	err := tx.QueryRow(ctx, "select lat, lng from driver_locations where driver_id = $1", d.ID).Scan(&lat, &lng)
	if noRows(err) {
		return false, "no location", 0, nil
	}
	if err != nil {
		return false, "", 0, err
	}
	speed, err := s.speed(ctx, tx, d.VehicleType)
	if err != nil {
		return false, "", 0, err
	}
	trips, err := s.driverTrips(ctx, tx, d.ID, uuid.Nil, now.Add(-24*time.Hour), now.Add(24*time.Hour))
	if err != nil {
		return false, "", 0, err
	}
	toPickup := travel.MinutesBetween(travel.Point{Lat: lat, Lng: lng}, c.From.point(), speed)
	trip := 0
	if r.TripMinutes != nil {
		trip = *r.TripMinutes
	}
	dr := onetime.Driver{Trips: trips, Speed: speed}
	if !onetime.Fits(now, dr, onetime.Ride{From: c.From.point(), To: c.To.point(), TripMinutes: trip}, toPickup) {
		return false, "no time to spare", toPickup, nil
	}
	return true, "", toPickup, nil
}

// assignNow gives a now-ride to the driver: straight to on_the_way with
// pickup_at = now + travel and busy_until = pickup + trip + 10 minutes; the
// switch stays as it was. Ruling (HLD): no PIN step, for one-time rides too.
func (s *Service) assignNow(ctx context.Context, tx pgx.Tx, off offerRow, r rideRow, c rideCtx, d driverRow, toPickup int, now time.Time) error {
	trip := 0
	if r.TripMinutes != nil {
		trip = *r.TripMinutes
	}
	pickup, drop, busy := onetime.NowTimes(now, toPickup, trip)
	sp, err := tx.Begin(ctx)
	if err != nil {
		return err
	}
	_, err = sp.Exec(ctx, `update rides set status = 'on_the_way', driver_id = $2, pickup_at = $3, drop_at = $4, busy_until = $5,
			local_date = $6, on_the_way_at = $7, version = version + 1, updated_at = $7
		where id = $1 and status = 'needs_driver'`, r.ID, d.ID, pickup, drop, busy, s.today(now), now)
	if isExclusionViolation(err) {
		sp.Rollback(ctx)
		return errRideOverlap
	}
	if err != nil {
		sp.Rollback(ctx)
		return err
	}
	if err := sp.Commit(ctx); err != nil {
		return err
	}
	if err := rideEvent(ctx, tx, now, nil, r, "ride.assigned", lifecycle.OnTheWay, map[string]any{
		"driver_id": d.ID, "offer_id": off.ID, "pickup_at": pickup, "busy_until": busy}); err != nil {
		return err
	}
	if err := s.closeWon(ctx, tx, off, d.ID, r.ID, now); err != nil {
		return err
	}
	data := rideData(r)
	data["offer_id"] = off.ID.String()
	first := label(FirstName(d.Name), "Your driver")
	if err := s.push(ctx, tx, now, r.RiderID, "ride_driver_found", "Driver found",
		fmt.Sprintf("%s is %d min away.", first, toPickup), data); err != nil {
		return err
	}
	if err := s.push(ctx, tx, now, d.ID, "offer_won", "You've got it",
		fmt.Sprintf("You've got it. Head to %s.", label(c.From.Label, "the pickup")), data); err != nil {
		return err
	}
	return s.tellLosers(ctx, tx, off.ID, d.ID, now, data)
}

// assignLater gives a later one-time ride to the driver (assigned).
func (s *Service) assignLater(ctx context.Context, tx pgx.Tx, off offerRow, r rideRow, c rideCtx, d driverRow, now time.Time) error {
	sp, err := tx.Begin(ctx)
	if err != nil {
		return err
	}
	_, err = sp.Exec(ctx, `update rides set status = 'assigned', driver_id = $2, reminder_sent_at = null, version = version + 1, updated_at = $3
		where id = $1 and status = 'needs_driver'`, r.ID, d.ID, now)
	if isExclusionViolation(err) {
		sp.Rollback(ctx)
		return errRideOverlap
	}
	if err != nil {
		sp.Rollback(ctx)
		return err
	}
	if err := sp.Commit(ctx); err != nil {
		return err
	}
	if err := rideEvent(ctx, tx, now, nil, r, "ride.assigned", lifecycle.Assigned, map[string]any{"driver_id": d.ID, "offer_id": off.ID}); err != nil {
		return err
	}
	if err := s.closeWon(ctx, tx, off, d.ID, r.ID, now); err != nil {
		return err
	}
	data := rideData(r)
	data["offer_id"] = off.ID.String()
	at := s.localClock(r.PickupAt, c.Series.TimeZone)
	day := dayWord(r.LocalDate)
	if err := s.push(ctx, tx, now, r.RiderID, "ride_driver_found", "Driver found",
		fmt.Sprintf("%s will pick you up %s at %s.", label(FirstName(d.Name), "A driver"), day, at), data); err != nil {
		return err
	}
	if err := s.push(ctx, tx, now, d.ID, "offer_won", "You've got it",
		fmt.Sprintf("You'll pick up %s %s at %s.", c.riderFirst(), day, at), data); err != nil {
		return err
	}
	return s.tellLosers(ctx, tx, off.ID, d.ID, now, data)
}

// closeWon marks the winner and the others and closes the offer.
func (s *Service) closeWon(ctx context.Context, tx pgx.Tx, off offerRow, winner, rideID uuid.UUID, now time.Time) error {
	if _, err := tx.Exec(ctx, "update offer_recipients set result = 'picked' where offer_id = $1 and driver_id = $2", off.ID, winner); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `update offer_recipients set result = 'not_picked'
		where offer_id = $1 and driver_id <> $2 and interested_at is not null and result is null`, off.ID, winner); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, "update offers set status = 'closed', outcome = 'assigned', closed_at = $2 where id = $1", off.ID, now); err != nil {
		return err
	}
	return event(ctx, tx, now, nil, "offer", off.ID, "offer.closed", map[string]any{"outcome": "assigned", "driver_id": winner, "ride_id": rideID})
}

// ---------------------------------------------------------------- pick on read

// claimAndPick moves an open offer past its window to closing (only one
// caller wins) and runs the pick. Returns whether this caller ran it.
func (s *Service) claimAndPick(ctx context.Context, offerID uuid.UUID) (ran, assigned bool, err error) {
	now := s.Clock.Now()
	tag, err := s.DB.Exec(ctx, `update offers set status = 'closing', closing_at = $2
		where id = $1 and status = 'open' and expires_at <= $2`, offerID, now)
	if err != nil || tag.RowsAffected() == 0 {
		return false, false, err
	}
	assigned, err = s.pick(ctx, offerID)
	return true, assigned, err
}

// pickOnRead runs the pick for a one-time ride whose offer window has
// passed, inside the reading request (the sweeper is the fallback).
func (s *Service) pickOnRead(ctx context.Context, rideID uuid.UUID) error {
	rows, err := s.DB.Query(ctx, `select o.id from offers o join rides r on r.id = o.ride_id
		where o.ride_id = $1 and o.kind = 'ride' and o.status = 'open' and o.expires_at <= $2 and r.kind = 'one_time'`,
		rideID, s.Clock.Now())
	if err != nil {
		return err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if _, _, err := s.claimAndPick(ctx, id); err != nil {
			return err
		}
	}
	return nil
}

// pickOfferOnRead is pickOnRead for a driver reading an offer.
func (s *Service) pickOfferOnRead(ctx context.Context, offerID uuid.UUID) error {
	var rideID *uuid.UUID
	err := s.DB.QueryRow(ctx, `select o.ride_id from offers o join rides r on r.id = o.ride_id
		where o.id = $1 and o.status = 'open' and o.expires_at <= $2 and r.kind = 'one_time'`, offerID, s.Clock.Now()).Scan(&rideID)
	if noRows(err) {
		return nil
	}
	if err != nil {
		return err
	}
	_, _, err = s.claimAndPick(ctx, offerID)
	return err
}

// ---------------------------------------------------------------- cancel

// CancelRide is ride.cancel for a one-time ride: free while searching and,
// once a driver is on the way, until they arrive (after that a reason is
// needed and the driver is told); a later ride until 1 hour before pickup.
// 409 too_close_to_pickup, 409 wrong_status, 422 reason_required.
func (s *Service) CancelRide(ctx context.Context, riderID, rideID uuid.UUID, reason string) (RideView, error) {
	reason = strings.TrimSpace(reason)
	var v RideView
	var err error
	// A pick can land between reading the ride and locking it: try again
	// with its driver locked first.
	for range 3 {
		v, err = s.riderMove(ctx, riderID, rideID, func(tx pgx.Tx, r rideRow, now time.Time) error {
			if !r.oneTime() {
				return errf(409, "wrong_status", "Skip a regular ride instead of cancelling it.")
			}
			switch onetime.CancelCheck(deref(r.BookedFor), r.Status, r.PickupAt, now, r.ArrivedAt != nil, r.PickedUpAt != nil, reason) {
			case onetime.CancelTooClose:
				return errf(409, "too_close_to_pickup", "Later rides can be cancelled until 1 hour before pickup.")
			case onetime.CancelNeedsReason:
				return errf(422, "reason_required", "Tell us why you're cancelling: your driver has arrived.")
			case onetime.CancelWrongStatus:
				return wrongStatus(r)
			}
			var why *string
			if reason != "" {
				why = &reason
			}
			if err := changeStatus(ctx, tx, r, lifecycle.Cancelled, now,
				"cancelled_at = $4, cancelled_by = 'rider', cancel_reason = $5", why); err != nil {
				return err
			}
			if err := rideEvent(ctx, tx, now, &riderID, r, "ride.cancelled", lifecycle.Cancelled,
				map[string]any{"by": "rider", "reason": reason, "driver_id": r.DriverID}); err != nil {
				return err
			}
			if err := s.closeRideOffers(ctx, tx, r.ID, "cancelled", now); err != nil {
				return err
			}
			if r.DriverID == nil {
				return nil
			}
			c, err := s.rideContext(ctx, tx, r)
			if err != nil {
				return err
			}
			return s.push(ctx, tx, now, *r.DriverID, "ride_cancelled", "Ride cancelled",
				fmt.Sprintf("%s cancelled the ride.", c.riderFirst()), rideData(r))
		})
		var e *Error
		if errors.As(err, &e) && e.Code == "wrong_status" && e.Message == "This ride just changed. Try again." {
			continue
		}
		break
	}
	return v, err
}

// ---------------------------------------------------------------- the switch

// OneTimeStatus is the driver's switch (D6.0, D6.2).
type OneTimeStatus struct {
	Enabled bool       `json:"enabled"`
	Open    bool       `json:"open"`
	OnAt    *time.Time `json:"on_at"`
	// When requests stop before the next regular ride; null with none today.
	RequestsStopAt *time.Time `json:"requests_stop_at"`
	// "17:00" local.
	RequestsStopTime *string      `json:"requests_stop_time"`
	NextRegular      *NextRegular `json:"next_regular"`
	// Today's completed one-time rides and what was received for them.
	Today      OneTimeToday `json:"today"`
	Commission int          `json:"commission"`
	// The last location the app sent.
	LocationAt *time.Time `json:"location_at"`
}

// OneTimeToday is D6.2's "One-time rides today {n} · ₹{amount} received".
type OneTimeToday struct {
	Count    int `json:"count"`
	Received int `json:"received"`
	Fares    int `json:"fares"`
}

// NextRegular is the driver's next regular ride today.
type NextRegular struct {
	RideID          uuid.UUID `json:"ride_id"`
	PickupAt        time.Time `json:"pickup_at"`
	LocalPickupTime string    `json:"local_pickup_time"`
	Rider           string    `json:"rider"`
	From            Place     `json:"from"`
	To              Place     `json:"to"`
	DistanceKm      *float64  `json:"distance_km"`
}

func (s *Service) oneTimeStatus(ctx context.Context, q querier, driverID uuid.UUID, now time.Time) (OneTimeStatus, error) {
	st := OneTimeStatus{Enabled: s.OneTimeEnabled()}
	var vt string
	if err := q.QueryRow(ctx, "select one_time_on, one_time_on_at, vehicle_type from drivers where user_id = $1", driverID).
		Scan(&st.Open, &st.OnAt, &vt); err != nil {
		if noRows(err) {
			return st, errf(403, "not_a_driver", "This needs a driver account.")
		}
		return st, err
	}
	var loc *travel.Point
	var lat, lng float64
	var at time.Time
	if err := q.QueryRow(ctx, "select lat, lng, recorded_at from driver_locations where driver_id = $1", driverID).Scan(&lat, &lng, &at); err == nil {
		loc, st.LocationAt = &travel.Point{Lat: lat, Lng: lng}, &at
	} else if !noRows(err) {
		return st, err
	}
	today := s.today(now)
	if err := q.QueryRow(ctx, `select count(*), coalesce(sum(fare_snapshot) filter (where driver_paid_mark in ('upi', 'cash')), 0),
			coalesce(sum(fare_snapshot), 0)
		from rides where driver_id = $1 and kind = 'one_time' and status = 'completed' and local_date = $2`, driverID, today).
		Scan(&st.Today.Count, &st.Today.Received, &st.Today.Fares); err != nil {
		return st, err
	}
	var id uuid.UUID
	err := q.QueryRow(ctx, `select id from rides where driver_id = $1 and kind = 'series' and status = 'assigned'
		and pickup_at > $2 and local_date = $3 order by pickup_at limit 1`, driverID, now, today).Scan(&id)
	if noRows(err) {
		return st, nil
	}
	if err != nil {
		return st, err
	}
	r, err := readRide(ctx, q, id)
	if err != nil {
		return st, err
	}
	c, err := s.rideContext(ctx, q, r)
	if err != nil {
		return st, err
	}
	n := &NextRegular{RideID: r.ID, PickupAt: r.PickupAt, LocalPickupTime: s.localClock(r.PickupAt, c.Series.TimeZone),
		Rider: c.riderFirst(), From: c.From, To: c.To}
	var travelTo *int
	if loc != nil {
		speed, err := s.speed(ctx, q, vt)
		if err != nil {
			return st, err
		}
		n.DistanceKm = ptr(travel.RoundKm(travel.RoadKm(*loc, c.From.point())))
		travelTo = ptr(travel.MinutesBetween(*loc, c.From.point(), speed))
	}
	st.NextRegular = n
	stop := onetime.RequestsStopAt(r.PickupAt, travelTo)
	st.RequestsStopAt, st.RequestsStopTime = &stop, ptr(s.localClock(stop, c.Series.TimeZone))
	return st, nil
}

// OneTimeSwitchRequest is one_time.switch's body.
type OneTimeSwitchRequest struct {
	Open *bool `json:"open"`
	On   *bool `json:"on"` // alias
	// Optional: the position at the same time.
	Lat *float64 `json:"lat"`
	Lng *float64 `json:"lng"`
}

// SetOneTime is one_time.switch: 409 not_eligible unless live and paid.
func (s *Service) SetOneTime(ctx context.Context, driverID uuid.UUID, req OneTimeSwitchRequest) (OneTimeStatus, error) {
	if req.Open != nil {
		req.On = req.Open
	}
	if req.On == nil {
		return OneTimeStatus{}, errf(400, "invalid_request", "open is required")
	}
	if *req.On {
		if err := s.requireOneTime(); err != nil {
			return OneTimeStatus{}, err
		}
	}
	now := s.Clock.Now()
	var st OneTimeStatus
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		d, err := lockDriver(ctx, tx, driverID)
		if noRows(err) {
			return errf(403, "not_a_driver", "This needs a driver account.")
		}
		if err != nil {
			return err
		}
		if *req.On && !d.live(s.today(now)) {
			e := errf(409, "not_eligible", "One-time requests need you live with an active plan.")
			if cur, err := s.oneTimeStatus(ctx, tx, driverID, now); err == nil {
				e.State = cur
			}
			return e
		}
		tag, err := tx.Exec(ctx, `update drivers set one_time_on = $2, one_time_on_at = case when $2 then $3 else one_time_on_at end,
				updated_at = $3 where user_id = $1 and one_time_on <> $2`, driverID, *req.On, now)
		if err != nil {
			return err
		}
		if tag.RowsAffected() > 0 {
			typ := "driver.one_time_off"
			if *req.On {
				typ = "driver.one_time_on"
			}
			if err := event(ctx, tx, now, &driverID, "driver", driverID, typ, map[string]any{"by": "driver"}); err != nil {
				return err
			}
		}
		if req.Lat != nil && req.Lng != nil {
			if err := saveLocation(ctx, tx, driverID, *req.Lat, *req.Lng, nil, now); err != nil {
				return err
			}
		}
		st, err = s.oneTimeStatus(ctx, tx, driverID, now)
		return err
	})
	return st, err
}

// OneTimeStatusFor is the switch as it is (GET).
func (s *Service) OneTimeStatusFor(ctx context.Context, driverID uuid.UUID) (OneTimeStatus, error) {
	return s.oneTimeStatus(ctx, s.DB, driverID, s.Clock.Now())
}

// saveLocation overwrites the driver's position; it belongs to their ride
// on the way, if any.
func saveLocation(ctx context.Context, q querier, driverID uuid.UUID, lat, lng float64, accuracy *float64, now time.Time) error {
	if lat < -90 || lat > 90 || lng < -180 || lng > 180 || (lat == 0 && lng == 0) {
		return errf(400, "invalid_request", "lat and lng are required")
	}
	_, err := q.Exec(ctx, `insert into driver_locations (driver_id, ride_id, lat, lng, accuracy_m, recorded_at)
		values ($1, (select id from rides where driver_id = $1 and status = 'on_the_way' order by pickup_at limit 1), $2, $3, $4, $5)
		on conflict (driver_id) do update set ride_id = excluded.ride_id, lat = excluded.lat, lng = excluded.lng,
			accuracy_m = excluded.accuracy_m, recorded_at = excluded.recorded_at`, driverID, lat, lng, accuracy, now)
	return err
}

// DriverLocation is ride.location without a ride: accepted while the
// one-time switch is on or a ride is on the way; else 409 not_on_the_way.
func (s *Service) DriverLocation(ctx context.Context, driverID uuid.UUID, lat, lng float64, accuracy *float64) error {
	now := s.Clock.Now()
	var on, onRide bool
	err := s.DB.QueryRow(ctx, `select one_time_on, exists (select 1 from rides where driver_id = $1 and status = 'on_the_way')
		from drivers where user_id = $1`, driverID).Scan(&on, &onRide)
	if noRows(err) {
		return errf(403, "not_a_driver", "This needs a driver account.")
	}
	if err != nil {
		return err
	}
	if !on && !onRide {
		return errf(409, "not_on_the_way", "Turn on one-time rides or start a ride to share your location.")
	}
	return saveLocation(ctx, s.DB, driverID, lat, lng, accuracy, now)
}

// SwitchOffStale is the sweeper's one_time_switch_off: drivers with the
// switch on and no location for 10 minutes (and on for that long) are
// switched off and told.
func (s *Service) SwitchOffStale(ctx context.Context) (int, error) {
	now := s.Clock.Now()
	cut := now.Add(-onetime.SwitchOffAfter)
	n := 0
	err := pgx.BeginFunc(ctx, s.DB, func(tx pgx.Tx) error {
		rows, err := tx.Query(ctx, `update drivers d set one_time_on = false, updated_at = $1
			where d.one_time_on and coalesce(d.one_time_on_at, '-infinity') <= $2
			  and coalesce((select l.recorded_at from driver_locations l where l.driver_id = d.user_id), '-infinity') <= $2
			returning d.user_id`, now, cut)
		if err != nil {
			return err
		}
		ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
		if err != nil {
			return err
		}
		for _, id := range ids {
			if err := event(ctx, tx, now, nil, "driver", id, "driver.one_time_off", map[string]any{"by": "sweeper", "reason": "no_location"}); err != nil {
				return err
			}
			if err := s.push(ctx, tx, now, id, "one_time_off", "One-time rides off",
				"One-time rides switched off: we lost your location.", nil); err != nil {
				return err
			}
		}
		n = len(ids)
		return nil
	})
	return n, err
}

// switchOffForRegular is On my way for a regular ride: the switch goes off.
func switchOffForRegular(ctx context.Context, tx pgx.Tx, driverID uuid.UUID, now time.Time) error {
	tag, err := tx.Exec(ctx, "update drivers set one_time_on = false, updated_at = $2 where user_id = $1 and one_time_on", driverID, now)
	if err != nil || tag.RowsAffected() == 0 {
		return err
	}
	return event(ctx, tx, now, &driverID, "driver", driverID, "driver.one_time_off", map[string]any{"by": "on_my_way"})
}

// ---------------------------------------------------------------- rider's home

// oneTimeHome is the rider's one-time rides for Home (R6.7) and the
// pay-and-rate card: searching, with a driver or on the way, and those that
// failed or ended in the last hour.
func (s *Service) oneTimeHome(ctx context.Context, riderID uuid.UUID, now time.Time) ([]uuid.UUID, error) {
	rows, err := s.DB.Query(ctx, `select id from rides where rider_id = $1 and kind = 'one_time'
		and (status in ('needs_driver', 'assigned', 'on_the_way')
		     or (status in ('completed', 'rider_no_show', 'failed')
		         and coalesce(completed_at, no_show_at, failed_at) > $2))
		order by pickup_at, id`, riderID, now.Add(-time.Hour))
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
}

// oneTimeOfferView fills an offer for a one-time ride (D6.1 / D6.1b).
func (s *Service) oneTimeOfferView(ctx context.Context, q querier, v OfferView, driverID, rideID uuid.UUID, now time.Time) (OfferView, error) {
	r, err := readRide(ctx, q, rideID)
	if err != nil {
		return v, err
	}
	c, err := s.rideContext(ctx, q, r)
	if err != nil {
		return v, err
	}
	var riderName string
	if err := q.QueryRow(ctx, "select name, rating::float8 from riders where user_id = $1", r.RiderID).Scan(&riderName, &v.Rider.Rating); err != nil && !noRows(err) {
		return v, err
	}
	v.Rider.FirstName, v.Rider.Name = label(FirstName(riderName), "Rider"), nameAndInitial(riderName)
	v.OneTime, v.KeepAll, v.BookedFor, v.TripMinutes = true, true, r.BookedFor, r.TripMinutes
	v.VehicleType, v.Preferences, v.Pickup, v.Drop = c.Series.VehicleType, []string{}, c.From, c.To
	v.DistanceKm, v.TravelMinutes, v.UsualPayment = c.Series.DistanceKm, c.Series.TravelMinutes, c.Series.UsualPayment
	v.FarePerRide, v.RidesPerMonth, v.FarePerMonth, v.Slots = r.Fare, 1, r.Fare, []OfferSlot{}
	v.RideID, v.PickupAt = &r.ID, &r.PickupAt
	v.LocalDate = ptr(scheduling.FormatDate(r.LocalDate))
	v.LocalPickupTime = ptr(s.localClock(r.PickupAt, c.Series.TimeZone))
	v.StartDate = scheduling.FormatDate(r.LocalDate)
	var win *int
	var radius *float64
	if err := q.QueryRow(ctx, "select window_seconds, radius_km::float8 from offers where id = $1", v.ID).Scan(&win, &radius); err != nil {
		return v, err
	}
	v.WindowSeconds, v.RadiusKm = win, radius
	if r.bookedNow() {
		var lat, lng float64
		err := q.QueryRow(ctx, "select lat, lng from driver_locations where driver_id = $1", driverID).Scan(&lat, &lng)
		if err == nil {
			speed, err := s.speed(ctx, q, c.Series.VehicleType)
			if err != nil {
				return v, err
			}
			p := travel.Point{Lat: lat, Lng: lng}
			v.PickupKm = ptr(travel.RoundKm(travel.RoadKm(p, c.From.point())))
			v.PickupMinutes = ptr(travel.MinutesBetween(p, c.From.point(), speed))
		} else if !noRows(err) {
			return v, err
		}
	}
	return v, nil
}
