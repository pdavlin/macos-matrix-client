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
	// feedbackReadTimeout: see Config.FeedbackReadTimeout.
	feedbackReadTimeout time.Duration
	log                 *slog.Logger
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
		// A timeout or an abort, not a bad shape: 408, so the app sends the
		// same body again. The app treats 400 as final.
		writeError(w, http.StatusRequestTimeout, "read_failed", "the body was not received in full")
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
	// A 12 MiB upload on a slow phone link can take longer than the server's
	// 2-minute timeouts.
	rc := http.NewResponseController(w)
	deadline := time.Now().Add(s.feedbackReadTimeout)
	if err := rc.SetReadDeadline(deadline); err != nil {
		s.log.Warn("feedback read deadline not set", "error", err)
	}
	if err := rc.SetWriteDeadline(deadline.Add(planeRequestTimeout + time.Minute)); err != nil {
		s.log.Warn("feedback write deadline not set", "error", err)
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
	// The screenshot goes to a temp file first, and gets its name only once
	// the row is stored, so a refused or failed insert replaces no file.
	var tmpScreenshot string
	if in.Screenshot != nil {
		// in.ID is a checked UUID, so it is safe as a file name.
		path := filepath.Join(s.screenshotDir, in.ID+".png")
		tmp, err := writeTempFile(s.screenshotDir, in.Screenshot)
		if err != nil {
			s.log.Error("screenshot write failed", "feedback_id", in.ID, "error", err)
			writeError(w, http.StatusInternalServerError, "store_failed", "the screenshot was not stored")
			return
		}
		defer os.Remove(tmp) // no effect after the rename
		tmpScreenshot = tmp
		row.ScreenshotPath = &path
	}
	inserted, err := s.store.InsertFeedback(ctx, row)
	if err != nil {
		s.log.Error("feedback insert failed", "feedback_id", in.ID, "error", err)
		writeError(w, http.StatusInternalServerError, "store_failed", "the feedback was not stored")
		return
	}
	if inserted && row.ScreenshotPath != nil {
		if err := os.Rename(tmpScreenshot, *row.ScreenshotPath); err != nil {
			s.log.Error("screenshot rename failed, the row keeps no screenshot", "feedback_id", in.ID, "error", err)
			if err := s.store.ClearFeedbackScreenshot(context.WithoutCancel(ctx), in.ID); err != nil {
				s.log.Error("screenshot path not cleared", "feedback_id", in.ID, "error", err)
			}
			row.ScreenshotPath = nil
		}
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

// writeTempFile writes data to a new hidden file in dir and gives its path.
func writeTempFile(dir string, data []byte) (string, error) {
	tmp, err := os.CreateTemp(dir, ".upload-*")
	if err != nil {
		return "", err
	}
	fail := func(err error) (string, error) {
		_ = tmp.Close()
		_ = os.Remove(tmp.Name())
		return "", err
	}
	if _, err := tmp.Write(data); err != nil {
		return fail(err)
	}
	if err := tmp.Chmod(0o640); err != nil {
		return fail(err)
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmp.Name())
		return "", err
	}
	return tmp.Name(), nil
}
