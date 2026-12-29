package main

import (
	"context"
	"encoding/json"
	"os"
	"testing"
	"time"
)

// TestPostgresStore runs against a real, empty database. It is skipped
// unless ROUND_INGEST_TEST_DATABASE_URL is set. Never point it at
// round_analytics: it writes and deletes rows.
func TestPostgresStore(t *testing.T) {
	url := os.Getenv("ROUND_INGEST_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("ROUND_INGEST_TEST_DATABASE_URL is not set")
	}
	ctx := context.Background()
	store, err := openPostgres(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	for range 2 { // the second run applies nothing
		if err := store.migrate(ctx); err != nil {
			t.Fatal(err)
		}
	}

	device := DeviceInfo{DeviceID: "D1", Platform: "mac", AppVersion: "1.0", Build: "165", OSVersion: "27.2"}
	old := time.Now().Add(-401 * 24 * time.Hour).UnixMilli() // a client ts: retention ignores it
	events := []Event{
		{ID: uuidN(1), TS: time.Now().UnixMilli(), SessionID: uuidN(9), Name: "room.open",
			Props: map[string]json.RawMessage{"room_id": json.RawMessage(`"!x:davlin.io"`), "load_ms": json.RawMessage(`120`)}},
		{ID: uuidN(2), TS: old, SessionID: uuidN(9), Name: "room.close", Props: map[string]json.RawMessage{}},
		{ID: uuidN(1), TS: time.Now().UnixMilli(), SessionID: uuidN(9), Name: "room.open", Props: map[string]json.RawMessage{}},
	}
	accepted, duplicates, err := store.InsertEvents(ctx, testDev, device, events)
	if err != nil || accepted != 2 || duplicates != 1 {
		t.Fatalf("insert: %d %d %v", accepted, duplicates, err)
	}
	accepted, duplicates, err = store.InsertEvents(ctx, testDev, device, events[:2])
	if err != nil || accepted != 0 || duplicates != 2 {
		t.Fatalf("repeat: %d %d %v", accepted, duplicates, err)
	}

	row := sampleRow()
	row.UserID = testDev
	row.NextAttemptAt = time.Now().Add(-time.Second)
	inserted, err := store.InsertFeedback(ctx, row)
	if err != nil || !inserted {
		t.Fatalf("feedback insert: %v %v", inserted, err)
	}
	if inserted, _ := store.InsertFeedback(ctx, row); inserted {
		t.Fatal("a repeat feedback was inserted")
	}
	got, err := store.GetFeedback(ctx, row.ID)
	if err != nil || got.Text != row.Text || len(got.RecentEvents) != 2 || string(got.Context["count"]) != "3" {
		t.Fatalf("get: %+v %v", got, err)
	}
	if _, err := store.GetFeedback(ctx, uuidN(404)); err != errNotFound {
		t.Fatalf("missing row: %v", err)
	}
	ids, err := store.PendingFeedback(ctx, time.Now(), []string{testDev})
	if err != nil || len(ids) != 1 || ids[0] != row.ID {
		t.Fatalf("pending: %v %v", ids, err)
	}
	if ids, _ := store.PendingFeedback(ctx, time.Now(), []string{testUser}); len(ids) != 0 {
		t.Fatalf("pending for another user: %v", ids)
	}
	next := time.Now().Add(time.Hour)
	if err := store.MarkFeedbackFailure(ctx, row.ID, "plane down", next); err != nil {
		t.Fatal(err)
	}
	if ids, _ := store.PendingFeedback(ctx, time.Now(), []string{testDev}); len(ids) != 0 {
		t.Fatalf("a row that is not due is pending: %v", ids)
	}
	if ids, _ := store.PendingFeedback(ctx, time.Time{}, nil); len(ids) != 0 {
		t.Fatalf("no users must give no rows: %v", ids)
	}
	if ids, _ := store.PendingFeedback(ctx, time.Time{}, []string{testDev}); len(ids) != 1 {
		t.Fatalf("the start-up pass does not see the row: %v", ids)
	}
	issueID := "plane-uuid"
	if err := store.MarkFeedbackIssue(ctx, row.ID, "MATRIX-1", &issueID); err != nil {
		t.Fatal(err)
	}
	got, _ = store.GetFeedback(ctx, row.ID)
	if got.PlaneIssue == nil || *got.PlaneIssue != "MATRIX-1" || got.PlaneAttempts != 2 || got.LastError != nil {
		t.Fatalf("after the issue: %+v", got)
	}
	if ids, _ := store.PendingFeedback(ctx, time.Time{}, []string{testDev}); len(ids) != 0 {
		t.Fatalf("a done row is pending: %v", ids)
	}

	// Retention goes by received_at: back-date one event and the feedback row.
	if _, err := store.pool.Exec(ctx, "UPDATE events SET received_at = now() - interval '401 days' WHERE id = $1", uuidN(2)); err != nil {
		t.Fatal(err)
	}
	if _, err := store.pool.Exec(ctx, "UPDATE feedback SET received_at = now() - interval '401 days' WHERE id = $1", row.ID); err != nil {
		t.Fatal(err)
	}
	deleted, cleared, err := store.ApplyRetention(ctx, time.Now().Add(-eventRetention))
	if err != nil || deleted != 1 || cleared != 1 {
		t.Fatalf("retention: %d %d %v", deleted, cleared, err)
	}
	got, _ = store.GetFeedback(ctx, row.ID)
	if len(got.RecentEvents) != 0 || got.Text != row.Text || got.PlaneIssue == nil {
		t.Fatalf("after retention: %+v", got)
	}
	if err := store.ClearFeedbackScreenshot(ctx, row.ID); err != nil {
		t.Fatal(err)
	}
	if got, _ = store.GetFeedback(ctx, row.ID); got.ScreenshotPath != nil {
		t.Fatal("screenshot path not cleared")
	}
	var connect bool
	if err := store.pool.QueryRow(ctx, "SELECT has_database_privilege('public', current_database(), 'CONNECT')").Scan(&connect); err != nil || connect {
		t.Fatalf("PUBLIC can connect: %v %v", connect, err)
	}
}
