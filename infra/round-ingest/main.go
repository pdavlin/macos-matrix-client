// round-ingest receives Round's usage events and in-app feedback
// (MATRIX-329), stores them in the round_analytics database, and makes a
// Plane issue for each feedback. See README.md.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"
)

const (
	eventRetention  = 400 * 24 * time.Hour
	retentionPeriod = 24 * time.Hour
	// A feedback post holds its temp file for at most the read timeout plus
	// the insert, so an older one was left by a crash.
	staleUploadAge = time.Hour
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(log); err != nil {
		log.Error("round-ingest stopped", "error", err)
		os.Exit(1)
	}
}

func run(log *slog.Logger) error {
	config, err := loadConfigFromEnv()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	store, err := openPostgres(ctx, config.DatabaseURL)
	if err != nil {
		return err
	}
	defer store.Close()
	if err := store.migrate(ctx); err != nil {
		return err
	}
	if err := os.MkdirAll(config.ScreenshotDir, 0o750); err != nil {
		return err
	}
	if removed, err := removeStaleUploads(config.ScreenshotDir, time.Now().Add(-staleUploadAge)); err != nil {
		log.Error("stale upload cleanup failed", "error", err)
	} else if removed > 0 {
		log.Info("removed stale upload temp files", "removed", removed)
	}

	plane := newPlaneClient(config)
	logStartupWarnings(log, config, plane)
	processor := newFeedbackProcessor(store, plane, config.PlaneUsers, log)
	server := &Server{
		auth:                newOpenIDAuthenticator(config.SynapseURL, config.AllowedUsers),
		store:               store,
		feedback:            processor,
		screenshotDir:       config.ScreenshotDir,
		feedbackReadTimeout: config.FeedbackReadTimeout,
		log:                 log,
	}

	go processor.RunRetries(ctx)
	go runRetention(ctx, store, log)

	httpServer := &http.Server{
		Addr:              config.ListenAddr,
		Handler:           server.routes(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       2 * time.Minute,
		WriteTimeout:      2 * time.Minute,
		IdleTimeout:       2 * time.Minute,
	}
	serveErr := make(chan error, 1)
	go func() { serveErr <- httpServer.ListenAndServe() }()
	log.Info("round-ingest listening", "addr", config.ListenAddr, "allowed_users", len(config.AllowedUsers))

	select {
	case err := <-serveErr:
		return err
	case <-ctx.Done():
	}
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	if err := httpServer.Shutdown(shutdownCtx); err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

// logStartupWarnings names the settings that keep feedback out of Plane.
func logStartupWarnings(log *slog.Logger, config Config, plane *PlaneClient) {
	if !plane.configured() {
		log.Warn("PLANE_API_KEY is not installed: feedback is stored and waits for the key")
	}
	if len(config.PlaneUsers) == 0 {
		log.Warn("PLANE_USERS is empty: feedback is stored and no user's feedback goes to Plane")
	}
}

// removeStaleUploads deletes the .upload-* temp files in dir that were last
// changed before the time, and gives how many it deleted.
func removeStaleUploads(dir string, before time.Time) (int, error) {
	paths, err := filepath.Glob(filepath.Join(dir, ".upload-*"))
	if err != nil {
		return 0, err
	}
	removed := 0
	for _, path := range paths {
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() || !info.ModTime().Before(before) {
			continue
		}
		if err := os.Remove(path); err == nil {
			removed++
		}
	}
	return removed, nil
}

// runRetention deletes events received more than 400 days ago, and empties
// recent_events of feedback rows of that age, at start and then daily.
func runRetention(ctx context.Context, store Store, log *slog.Logger) {
	ticker := time.NewTicker(retentionPeriod)
	defer ticker.Stop()
	for {
		events, feedback, err := store.ApplyRetention(ctx, time.Now().Add(-eventRetention))
		if err != nil {
			log.Error("retention failed", "error", err)
		} else if events > 0 || feedback > 0 {
			log.Info("retention applied", "deleted_events", events, "cleared_feedback", feedback)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
