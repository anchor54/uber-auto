package httpapi

// R3: skip, change and pause (rider session only, own rides and series).

import (
	"net/http"
	"time"

	"github.com/google/uuid"

	"commute-backend/internal/offers"
	"commute-backend/internal/scheduling"
)

// timeBody is a new time: "pickup_time" or "arrive_by" ("time" with an
// optional "timing" also works), plus the confirmation flag.
type timeBody struct {
	PickupTime  string `json:"pickup_time"`
	PickupAt    string `json:"pickup_at"`
	ArriveBy    string `json:"arrive_by"`
	ArrivalTime string `json:"arrival_time"`
	Time        string `json:"time"`
	NewTime     string `json:"new_time"`
	Timing      string `json:"timing"`
	Confirm     bool   `json:"confirm_driver_change"`
	Confirm2    bool   `json:"confirm"`
	Direction   string `json:"direction"`
}

func (b timeBody) spec() offers.TimeSpec {
	switch {
	case b.ArriveBy != "":
		return offers.TimeSpec{Time: b.ArriveBy, Timing: "arrive_by"}
	case b.ArrivalTime != "":
		return offers.TimeSpec{Time: b.ArrivalTime, Timing: "arrive_by"}
	case b.PickupTime != "":
		return offers.TimeSpec{Time: b.PickupTime, Timing: "pickup_at"}
	case b.PickupAt != "":
		return offers.TimeSpec{Time: b.PickupAt, Timing: "pickup_at"}
	case b.Time != "":
		return offers.TimeSpec{Time: b.Time, Timing: b.Timing}
	}
	return offers.TimeSpec{Time: b.NewTime, Timing: b.Timing}
}

func (b timeBody) confirm() bool { return b.Confirm || b.Confirm2 }

func parseDate(v, field string) (time.Time, error) {
	d, err := scheduling.ParseDate(v)
	if err != nil {
		return d, apiErr(422, "bad_range", field+" must be YYYY-MM-DD")
	}
	return d, nil
}

