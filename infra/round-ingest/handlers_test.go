package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type testEnv struct {
	server  *Server
	store   *memStore
	creator *fakeCreator
	handler http.Handler
	dir     string
}

var bothPlaneUsers = map[string]bool{testUser: true, testDev: true}

func newTestEnv(t *testing.T, planeUsers map[string]bool) *testEnv {
	t.Helper()
	store := newMemStore()
	creator := &fakeCreator{}
	dir := t.TempDir()
	server := &Server{
		auth: fakeAuth{
			tokens:  map[string]string{"patrick": testUser, "dev": testDev, "other": testOther},
			allowed: map[string]bool{testUser: true, testDev: true},
		},
		store:               store,
		feedback:            newFeedbackProcessor(store, creator, planeUsers, discardLogger()),
		screenshotDir:       dir,
		feedbackReadTimeout: time.Minute,
		log:                 discardLogger(),
	}
	return &testEnv{server: server, store: store, creator: creator, handler: server.routes(), dir: dir}
}

func (e *testEnv) post(t *testing.T, path, token string, body []byte) (int, map[string]any) {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	e.handler.ServeHTTP(rec, req)
	var reply map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &reply)
	return rec.Code, reply
}

func uuidN(n int) string { return fmt.Sprintf("00000000-0000-4000-8000-%012d", n) }

func eventJSON(n int, name, props string) string {
	return fmt.Sprintf(`{"id":%q,"ts":1767000000000,"session_id":%q,"name":%q,"props":%s}`,
		uuidN(n), uuidN(9999), name, props)
}

func batchJSON(events ...string) []byte {
	return []byte(`{"device_id":"D1","platform":"mac","app_version":"1.0","build":"165","os_version":"27.2","events":[` +
		strings.Join(events, ",") + `]}`)
}

func TestHealthNeedsNoAuth(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	rec := httptest.NewRecorder()
	env.handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/round/v1/health", nil))
	if rec.Code != http.StatusOK || strings.TrimSpace(rec.Body.String()) != `{"ok":true}` {
		t.Fatalf("got %d %s", rec.Code, rec.Body.String())
	}
}

func TestEventsAuth(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	body := batchJSON(eventJSON(1, "room.open", `{}`))
	if code, _ := env.post(t, "/round/v1/events", "", body); code != http.StatusUnauthorized {
		t.Fatalf("no token: %d", code)
	}
	if code, _ := env.post(t, "/round/v1/events", "wrong", body); code != http.StatusUnauthorized {
		t.Fatalf("bad token: %d", code)
	}
	if code, _ := env.post(t, "/round/v1/events", "other", body); code != http.StatusForbidden {
		t.Fatalf("user not allowed: %d", code)
	}
	if len(env.store.events) != 0 {
		t.Fatal("a refused call stored events")
	}
}

func TestEventsIdempotent(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	body := batchJSON(
		eventJSON(1, "room.open", `{"room_id":"!x:davlin.io","source":"sidebar","load_ms":120}`),
		eventJSON(2, "composer.send", `{"length":12,"has_reply":false,"thread_id":null}`),
	)
	code, reply := env.post(t, "/round/v1/events", "patrick", body)
	if code != http.StatusOK || reply["accepted"] != 2.0 || reply["duplicates"] != 0.0 {
		t.Fatalf("first: %d %v", code, reply)
	}
	code, reply = env.post(t, "/round/v1/events", "patrick", body)
	if code != http.StatusOK || reply["accepted"] != 0.0 || reply["duplicates"] != 2.0 {
		t.Fatalf("repeat: %d %v", code, reply)
	}
	// A repeated id inside one batch is a duplicate too, and upper-case ids
	// are the same id.
	lower := strings.Replace(eventJSON(3, "room.open", `{}`), uuidN(3), "abcdef00-0000-4000-8000-00000000000a", 1)
	upper := strings.Replace(eventJSON(3, "room.open", `{}`), uuidN(3), "ABCDEF00-0000-4000-8000-00000000000A", 1)
	code, reply = env.post(t, "/round/v1/events", "patrick", batchJSON(lower, upper))
	if code != http.StatusOK || reply["accepted"] != 1.0 || reply["duplicates"] != 1.0 {
		t.Fatalf("in-batch repeat: %d %v", code, reply)
	}
	if env.store.users[uuidN(1)] != testUser {
		t.Fatal("the event does not record its user")
	}
}

