package httpapi

// One-time rides (R6 rider, D6 driver).

import (
	"net/http"

	"commute-backend/internal/offers"
)

func (s *Server) oneTimeRoutes(handle func(string, handler)) {
	// ---- rider (R6)
	handle("POST /v1/one-time-rides/quote", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		var req offers.OneTimeRequest
		if err := decode(r, &req); err != nil {
			return err
		}
		q, err := s.Offers.Quote(r.Context(), rider, req)
		if err != nil {
			return err
		}
		writeJSON(w, 200, q)
		return nil
	})
	handle("POST /v1/one-time-rides", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		var req offers.OneTimeRequest
		if err := decode(r, &req); err != nil {
			return err
		}
		v, err := s.Offers.Book(r.Context(), rider, req)
		if err != nil {
			return err
		}
		writeJSON(w, 201, offers.AsBooking(v))
		return nil
	})
	handle("POST /v1/one-time-rides/{id}/retry", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.RetryOneTime(r.Context(), rider, id)
		if err != nil {
			return err
		}
		writeJSON(w, 201, offers.AsBooking(v))
		return nil
	})
	handle("POST /v1/rides/{id}/cancel", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		var body struct {
			Reason string `json:"reason"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		v, err := s.Offers.CancelRide(r.Context(), rider, id, body.Reason)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})

	// ---- driver (D6)
	handle("GET /v1/driver/one-time-requests", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.OneTimeStatusFor(r.Context(), driver)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("PUT /v1/driver/one-time-requests", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		var req offers.OneTimeSwitchRequest
		if err := decode(r, &req); err != nil {
			return err
		}
		v, err := s.Offers.SetOneTime(r.Context(), driver, req)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/driver/location", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		var body struct {
			Lat       *float64 `json:"lat"`
			Lng       *float64 `json:"lng"`
			Accuracy  *float64 `json:"accuracy"`
			AccuracyM *float64 `json:"accuracy_m"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		if body.Lat == nil || body.Lng == nil {
			return apiErr(400, "invalid_request", "lat and lng are required")
		}
		acc := body.Accuracy
		if acc == nil {
			acc = body.AccuracyM
		}
		if err := s.Offers.DriverLocation(r.Context(), driver, *body.Lat, *body.Lng, acc); err != nil {
			return err
		}
		w.WriteHeader(204)
		return nil
	})
}
