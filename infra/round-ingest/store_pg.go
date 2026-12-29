package main

import (
	"context"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

//go:embed migrations/*.sql
var migrationFiles embed.FS

type postgresStore struct {
	pool *pgxpool.Pool
}

func openPostgres(ctx context.Context, databaseURL string) (*postgresStore, error) {
	pool, err := pgxpool.New(ctx, databaseURL)
	if err != nil {
		return nil, err
	}
	return &postgresStore{pool: pool}, nil
}

func (s *postgresStore) Close() { s.pool.Close() }

// migrate applies the files in migrations/ that have not run yet, each in
// its own transaction, under an advisory lock.
func (s *postgresStore) migrate(ctx context.Context) error {
	conn, err := s.pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer conn.Release()
	const lockID = 329_001
	if _, err := conn.Exec(ctx, "SELECT pg_advisory_lock($1)", lockID); err != nil {
		return err
	}
	defer func() { _, _ = conn.Exec(context.Background(), "SELECT pg_advisory_unlock($1)", lockID) }()

	if _, err := conn.Exec(ctx, `CREATE TABLE IF NOT EXISTS schema_migrations (
		version integer PRIMARY KEY,
		name text NOT NULL,
		applied_at timestamptz NOT NULL DEFAULT now())`); err != nil {
		return err
	}
	names, err := fs.Glob(migrationFiles, "migrations/*.sql")
	if err != nil {
		return err
	}
	sort.Strings(names)
	for _, path := range names {
		name := strings.TrimPrefix(path, "migrations/")
		version, err := strconv.Atoi(strings.SplitN(name, "_", 2)[0])
		if err != nil {
			return fmt.Errorf("migration %s: the name must start with a number", name)
		}
		var applied bool
		if err := conn.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM schema_migrations WHERE version = $1)", version).Scan(&applied); err != nil {
			return err
		}
		if applied {
			continue
		}
		sql, err := migrationFiles.ReadFile(path)
		if err != nil {
			return err
		}
		err = pgx.BeginFunc(ctx, conn, func(tx pgx.Tx) error {
			if _, err := tx.Exec(ctx, string(sql)); err != nil {
				return err
			}
			_, err := tx.Exec(ctx, "INSERT INTO schema_migrations (version, name) VALUES ($1, $2)", version, name)
			return err
		})
		if err != nil {
			return fmt.Errorf("migration %s: %w", name, err)
		}
	}
	return nil
}

func (s *postgresStore) Ping(ctx context.Context) error { return s.pool.Ping(ctx) }

func (s *postgresStore) InsertEvents(ctx context.Context, user string, device DeviceInfo, events []Event) (int, int, error) {
	if len(events) == 0 {
		return 0, 0, nil
	}
	// Insert in id order, so two batches that share ids take their row locks
	// in the same order and cannot deadlock.
	events = slices.Clone(events)
	slices.SortFunc(events, func(a, b Event) int { return strings.Compare(a.ID, b.ID) })
	accepted := 0
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		batch := &pgx.Batch{}
		for _, event := range events {
			props, err := json.Marshal(event.Props)
			if err != nil {
				return err
			}
			batch.Queue(`INSERT INTO events
				(id, user_id, device_id, platform, app_version, build, os_version, session_id, name, ts, props)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
				ON CONFLICT (id) DO NOTHING`,
				event.ID, user, device.DeviceID, device.Platform, device.AppVersion, device.Build,
				device.OSVersion, event.SessionID, event.Name, millisToTime(event.TS), props)
		}
		results := tx.SendBatch(ctx, batch)
		for range events {
			tag, err := results.Exec()
			if err != nil {
				_ = results.Close()
				return err
			}
			accepted += int(tag.RowsAffected())
		}
		return results.Close()
	})
	if err != nil {
		return 0, 0, err
	}
	return accepted, len(events) - accepted, nil
}