func TestEventsSchema(t *testing.T) {
	long := strings.Repeat("é", maxPropStringLen)
	cases := []struct {
		name string
		body []byte
		want int
	}{
		{"good", batchJSON(eventJSON(1, "room.open", `{"s":"`+long+`"}`)), http.StatusOK},
		{"empty batch", batchJSON(), http.StatusOK},
		{"string too long", batchJSON(eventJSON(1, "room.open", `{"s":"`+long+`x"}`)), http.StatusBadRequest},
		{"nested object", batchJSON(eventJSON(1, "room.open", `{"a":{"b":1}}`)), http.StatusBadRequest},
		{"array value", batchJSON(eventJSON(1, "room.open", `{"a":[1]}`)), http.StatusBadRequest},
		{"props not object", batchJSON(eventJSON(1, "room.open", `[1]`)), http.StatusBadRequest},
		{"bad key", batchJSON(eventJSON(1, "room.open", `{"Room":1}`)), http.StatusBadRequest},
		{"NUL in string", batchJSON(eventJSON(1, "room.open", `{"a":"x\u0000"}`)), http.StatusBadRequest},
		{"one word name", batchJSON(eventJSON(1, "room", `{}`)), http.StatusBadRequest},
		{"upper-case name", batchJSON(eventJSON(1, "Room.open", `{}`)), http.StatusBadRequest},
		{"name with dash", batchJSON(eventJSON(1, "room.open-x", `{}`)), http.StatusBadRequest},
		{"name too long", batchJSON(eventJSON(1, "a."+strings.Repeat("b", 63), `{}`)), http.StatusBadRequest},
		{"bad platform", bytes.Replace(batchJSON(eventJSON(1, "room.open", `{}`)), []byte(`"mac"`), []byte(`"linux"`), 1), http.StatusBadRequest},
		{"no events", []byte(`{"device_id":"D1","platform":"mac","app_version":"1","build":"1","os_version":"1"}`), http.StatusBadRequest},
		{"bad id", []byte(strings.Replace(string(batchJSON(eventJSON(1, "room.open", `{}`))), uuidN(1), "../../etc", 1)), http.StatusBadRequest},
		{"float ts", []byte(strings.Replace(string(batchJSON(eventJSON(1, "room.open", `{}`))), "1767000000000", "1767000000000.5", 1)), http.StatusBadRequest},
		{"string ts", []byte(strings.Replace(string(batchJSON(eventJSON(1, "room.open", `{}`))), "1767000000000", `"1767000000000"`, 1)), http.StatusBadRequest},
		{"not JSON", []byte(`{`), http.StatusBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := newTestEnv(t, bothPlaneUsers)
			code, reply := env.post(t, "/round/v1/events", "patrick", tc.body)
			if code != tc.want {
				t.Fatalf("got %d %v, want %d", code, reply, tc.want)
			}
		})
	}
	// The name rule accepts 64 chars and refuses 65.
	if !eventNamePattern.MatchString("a." + strings.Repeat("b", 62)) {
		t.Fatal("pattern")
	}
}

func TestEventsBadEventIsNamedAndBatchRefused(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	code, reply := env.post(t, "/round/v1/events", "patrick",
		batchJSON(eventJSON(1, "room.open", `{}`), eventJSON(2, "room.open", `{"a":{}}`)))
	if code != http.StatusBadRequest || reply["event_index"] != 1.0 || reply["event_id"] != uuidN(2) {
		t.Fatalf("got %d %v", code, reply)
	}
	if len(env.store.events) != 0 {
		t.Fatal("a refused batch stored events")
	}
}

func TestEventsBatchAndBodySize(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	events := make([]string, maxEventsPerBatch+1)
	for i := range events {
		events[i] = eventJSON(i, "room.open", `{}`)
	}
	if code, _ := env.post(t, "/round/v1/events", "patrick", batchJSON(events...)); code != http.StatusBadRequest {
		t.Fatalf("1001 events: %d", code)
	}
	if code, reply := env.post(t, "/round/v1/events", "patrick", batchJSON(events[:maxEventsPerBatch]...)); code != http.StatusOK || reply["accepted"] != 1000.0 {
		t.Fatalf("1000 events: %d %v", code, reply)
	}
	big := batchJSON(eventJSON(5000, "room.open", `{"pad":"`+strings.Repeat("x", maxEventsBody)+`"}`))
	if code, _ := env.post(t, "/round/v1/events", "patrick", big); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("big body: %d", code)
	}
	// A body with no Content-Length is cut at the limit.
	req := httptest.NewRequest(http.MethodPost, "/round/v1/events", struct{ *bytes.Reader }{bytes.NewReader(big)})
	req.ContentLength = -1
	req.Header.Set("Authorization", "Bearer patrick")
	rec := httptest.NewRecorder()
	env.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("chunked big body: %d", rec.Code)
	}
}

