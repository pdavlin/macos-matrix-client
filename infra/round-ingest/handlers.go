package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// Server holds the HTTP handlers of the ingest API.
type Server struct {
	auth          Authenticator
	store         Store
	feedback      *FeedbackProcessor
	screenshotDir string
	log           *slog.Logger
}

func (s *Server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /round/v1/health", s.health)
	mux.HandleFunc("POST /round/v1/events", s.events)
	mux.HandleFunc("POST /round/v1/feedback", s.postFeedback)
	return mux
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, map[string]string{"error": code, "message": message})
}

func writeValidationError(w http.ResponseWriter, err *validationError) {
	body := map[string]any{"error": "bad_request", "message": err.msg}
	if err.index >= 0 {
		body["event_index"] = err.index
		if err.id != "" {
			body["event_id"] = err.id
		}
	}
	writeJSON(w, http.StatusBadRequest, body)
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.store.Ping(ctx); err != nil {
		s.log.Error("health: database ping failed", "error", err)
		writeJSON(w, http.StatusServiceUnavailable, map[string]bool{"ok": false})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// authenticate writes the error reply and gives "" if the caller is not an
// allowed user.
func (s *Server) authenticate(w http.ResponseWriter, r *http.Request) string {
	user, err := s.auth.Authenticate(r.Context(), r.Header.Get("Authorization"))
	if err == nil {
		return user
	}
	he, ok := asHTTPError(err)
	if !ok {
		he = errSynapseDown
	}
	if he.status == http.StatusForbidden {
		s.log.Warn("refused a user not in ALLOWED_USERS", "user", user, "path", r.URL.Path)
	}
	writeError(w, he.status, he.code, he.msg)
	return ""
}

// readBody reads at most limit bytes. It writes the error reply (413 if too
// big) and gives ok false on a failure.
func readBody(w http.ResponseWriter, r *http.Request, limit int64) ([]byte, bool) {
	tooLarge := func() ([]byte, bool) {
		// Read the rest of the body (up to nginx's 50 MB cap) before the
		// reply. A client that is still sending when the server closes gets
		// a broken pipe instead of the 413, and would retry the same body.
		_, _ = io.Copy(io.Discard, io.LimitReader(r.Body, maxDrainBytes))
		writeError(w, http.StatusRequestEntityTooLarge, "too_large", "the body is too large")
		return nil, false
	}
	if r.ContentLength > limit {
		return tooLarge()
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, limit+1))
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", "the body could not be read")
		return nil, false
	}
	if int64(len(body)) > limit {
		return tooLarge()
	}
	return body, true
}

func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	user := s.authenticate(w, r)
	if user == "" {
		return
	}
	body, ok := readBody(w, r, maxEventsBody)
	if !ok {
		return
	}
	batch, verr := parseEventBatch(body)
	if verr != nil {
		writeValidationError(w, verr)
		return
	}
	accepted, duplicates, err := s.store.InsertEvents(r.Context(), user, batch.DeviceInfo, batch.Events)
	if err != nil {
		s.log.Error("events insert failed", "user", user, "count", len(batch.Events), "error", err)
		writeError(w, http.StatusInternalServerError, "store_failed", "the events were not stored")
		return
	}
	s.log.Info("events stored", "user", user, "platform", batch.Platform, "accepted", accepted, "duplicates", duplicates)
	writeJSON(w, http.StatusOK, map[string]int{"accepted": accepted, "duplicates": duplicates})
}

func (s *Server) postFeedback(w http.ResponseWriter, r *http.Request) {
	user := s.authenticate(w, r)
	if user == "" {
		return
	}
	body, ok := readBody(w, r, maxFeedbackBody)
	if !ok {
		return
	}
	in, verr := parseFeedback(body)
	if verr != nil {
		writeValidationError(w, verr)
		return
	}
	ctx := r.Context()

	existing, err := s.store.GetFeedback(ctx, in.ID)
	switch {
	case err == nil:
		s.replyStoredFeedback(w, user, existing)
		return
	case !errors.Is(err, errNotFound):
		s.log.Error("feedback lookup failed", "feedback_id", in.ID, "error", err)
		writeError(w, http.StatusInternalServerError, "store_failed", "the feedback was not stored")
		return
	}

	row := FeedbackRow{
		ID:            in.ID,
		UserID:        user,
		DeviceInfo:    in.DeviceInfo,
		TS:            millisToTime(in.TS),
		Text:          in.Text,
		Context:       in.Context,
		RecentEvents:  in.RecentEvents,
		NextAttemptAt: time.Now(),
	}
	if in.Screenshot != nil {
		// in.ID is a checked UUID, so it is safe as a file name.
		path := filepath.Join(s.screenshotDir, in.ID+".png")
		if err := writeFileAtomic(path, in.Screenshot); err != nil {
			s.log.Error("screenshot write failed", "feedback_id", in.ID, "error", err)
			writeError(w, http.StatusInternalServerError, "store_failed", "the screenshot was not stored")
			return
		}
		row.ScreenshotPath = &path
	}
	inserted, err := s.store.InsertFeedback(ctx, row)
	if err != nil {
		s.log.Error("feedback insert failed", "feedback_id", in.ID, "error", err)
		writeError(w, http.StatusInternalServerError, "store_failed", "the feedback was not stored")
		return
	}
	if !inserted {
		// A second post with this id was stored first.
		existing, err := s.store.GetFeedback(ctx, in.ID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "store_failed", "the feedback was not stored")
			return
		}
		s.replyStoredFeedback(w, user, existing)
		return
	}
	s.log.Info("feedback stored", "user", user, "feedback_id", in.ID, "platform", in.Platform,
		"recent_events", len(in.RecentEvents), "screenshot", in.Screenshot != nil)

	// The row is stored, so a client that goes away must not stop the Plane
	// call half way.
	processCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), planeRequestTimeout+5*time.Second)
	defer cancel()
	processed, err := s.feedback.Process(processCtx, in.ID)
	if err != nil {
		s.log.Error("feedback processing failed, the retry loop sends it", "feedback_id", in.ID, "error", err)
		processed = row
	}
	s.replyStoredFeedback(w, user, processed)
}

func (s *Server) replyStoredFeedback(w http.ResponseWriter, user string, row FeedbackRow) {
	switch {
	case row.UserID != user:
		writeError(w, http.StatusConflict, "id_in_use", "another user already used this feedback id")
	case row.PlaneIssue != nil:
		writeJSON(w, http.StatusCreated, map[string]string{"issue": *row.PlaneIssue})
	case !s.feedback.sendsToPlane(row.UserID):
		// PLANE_USERS leaves this user out (the dev account): stored only.
		writeJSON(w, http.StatusAccepted, map[string]bool{"queued": false})
	default:
		writeJSON(w, http.StatusAccepted, map[string]bool{"queued": true})
	}
}

func writeFileAtomic(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".upload-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o640); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}
