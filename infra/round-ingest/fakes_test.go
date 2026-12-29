package main

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"sort"
	"strconv"
	"sync"
	"time"
)

func discardLogger() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// memStore is an in-memory Store with the same id rules as the SQL.
type memStore struct {
	mu       sync.Mutex
	failNext bool // the next InsertFeedback fails
	events   map[string]Event
	users    map[string]string
	feedback map[string]FeedbackRow
	order    []string
}

func newMemStore() *memStore {
	return &memStore{events: map[string]Event{}, users: map[string]string{}, feedback: map[string]FeedbackRow{}}
}

func (m *memStore) Ping(context.Context) error { return nil }

func (m *memStore) InsertEvents(_ context.Context, user string, _ DeviceInfo, events []Event) (int, int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	accepted := 0
	for _, event := range events {
		if _, ok := m.events[event.ID]; ok {
			continue
		}
		m.events[event.ID] = event
		m.users[event.ID] = user
		accepted++
	}
	return accepted, len(events) - accepted, nil
}

func (m *memStore) InsertFeedback(_ context.Context, row FeedbackRow) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.failNext {
		m.failNext = false
		return false, errors.New("insert failed")
	}
	if _, ok := m.feedback[row.ID]; ok {
		return false, nil
	}
	row.ReceivedAt = time.Now()
	m.feedback[row.ID] = row
	m.order = append(m.order, row.ID)
	return true, nil
}

func (m *memStore) GetFeedback(_ context.Context, id string) (FeedbackRow, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	row, ok := m.feedback[id]
	if !ok {
		return FeedbackRow{}, errNotFound
	}
	return row, nil
}

func (m *memStore) PendingFeedback(_ context.Context, dueBy time.Time, users []string) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var ids []string
	for _, id := range m.order {
		row := m.feedback[id]
		if row.PlaneIssue != nil {
			continue
		}
		if !dueBy.IsZero() && row.NextAttemptAt.After(dueBy) {
			continue
		}
		i := sort.SearchStrings(users, row.UserID)
		if i == len(users) || users[i] != row.UserID {
			continue
		}
		ids = append(ids, id)
	}
	return ids, nil
}

func (m *memStore) MarkFeedbackIssue(_ context.Context, id, issue string, issueID *string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	row := m.feedback[id]
	row.PlaneIssue = &issue
	row.PlaneIssueID = issueID
	row.PlaneAttempts++
	row.LastError = nil
	m.feedback[id] = row
	return nil
}

func (m *memStore) MarkFeedbackFailure(_ context.Context, id, lastError string, next time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	row := m.feedback[id]
	row.PlaneAttempts++
	row.LastError = &lastError
	row.NextAttemptAt = next
	m.feedback[id] = row
	return nil
}

func (m *memStore) ClearFeedbackScreenshot(_ context.Context, id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	row := m.feedback[id]
	row.ScreenshotPath = nil
	m.feedback[id] = row
	return nil
}

func (m *memStore) ApplyRetention(context.Context, time.Time) (int64, int64, error) {
	return 0, 0, nil
}

// fakeAuth maps tokens to users and allows the users in allowed.
type fakeAuth struct {
	tokens  map[string]string
	allowed map[string]bool
}

func (f fakeAuth) Authenticate(_ context.Context, authorization string) (string, error) {
	token, ok := bearerToken(authorization)
	if !ok {
		return "", errNoToken
	}
	user, ok := f.tokens[token]
	if !ok {
		return "", errBadToken
	}
	if !f.allowed[user] {
		return user, errNotAllowed
	}
	return user, nil
}

// fakeCreator is an issueCreator that fails while fail is true.
type fakeCreator struct {
	mu    sync.Mutex
	calls int
	fail  bool
	next  int
}

func (f *fakeCreator) CreateIssue(context.Context, FeedbackRow) (CreatedIssue, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls++
	if f.fail {
		return CreatedIssue{}, errPlaneNotConfigured
	}
	f.next++
	id := "plane-uuid"
	return CreatedIssue{Issue: "MATRIX-" + strconv.Itoa(f.next), IssueID: &id}, nil
}

func (f *fakeCreator) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.calls
}