var testPNG = append([]byte(screenshotPNGHeader), []byte("rest of a png")...)

func feedbackJSON(id int, text string, screenshot []byte) []byte {
	body := map[string]any{
		"id": uuidN(id), "ts": 1767000000000, "device_id": "D1", "platform": "ios",
		"app_version": "1.0", "build": "165", "os_version": "27.2", "text": text,
		"context":       map[string]any{"room_id": "!x:davlin.io", "screen": "timeline"},
		"recent_events": []json.RawMessage{json.RawMessage(eventJSON(1, "room.open", `{}`))},
	}
	if screenshot != nil {
		body["screenshot_png_base64"] = base64.StdEncoding.EncodeToString(screenshot)
	}
	out, _ := json.Marshal(body)
	return out
}

func TestFeedbackCreatesIssueAndIsIdempotent(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	body := feedbackJSON(1, "The send button\nis too small", testPNG)
	code, reply := env.post(t, "/round/v1/feedback", "patrick", body)
	if code != http.StatusCreated || reply["issue"] != "MATRIX-1" {
		t.Fatalf("first: %d %v", code, reply)
	}
	code, reply = env.post(t, "/round/v1/feedback", "patrick", body)
	if code != http.StatusCreated || reply["issue"] != "MATRIX-1" {
		t.Fatalf("repeat: %d %v", code, reply)
	}
	if env.creator.callCount() != 1 {
		t.Fatalf("Plane calls = %d, want 1", env.creator.callCount())
	}
	row := env.store.feedback[uuidN(1)]
	want := filepath.Join(env.dir, uuidN(1)+".png")
	if row.ScreenshotPath == nil || *row.ScreenshotPath != want {
		t.Fatalf("screenshot path %v", row.ScreenshotPath)
	}
	if data, err := os.ReadFile(want); err != nil || !bytes.Equal(data, testPNG) {
		t.Fatalf("screenshot file: %v", err)
	}
	if row.UserID != testUser || len(row.RecentEvents) != 1 {
		t.Fatalf("row %+v", row)
	}
	// Another user cannot take the id.
	if code, _ := env.post(t, "/round/v1/feedback", "dev", body); code != http.StatusConflict {
		t.Fatalf("other user, same id: %d", code)
	}
}

func TestFeedbackQueuedWhenPlaneFails(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	env.creator.fail = true
	body := feedbackJSON(2, "it broke", nil)
	code, reply := env.post(t, "/round/v1/feedback", "patrick", body)
	if code != http.StatusAccepted || reply["queued"] != true {
		t.Fatalf("first: %d %v", code, reply)
	}
	code, reply = env.post(t, "/round/v1/feedback", "patrick", body)
	if code != http.StatusAccepted || reply["queued"] != true {
		t.Fatalf("repeat: %d %v", code, reply)
	}
	if env.creator.callCount() != 1 {
		t.Fatalf("a repeat post called Plane again: %d", env.creator.callCount())
	}
	row := env.store.feedback[uuidN(2)]
	if row.PlaneAttempts != 1 || row.LastError == nil || row.ScreenshotPath != nil {
		t.Fatalf("row %+v", row)
	}
}

type failingReader struct{}

func (failingReader) Read([]byte) (int, error) { return 0, errors.New("client went away") }

func TestBodyReadErrorIs408(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	for _, path := range []string{"/round/v1/events", "/round/v1/feedback"} {
		req := httptest.NewRequest(http.MethodPost, path, failingReader{})
		req.Header.Set("Authorization", "Bearer patrick")
		rec := httptest.NewRecorder()
		env.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusRequestTimeout {
			t.Fatalf("%s: %d", path, rec.Code)
		}
	}
}

func screenshotFiles(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	return names
}

