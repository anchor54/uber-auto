package httpapi

// D4: time off, regular days, stopping a weekday and changing the day off
// (driver session; a rider gets 403 drivers_only).

import (
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"

	"commute-backend/internal/offers"
	"commute-backend/internal/scheduling"
)

// leaveBody is {"from_date", "to_date"} (also "from", "to"), and for
// leave.change {"to_date"} or {"cancel": true}.
type leaveBody struct {
	FromDate string `json:"from_date"`
	ToDate   string `json:"to_date"`
	From     string `json:"from"`
	To       string `json:"to"`
	Cancel   bool   `json:"cancel"`
}

func parseDay(v, name string) (*time.Time, error) {
	v = strings.TrimSpace(v)
	if v == "" {
		return nil, nil
	}
	d, err := scheduling.ParseDate(v)
	if err != nil {
		return nil, apiErr(422, "bad_range", name+" must be YYYY-MM-DD")
	}
	return &d, nil
}

func (b leaveBody) dates(needFrom bool) (from, to *time.Time, err error) {
	f, t := b.FromDate, b.ToDate
	if f == "" {
		f = b.From
	}
	if t == "" {
		t = b.To
	}
	if from, err = parseDay(f, "from_date"); err != nil {
		return
	}
	if to, err = parseDay(t, "to_date"); err != nil {
		return
	}
	if needFrom && (from == nil || to == nil) {
		err = apiErr(422, "bad_range", "Choose From and To dates.")
	}
	return
}

func (s *Server) leaveRoutes(handle func(string, handler)) {
	handle("POST /v1/driver/leave/preview", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		var b leaveBody
		if err := decode(r, &b); err != nil {
			return err
		}
		from, to, err := b.dates(true)
		if err != nil {
			return err
		}
		v, err := s.Offers.LeavePreviewFor(r.Context(), driver, *from, *to)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	handle("POST /v1/driver/leave", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		var b leaveBody
		if err := decode(r, &b); err != nil {
			return err
		}
		from, to, err := b.dates(true)
		if err != nil {
			return err
		}
		v, err := s.Offers.AddLeave(r.Context(), driver, *from, *to)
		if err != nil {
			return err
		}
		writeJSON(w, 201, v)
		return nil
	})
	handle("GET /v1/driver/leave", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		list, err := s.Offers.ListLeave(r.Context(), driver)
		if err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"leaves": list})
		return nil
	})
	change := func(cancel bool) handler {
		return func(w http.ResponseWriter, r *http.Request) error {
			driver, err := s.requireDriver(r)
			if err != nil {
				return err
			}
			id, err := pathID(r)
			if err != nil {
				return err
			}
			var b leaveBody
			if err := decode(r, &b); err != nil {
				return err
			}
			_, to, err := b.dates(false)
			if err != nil {
				return err
			}
			v, err := s.Offers.ChangeLeave(r.Context(), driver, id, offers.LeaveChange{To: to, Cancel: cancel || b.Cancel})
			if err != nil {
				return err
			}
			writeJSON(w, 200, v)
			return nil
		}
	}
	handle("DELETE /v1/driver/leave/{id}", change(true))
	handle("POST /v1/driver/leave/{id}/change", change(false))
	handle("POST /v1/driver/leave/{id}/cancel", change(true))

	handle("GET /v1/driver/regular-days", func(w http.ResponseWriter, r *http.Request) error {
		driver, err := s.requireDriver(r)
		if err != nil {
			return err
		}
		v, err := s.Offers.RegularDaysFor(r.Context(), driver)
		if err != nil {
			return err
		}
		writeJSON(w, 200, v)
		return nil
	})
	slotAction := func(preview bool) handler {
		return func(w http.ResponseWriter, r *http.Request) error {
			driver, err := s.requireDriver(r)
			if err != nil {
				return err
			}
			id, err := uuid.Parse(r.PathValue("id"))
			if err != nil {
				return apiErr(404, "not_found", "No such slot")
			}
			if preview {
				v, err := s.Offers.SlotReleasePreviewFor(r.Context(), driver, id)
				if err != nil {
					return err
				}
				writeJSON(w, 200, v)
				return nil
			}
			v, err := s.Offers.ReleaseSlot(r.Context(), driver, id)
			if err != nil {
				return err
			}
			writeJSON(w, 200, v)
			return nil
		}
	}
	handle("POST /v1/driver/slots/{id}/release/preview", slotAction(true))
	handle("POST /v1/driver/slots/{id}/release", slotAction(false))

	dayOff := func(preview bool) handler {
		return func(w http.ResponseWriter, r *http.Request) error {
			driver, err := s.requireDriver(r)
			if err != nil {
				return err
			}
			var b dayOffBody
			if err := decode(r, &b); err != nil {
				return err
			}
			day, err := b.parse()
			if err != nil {
				return err
			}
			if preview {
				v, err := s.Offers.DayOffPreviewFor(r.Context(), driver, day)
				if err != nil {
					return err
				}
				writeJSON(w, 200, v)
				return nil
			}
			v, err := s.Offers.ChangeDayOff(r.Context(), driver, day)
			if err != nil {
				return err
			}
			writeJSON(w, 200, v)
			return nil
		}
	}
	handle("POST /v1/driver/day-off/preview", dayOff(true))
	handle("POST /v1/driver/day-off/change", dayOff(false))
}
