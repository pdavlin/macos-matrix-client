package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"
)

var errNotFound = errors.New("not found")

// FeedbackRow is a row of the feedback table.
type FeedbackRow struct {
	ID     string
	UserID string
	DeviceInfo
	TS             time.Time
	Text           string
	Context        map[string]json.RawMessage
	RecentEvents   []Event
	ScreenshotPath *string
	PlaneIssue     *string
	PlaneIssueID   *string
	PlaneAttempts  int
	LastError      *string
	NextAttemptAt  time.Time
	ReceivedAt     time.Time
}

// Store is the database. postgresStore is the real one; the tests use a fake.
type Store interface {
	Ping(ctx context.Context) error
	// InsertEvents stores the events in one transaction. An event whose id is
	// already stored is a duplicate.
	InsertEvents(ctx context.Context, user string, device DeviceInfo, events []Event) (accepted, duplicates int, err error)
	// InsertFeedback stores the row if no row has its id, and reports whether
	// it did.
	InsertFeedback(ctx context.Context, row FeedbackRow) (bool, error)
	GetFeedback(ctx context.Context, id string) (FeedbackRow, error)
	// PendingFeedback gives the ids of rows with no Plane issue, oldest first.
	// If dueBy is not zero, only rows with next_attempt_at <= dueBy. If users
	// is not empty, only rows of those users.
	PendingFeedback(ctx context.Context, dueBy time.Time, users []string) ([]string, error)
	MarkFeedbackIssue(ctx context.Context, id, issue string, issueID *string) error
	MarkFeedbackFailure(ctx context.Context, id, lastError string, nextAttempt time.Time) error
	DeleteEventsBefore(ctx context.Context, before time.Time) (int64, error)
}