func TestScreenshotOnlyAfterTheInsert(t *testing.T) {
	env := newTestEnv(t, bothPlaneUsers)
	// A failed insert leaves no file, not even a temp file.
	env.store.failNext = true
	if code, _ := env.post(t, "/round/v1/feedback", "patrick", feedbackJSON(8, "x", testPNG)); code != http.StatusInternalServerError {
		t.Fatalf("failed insert: %d", code)
	}
	if files := screenshotFiles(t, env.dir); len(files) != 0 {
		t.Fatalf("files after a failed insert: %v", files)
	}
	// A post from another user with a used id (409) replaces nothing.
	if code, _ := env.post(t, "/round/v1/feedback", "patrick", feedbackJSON(8, "x", testPNG)); code != http.StatusCreated {
		t.Fatalf("first: %d", code)
	}
	other := append([]byte(screenshotPNGHeader), []byte("another picture")...)
	if code, _ := env.post(t, "/round/v1/feedback", "dev", feedbackJSON(8, "x", other)); code != http.StatusConflict {
		t.Fatalf("other user: %d", code)
	}
	data, err := os.ReadFile(filepath.Join(env.dir, uuidN(8)+".png"))
	if err != nil || !bytes.Equal(data, testPNG) {
		t.Fatalf("the screenshot was replaced: %v", err)
	}
	if files := screenshotFiles(t, env.dir); len(files) != 1 {
		t.Fatalf("files: %v", files)
	}
}

func TestFeedbackFromNonPlaneUserIsStoredOnly(t *testing.T) {
	env := newTestEnv(t, map[string]bool{testUser: true})
	code, reply := env.post(t, "/round/v1/feedback", "dev", feedbackJSON(3, "dev test", nil))
	if code != http.StatusAccepted || reply["queued"] != false {
		t.Fatalf("got %d %v", code, reply)
	}
	if env.creator.callCount() != 0 {
		t.Fatal("dev feedback went to Plane")
	}
	if _, ok := env.store.feedback[uuidN(3)]; !ok {
		t.Fatal("dev feedback was not stored")
	}
}

func TestFeedbackSchema(t *testing.T) {
	notPNG := []byte("GIF89a....")
	cases := []struct {
		name string
		body []byte
		want int
	}{
		{"empty text", feedbackJSON(1, "", nil), http.StatusBadRequest},
		{"blank text", feedbackJSON(1, " \n ", nil), http.StatusBadRequest},
		{"text at limit", feedbackJSON(1, strings.Repeat("ü", maxFeedbackTextLen), nil), http.StatusCreated},
		{"text too long", feedbackJSON(1, strings.Repeat("a", maxFeedbackTextLen+1), nil), http.StatusBadRequest},
		{"not a PNG", feedbackJSON(1, "x", notPNG), http.StatusBadRequest},
		{"PNG too big", feedbackJSON(1, "x", append(append([]byte{}, testPNG...), make([]byte, maxScreenshotBytes)...)), http.StatusBadRequest},
		{"nested context", bytes.Replace(feedbackJSON(1, "x", nil), []byte(`"screen":"timeline"`), []byte(`"screen":{"a":1}`), 1), http.StatusBadRequest},
		{"bad recent event", bytes.Replace(feedbackJSON(1, "x", nil), []byte(`"room.open"`), []byte(`"room"`), 1), http.StatusBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := newTestEnv(t, bothPlaneUsers)
			if code, reply := env.post(t, "/round/v1/feedback", "patrick", tc.body); code != tc.want {
				t.Fatalf("got %d %v, want %d", code, reply, tc.want)
			}
		})
	}
	env := newTestEnv(t, bothPlaneUsers)
	many := make([]json.RawMessage, maxRecentEvents+1)
	for i := range many {
		many[i] = json.RawMessage(eventJSON(i, "room.open", `{}`))
	}
	var body map[string]any
	_ = json.Unmarshal(feedbackJSON(1, "x", nil), &body)
	body["recent_events"] = many
	raw, _ := json.Marshal(body)
	if code, _ := env.post(t, "/round/v1/feedback", "patrick", raw); code != http.StatusBadRequest {
		t.Fatalf("201 recent events: %d", code)
	}
	if code, _ := env.post(t, "/round/v1/feedback", "patrick", make([]byte, maxFeedbackBody+1)); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("big body: %d", code)
	}
}