func (s *postgresStore) InsertFeedback(ctx context.Context, row FeedbackRow) (bool, error) {
	contextJSON, err := json.Marshal(row.Context)
	if err != nil {
		return false, err
	}
	recent := row.RecentEvents
	if recent == nil {
		recent = []Event{}
	}
	recentJSON, err := json.Marshal(recent)
	if err != nil {
		return false, err
	}
	tag, err := s.pool.Exec(ctx, `INSERT INTO feedback
		(id, user_id, device_id, platform, app_version, build, os_version, ts, text, context,
		 recent_events, screenshot_path, next_attempt_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
		ON CONFLICT (id) DO NOTHING`,
		row.ID, row.UserID, row.DeviceID, row.Platform, row.AppVersion, row.Build, row.OSVersion,
		row.TS, row.Text, contextJSON, recentJSON, row.ScreenshotPath, row.NextAttemptAt)
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() == 1, nil
}

func (s *postgresStore) GetFeedback(ctx context.Context, id string) (FeedbackRow, error) {
	var row FeedbackRow
	var contextJSON, recentJSON []byte
	err := s.pool.QueryRow(ctx, `SELECT id::text, user_id, device_id, platform, app_version, build,
		os_version, ts, text, context, recent_events, screenshot_path, plane_issue, plane_issue_id,
		plane_attempts, last_error, next_attempt_at, received_at
		FROM feedback WHERE id = $1`, id).Scan(
		&row.ID, &row.UserID, &row.DeviceID, &row.Platform, &row.AppVersion, &row.Build,
		&row.OSVersion, &row.TS, &row.Text, &contextJSON, &recentJSON, &row.ScreenshotPath, &row.PlaneIssue,
		&row.PlaneIssueID, &row.PlaneAttempts, &row.LastError, &row.NextAttemptAt, &row.ReceivedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return FeedbackRow{}, errNotFound
	}
	if err != nil {
		return FeedbackRow{}, err
	}
	if err := json.Unmarshal(contextJSON, &row.Context); err != nil {
		return FeedbackRow{}, err
	}
	if err := json.Unmarshal(recentJSON, &row.RecentEvents); err != nil {
		return FeedbackRow{}, err
	}
	return row, nil
}

func (s *postgresStore) PendingFeedback(ctx context.Context, dueBy time.Time, users []string) ([]string, error) {
	if len(users) == 0 {
		return nil, nil
	}
	query := `SELECT id::text FROM feedback WHERE plane_issue IS NULL AND user_id = ANY($1)`
	args := []any{users}
	if !dueBy.IsZero() {
		args = append(args, dueBy)
		query += fmt.Sprintf(" AND next_attempt_at <= $%d", len(args))
	}
	query += " ORDER BY received_at LIMIT 100"
	rows, err := s.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

func (s *postgresStore) MarkFeedbackIssue(ctx context.Context, id, issue string, issueID *string) error {
	_, err := s.pool.Exec(ctx, `UPDATE feedback SET plane_issue = $2, plane_issue_id = $3,
		plane_attempts = plane_attempts + 1, last_error = NULL WHERE id = $1`, id, issue, issueID)
	return err
}

func (s *postgresStore) MarkFeedbackFailure(ctx context.Context, id, lastError string, nextAttempt time.Time) error {
	_, err := s.pool.Exec(ctx, `UPDATE feedback SET plane_attempts = plane_attempts + 1,
		last_error = $2, next_attempt_at = $3 WHERE id = $1`, id, lastError, nextAttempt)
	return err
}

func (s *postgresStore) ClearFeedbackScreenshot(ctx context.Context, id string) error {
	_, err := s.pool.Exec(ctx, "UPDATE feedback SET screenshot_path = NULL WHERE id = $1", id)
	return err
}

// ApplyRetention goes by received_at, the server's clock, not the client ts.
func (s *postgresStore) ApplyRetention(ctx context.Context, before time.Time) (int64, int64, error) {
	events, err := s.pool.Exec(ctx, "DELETE FROM events WHERE received_at < $1", before)
	if err != nil {
		return 0, 0, err
	}
	feedback, err := s.pool.Exec(ctx, `UPDATE feedback SET recent_events = '[]'::jsonb
		WHERE received_at < $1 AND recent_events <> '[]'::jsonb`, before)
	if err != nil {
		return events.RowsAffected(), 0, err
	}
	return events.RowsAffected(), feedback.RowsAffected(), nil
}
