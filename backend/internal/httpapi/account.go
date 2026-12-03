package httpapi

// R5: the Account tab (account.get, rides.history, series.set_usual_payment),
// ending a series (series.end.preview, series.end, series.keep) and
// auth.sign_out.

import (
	"net/http"
	"strings"

	"github.com/google/uuid"

	"commute-backend/internal/offers"
)

func (s *Server) accountRoutes(handle func(string, handler)) {
	handle("GET /v1/account", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.AccountFor(r.Context(), rider)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("GET /v1/rides/history", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.RideHistory(r.Context(), rider, r.URL.Query().Get("month"))
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	usualPayment := func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		var body struct {
			UsualPayment string `json:"usual_payment"`
			Method       string `json:"method"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		if body.UsualPayment == "" {
			body.UsualPayment = body.Method
		}
		v, err := s.Offers.SetUsualPayment(r.Context(), rider, id, body.UsualPayment)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	}
	handle("POST /v1/series/{id}/usual-payment", usualPayment)
	handle("PUT /v1/series/{id}/usual-payment", usualPayment)
	handle("POST /v1/series/{id}/end/preview", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.EndPreviewFor(r.Context(), rider, id)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/series/{id}/end", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		var body struct {
			LastRideID *string `json:"last_ride_id"`
			Now        bool    `json:"now"`
			Reason     string  `json:"reason"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		req := offers.EndRequest{Now: body.Now, Reason: body.Reason}
		if body.LastRideID != nil && !body.Now {
			v := strings.TrimSpace(*body.LastRideID)
			if strings.EqualFold(v, "now") {
				req.Now = true
			} else {
				rid, err := uuid.Parse(v)
				if err != nil {
					return apiErr(422, "not_a_future_ride", "That isn't a ride of this series.")
				}
				req.LastRideID = &rid
			}
		}
		v, err := s.Offers.EndSeries(r.Context(), rider, id, req)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/series/{id}/keep", func(w http.ResponseWriter, r *http.Request) error {
		rider, err := s.requireRider(r)
		if err != nil {
			return err
		}
		id, err := pathID(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.Keep(r.Context(), rider, id)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	// auth.sign_out: this device's push token is removed, so pushes stop
	// until the user signs in again (rides are unaffected).
	handle("POST /v1/auth/sign-out", func(w http.ResponseWriter, r *http.Request) error {
		id, _, err := s.requireUser(r)
		if err != nil {
			return err
		}
		var body struct {
			FCMToken string `json:"fcm_token"`
		}
		if err := decode(r, &body); err != nil {
			return err
		}
		if t := strings.TrimSpace(body.FCMToken); t != "" {
			_, err = s.DB.Exec(r.Context(), "delete from devices where fcm_token = $1 and user_id = $2", t, id)
		} else {
			_, err = s.DB.Exec(r.Context(), "delete from devices where user_id = $1", id)
		}
		if err != nil {
			return err
		}
		// And this session ends.
		if token, ok := strings.CutPrefix(r.Header.Get("authorization"), "Bearer "); ok && token != "" {
			if _, err := s.DB.Exec(r.Context(), "delete from sessions where token_hash = $1", sha256Hex(token)); err != nil {
				return err
			}
		}
		w.WriteHeader(204)
		return nil
	})
}