func (s *Server) changeRoutes(handle func(string, handler)) {
	riderID := func(r *http.Request) (uuid.UUID, uuid.UUID, error) {
		rider, err := s.requireRider(r)
		if err != nil {
			return rider, uuid.Nil, err
		}
		id, err := pathID(r)
		return rider, id, err
	}

	// rides.skip: {"ride_ids": [...]} or, for a date not generated yet,
	// {"series_id", "date", "directions": ["outbound", "return"]}.
	handle("POST /v1/rides/skip", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		var body struct {
			RideIDs    []string `json:"ride_ids"`
			RideID     string   `json:"ride_id"`
			SeriesID   string   `json:"series_id"`
			Date       string   `json:"date"`
			Directions []string `json:"directions"`
			Direction  string   `json:"direction"`
			Version    *int     `json:"version"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		var ids []uuid.UUID
		if body.RideID != "" {
			body.RideIDs = append(body.RideIDs, body.RideID)
		}
		for _, v := range body.RideIDs {
			id, err := uuid.Parse(v)
			if err != nil {
				return apiErr(404, "not_found", "No such ride")
			}
			ids = append(ids, id)
		}
		if body.SeriesID != "" && body.Date != "" {
			sid, err := uuid.Parse(body.SeriesID)
			if err != nil {
				return apiErr(404, "not_found", "No such series")
			}
			date, err := parseDate(body.Date, "date")
			if err != nil {
				return err
			}
			dirs := body.Directions
			if body.Direction != "" {
				dirs = append(dirs, body.Direction)
			}
			if len(dirs) == 0 {
				dirs = []string{"outbound"}
			}
			for _, d := range dirs {
				id, err := s.Offers.EnsureRide(r.Context(), rider, sid, date, d)
				if err != nil {
					return err
				}
				ids = append(ids, id)
			}
		}
		if len(ids) == 0 {
			return apiErr(400, "invalid_request", "ride_ids is required")
		}
		list, err := s.Offers.Skip(r.Context(), rider, ids, body.Version)
		if err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"rides": list})
		return nil
	})
	// One ride by its path (the same as {"ride_ids": [id]}); returns the ride.
	handle("POST /v1/rides/{id}/skip", func(w http.ResponseWriter, r *http.Request) error {
		rider, id, err := riderID(r)
		if err != nil {
			return err
		}
		var body struct {
			Version *int `json:"version"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		list, err := s.Offers.Skip(r.Context(), rider, []uuid.UUID{id}, body.Version)
		if err != nil {
			return err
		}
		writeJSON(w, 200, list[0])
		return nil
	})
	handle("POST /v1/rides/{id}/unskip/preview", func(w http.ResponseWriter, r *http.Request) error {
		rider, id, err := riderID(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.UnskipPreviewFor(r.Context(), rider, id)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/rides/{id}/unskip", func(w http.ResponseWriter, r *http.Request) error {
		rider, id, err := riderID(r)
		if err != nil {
			return err
		}
		var body timeBody
		if err := decode(r, &body); err != nil {
			return err
		}
		v, err := s.Offers.Unskip(r.Context(), rider, id, body.confirm())
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/rides/{id}/change-time/preview", func(w http.ResponseWriter, r *http.Request) error {
		rider, id, err := riderID(r)
		if err != nil {
			return err
		}
		var body timeBody
		if err := decode(r, &body); err != nil {
			return err
		}
		v, err := s.Offers.ChangeTimePreview(r.Context(), rider, id, body.spec())
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/rides/{id}/change-time", func(w http.ResponseWriter, r *http.Request) error {
		rider, id, err := riderID(r)
		if err != nil {
			return err
		}
		var body timeBody
		if err := decode(r, &body); err != nil {
			return err
		}
		v, err := s.Offers.ChangeTime(r.Context(), rider, id, body.spec(), body.confirm())
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	// A date's ride by series and date: the row is created early when the
	// date isn't generated yet.
	dateRide := func(r *http.Request, body *timeBody) (uuid.UUID, uuid.UUID, error) {
		rider, sid, err := riderID(r)
		if err != nil {
			return rider, uuid.Nil, err
		}
		if err := decode(r, body); err != nil {
			return rider, uuid.Nil, err
		}
		date, err := parseDate(r.PathValue("date"), "date")
		if err != nil {
			return rider, uuid.Nil, err
		}
		id, err := s.Offers.EnsureRide(r.Context(), rider, sid, date, body.Direction)
		return rider, id, err
	}
	handle("POST /v1/series/{id}/dates/{date}/change-time/preview", func(w http.ResponseWriter, r *http.Request) error {
		var body timeBody
		rider, id, err := dateRide(r, &body)
		if err != nil {
			return err
		}
		v, err := s.Offers.ChangeTimePreview(r.Context(), rider, id, body.spec())
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/series/{id}/dates/{date}/change-time", func(w http.ResponseWriter, r *http.Request) error {
		var body timeBody
		rider, id, err := dateRide(r, &body)
		if err != nil {
			return err
		}
		v, err := s.Offers.ChangeTime(r.Context(), rider, id, body.spec(), body.confirm())
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})

	slotsBody := func(r *http.Request) (uuid.UUID, uuid.UUID, offers.SlotsChange, error) {
		rider, sid, err := riderID(r)
		if err != nil {
			return rider, sid, offers.SlotsChange{}, err
		}
		var body struct {
			timeBody
			Weekdays []any `json:"weekdays"`
			Weekday  any   `json:"weekday"`
		}
		if err := decode(r, &body); err != nil {
			return rider, sid, offers.SlotsChange{}, err
		}
		if body.Weekday != nil {
			body.Weekdays = append(body.Weekdays, body.Weekday)
		}
		req := offers.SlotsChange{Direction: body.Direction, Time: body.spec(), Confirm: body.confirm()}
		for _, w := range body.Weekdays {
			n, err := weekdayOf(w)
			if err != nil {
				return rider, sid, req, err
			}
			req.Weekdays = append(req.Weekdays, n)
		}
		return rider, sid, req, nil
	}
	handle("POST /v1/series/{id}/slots/change-time/preview", func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, req, err := slotsBody(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.SlotsChangePreview(r.Context(), rider, sid, req)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/series/{id}/slots/change-time", func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, req, err := slotsBody(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.ChangeSlots(r.Context(), rider, sid, req)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})

	handle("POST /v1/series/{id}/pause", func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, err := riderID(r)
		if err != nil {
			return err
		}
		var body struct {
			FromDate string `json:"from_date"`
			From     string `json:"from"`
			BackOn   string `json:"back_on"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		if body.FromDate == "" {
			body.FromDate = body.From
		}
		from, err := parseDate(body.FromDate, "from_date")
		if err != nil {
			return err
		}
		back, err := parseDate(body.BackOn, "back_on")
		if err != nil {
			return err
		}
		v, err := s.Offers.Pause(r.Context(), rider, sid, from, back)
		if err != nil {
			return err
		}
		writeJSON(w, 201, v)
		return nil
	})
	endPause := func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, err := riderID(r)
		if err != nil {
			return err
		}
		var body struct {
			BackOn string `json:"back_on"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		var back *time.Time
		if body.BackOn != "" {
			d, err := parseDate(body.BackOn, "back_on")
			if err != nil {
				return err
			}
			back = &d
		}
		v, err := s.Offers.EndPause(r.Context(), rider, sid, back)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	}
	handle("POST /v1/series/{id}/end-pause", endPause)
	handle("POST /v1/series/{id}/resume", endPause)
	handle("POST /v1/series/{id}/cancel-pause", func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, err := riderID(r)
		if err != nil {
			return err
		}
		if err := s.Offers.CancelPause(r.Context(), rider, sid); err != nil {
			return err
		}
		w.WriteHeader(204)
		return nil
	})
	handle("GET /v1/series/{id}/schedule", func(w http.ResponseWriter, r *http.Request) error {
		rider, sid, err := riderID(r)
		if err != nil {
			return err
		}
		month := s.now()
		if v := r.URL.Query().Get("month"); v != "" {
			m, err := time.Parse("2006-01", v)
			if err != nil {
				return apiErr(400, "invalid_request", "month must be YYYY-MM")
			}
			month = m
		} else {
			month = month.In(istZone)
		}
		v, err := s.Offers.ScheduleMonth(r.Context(), rider, sid, month)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
}

var istZone = time.FixedZone("IST", 330*60)

// weekdayOf reads a weekday given as 1–7 or a name ("WED").
func weekdayOf(v any) (int, error) {
	switch x := v.(type) {
	case float64:
		if x >= 1 && x <= 7 && x == float64(int(x)) {
			return int(x), nil
		}
	case string:
		if n, err := scheduling.ParseWeekday(x); err == nil {
			return n, nil
		}
	}
	return 0, apiErr(422, "bad_weekday", "weekdays are 1 (Monday) to 7 (Sunday)")
}
