package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

type planeCall struct {
	method  string
	path    string
	headers http.Header
	body    planeIssueRequest
}

type fakePlane struct {
	server *httptest.Server
	mu     sync.Mutex
	calls  []planeCall
	reply  func(call planeCall) (int, string)
}

func newFakePlane(t *testing.T) *fakePlane {
	t.Helper()
	f := &fakePlane{reply: func(planeCall) (int, string) {
		return http.StatusCreated, `{"id":"5b0e4a52-0000-4000-8000-000000000001","sequence_id":412,"name":"x"}`
	}}
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		call := planeCall{method: r.Method, path: r.URL.Path, headers: r.Header.Clone()}
		_ = json.Unmarshal(raw, &call.body)
		f.mu.Lock()
		f.calls = append(f.calls, call)
		reply := f.reply
		f.mu.Unlock()
		status, body := reply(call)
		if status >= 300 && status < 400 {
			w.Header().Set("Location", "/api/v1/elsewhere/")
		}
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(f.server.Close)
	return f
}

func (f *fakePlane) client(key string) *PlaneClient {
	return newPlaneClient(Config{
		PlaneIssuesURL:         f.server.URL + "/api/v1/workspaces/ws/projects/p1/issues/",
		PlaneAPIKey:            key,
		PlaneStateID:           "state-todo",
		PlaneLabelID:           "label-feedback",
		PlaneProjectIdentifier: "MATRIX",
	})
}

func (f *fakePlane) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.calls)
}

func sampleRow() FeedbackRow {
	shot := "/var/lib/round-ingest/screenshots/" + uuidN(7) + ".png"
	return FeedbackRow{
		ID:     uuidN(7),
		UserID: testUser,
		DeviceInfo: DeviceInfo{
			DeviceID: "D1", Platform: "mac", AppVersion: "1.0", Build: "165", OSVersion: "27.2",
		},
		TS:   time.Date(2026, 12, 29, 15, 4, 5, 0, time.UTC),
		Text: "  <b>Send</b> & the composer jumps " + strings.Repeat("x", 100) + "\nsecond line\n\nnext paragraph",
		Context: map[string]json.RawMessage{
			"screen":  json.RawMessage(`"timeline"`),
			"room_id": json.RawMessage(`"!x:davlin.io"`),
			"count":   json.RawMessage(`3`),
		},
		RecentEvents:   []Event{{ID: uuidN(1), Name: "room.open"}, {ID: uuidN(2), Name: "room.close"}},
		ScreenshotPath: &shot,
	}
}

func TestPlaneRequestBody(t *testing.T) {
	plane := newFakePlane(t)
	created, err := plane.client("real-key").CreateIssue(context.Background(), sampleRow())
	if err != nil {
		t.Fatal(err)
	}
	if created.Issue != "MATRIX-412" || created.IssueID == nil || *created.IssueID != "5b0e4a52-0000-4000-8000-000000000001" {
		t.Fatalf("created %+v", created)
	}
	if plane.callCount() != 1 {
		t.Fatalf("calls %d", plane.callCount())
	}
	call := plane.calls[0]
	if call.method != http.MethodPost || call.path != "/api/v1/workspaces/ws/projects/p1/issues/" {
		t.Fatalf("%s %s", call.method, call.path)
	}
	if call.headers.Get("X-API-Key") != "real-key" || call.headers.Get("User-Agent") != "curl/8" ||
		call.headers.Get("Content-Type") != "application/json" {
		t.Fatalf("headers %v", call.headers)
	}
	body := call.body
	wantName := "Feedback (mac): <b>Send</b> & the composer jumps " + strings.Repeat("x", 80-len("<b>Send</b> & the composer jumps "))
	if body.Name != wantName {
		t.Fatalf("name %q, want %q", body.Name, wantName)
	}
	if body.State != "state-todo" || len(body.Labels) != 1 || body.Labels[0] != "label-feedback" {
		t.Fatalf("state %q labels %v", body.State, body.Labels)
	}
	if body.ExternalID != uuidN(7) || body.ExternalSource != "round-ingest" {
		t.Fatalf("external %q %q", body.ExternalID, body.ExternalSource)
	}
	html := body.DescriptionHTML
	for _, want := range []string{
		"<p>&lt;b&gt;Send&lt;/b&gt; &amp; the composer jumps",
		"<br>second line</p><p>next paragraph</p>",
		"<li>platform: mac</li>",
		"<li>app version: 1.0 (build 165)</li>",
		"<li>OS: 27.2</li>",
		"<li>time: 2026-12-29T15:04:05Z</li>",
		"<li><code>count</code>: 3</li><li><code>room_id</code>: !x:davlin.io</li><li><code>screen</code>: timeline</li>",
		"<code>/var/lib/round-ingest/screenshots/" + uuidN(7) + ".png</code>",
		"recent events: 2, in round_analytics.feedback id <code>" + uuidN(7) + "</code>",
	} {
		if !strings.Contains(html, want) {
			t.Errorf("description has no %q:\n%s", want, html)
		}
	}
	if strings.Contains(html, "<b>") || strings.Contains(html, "room.open") {
		t.Errorf("description is not escaped or has the recent events:\n%s", html)
	}
}

func TestIssueNameCutIsRuneSafe(t *testing.T) {
	row := sampleRow()
	row.Platform = "ios"
	row.Text = "\n\n" + strings.Repeat("é", 90)
	if got := issueName(row); got != "Feedback (ios): "+strings.Repeat("é", 80) {
		t.Fatalf("got %q", got)
	}
}

func TestPlaneNotConfiguredSendsNothing(t *testing.T) {
	plane := newFakePlane(t)
	for _, key := range []string{"", "__ORCHESTRATOR_INSTALLS__"} {
		_, err := plane.client(key).CreateIssue(context.Background(), sampleRow())
		if err != errPlaneNotConfigured {
			t.Fatalf("key %q: %v", key, err)
		}
	}
	if plane.callCount() != 0 {
		t.Fatal("a request went to Plane with no key")
	}
}

func TestPlaneErrorsAndOddReplies(t *testing.T) {
	plane := newFakePlane(t)
	client := plane.client("k")
	plane.reply = func(planeCall) (int, string) { return http.StatusUnauthorized, `{"detail":"bad key"}` }
	if _, err := client.CreateIssue(context.Background(), sampleRow()); err == nil || !strings.Contains(err.Error(), "401") {
		t.Fatalf("401: %v", err)
	}
	// A redirect is not followed: it is a failure, so the row retries.
	plane.reply = func(planeCall) (int, string) { return http.StatusMovedPermanently, `` }
	if _, err := client.CreateIssue(context.Background(), sampleRow()); err == nil || !strings.Contains(err.Error(), "301") {
		t.Fatalf("301: %v", err)
	}
	// A 2xx with no issue id is a failure that retries (the retry gets the
	// 409 for the external id if the issue does exist).
	for _, reply := range []string{`not json`, `{}`, `{"id":"../x","sequence_id":1}`} {
		plane.reply = func(planeCall) (int, string) { return http.StatusCreated, reply }
		if created, err := client.CreateIssue(context.Background(), sampleRow()); err == nil {
			t.Fatalf("2xx %s: %+v", reply, created)
		}
	}
	// A 2xx with an id and no sequence id keeps the UUID.
	plane.reply = func(planeCall) (int, string) { return http.StatusCreated, `{"id":"` + uuidN(5) + `"}` }
	if created, err := client.CreateIssue(context.Background(), sampleRow()); err != nil || created.Issue != uuidN(5) {
		t.Fatalf("2xx with no sequence id: %+v %v", created, err)
	}

	// A 409 for the external id (the shape verified on the real Plane)
	// gives the issue that already exists.
	existing := uuidN(77)
	plane.reply = func(call planeCall) (int, string) {
		if call.method == http.MethodGet {
			return http.StatusOK, `{"id":"` + existing + `","sequence_id":77}`
		}
		return http.StatusConflict, `{"error":"Issue with the same external id and external source already exists","id":"` + existing + `"}`
	}
	created, err := client.CreateIssue(context.Background(), sampleRow())
	if err != nil || created.Issue != "MATRIX-77" || *created.IssueID != existing {
		t.Fatalf("409: %+v %v", created, err)
	}
	if last := plane.calls[len(plane.calls)-1]; last.path != "/api/v1/workspaces/ws/projects/p1/issues/"+existing+"/" {
		t.Fatalf("409 lookup path %s", last.path)
	}
	// The lookup fails: the issue exists, so keep its UUID.
	plane.reply = func(call planeCall) (int, string) {
		if call.method == http.MethodGet {
			return http.StatusInternalServerError, ``
		}
		return http.StatusConflict, `{"id":"` + existing + `"}`
	}
	if created, err := client.CreateIssue(context.Background(), sampleRow()); err != nil || created.Issue != existing {
		t.Fatalf("409, failed lookup: %+v %v", created, err)
	}
	// A 409 id that is not a UUID never goes into a URL.
	before := plane.callCount()
	plane.reply = func(planeCall) (int, string) { return http.StatusConflict, `{"id":"../../admin"}` }
	if _, err := client.CreateIssue(context.Background(), sampleRow()); err == nil {
		t.Fatal("409 with a bad id was accepted")
	}
	if plane.callCount() != before+1 {
		t.Fatal("a 409 with a bad id made a lookup")
	}
}

func TestEmptyPlaneUsersSendsNothing(t *testing.T) {
	store := newMemStore()
	creator := &fakeCreator{}
	p := newFeedbackProcessor(store, creator, nil, discardLogger())
	_, _ = store.InsertFeedback(context.Background(), sampleRow())
	p.RetryPending(context.Background(), time.Time{})
	if _, err := p.Process(context.Background(), sampleRow().ID); err != nil {
		t.Fatal(err)
	}
	if creator.callCount() != 0 {
		t.Fatal("feedback went to Plane with no PLANE_USERS")
	}
}

func TestRetryDelay(t *testing.T) {
	want := []time.Duration{time.Minute, 2 * time.Minute, 4 * time.Minute, 8 * time.Minute,
		16 * time.Minute, 32 * time.Minute, time.Hour, time.Hour}
	for i, w := range want {
		if got := retryDelay(i + 1); got != w {
			t.Errorf("attempt %d: %v, want %v", i+1, got, w)
		}
	}
	if retryDelay(1000) != time.Hour {
		t.Error("no cap")
	}
}

func TestRetryLoopRule(t *testing.T) {
	store := newMemStore()
	creator := &fakeCreator{fail: true}
	p := newFeedbackProcessor(store, creator, map[string]bool{testUser: true}, discardLogger())
	now := time.Date(2026, 12, 29, 12, 0, 0, 0, time.UTC)
	p.now = func() time.Time { return now }
	row := sampleRow()
	row.NextAttemptAt = now
	if _, err := store.InsertFeedback(context.Background(), row); err != nil {
		t.Fatal(err)
	}

	p.RetryPending(context.Background(), now)
	got := store.feedback[row.ID]
	if creator.callCount() != 1 || got.PlaneAttempts != 1 || !got.NextAttemptAt.Equal(now.Add(time.Minute)) {
		t.Fatalf("after attempt 1: calls %d, %+v", creator.callCount(), got)
	}
	// Not due yet: no call.
	p.RetryPending(context.Background(), now.Add(59*time.Second))
	if creator.callCount() != 1 {
		t.Fatal("a row that is not due was sent")
	}
	now = now.Add(time.Minute)
	p.RetryPending(context.Background(), now)
	got = store.feedback[row.ID]
	if creator.callCount() != 2 || !got.NextAttemptAt.Equal(now.Add(2*time.Minute)) {
		t.Fatalf("after attempt 2: calls %d, next %v", creator.callCount(), got.NextAttemptAt)
	}
	// The start-up pass sends every pending row, due or not.
	creator.fail = false
	p.RetryPending(context.Background(), time.Time{})
	got = store.feedback[row.ID]
	if got.PlaneIssue == nil || *got.PlaneIssue != "MATRIX-1" || got.LastError != nil {
		t.Fatalf("after the start-up pass: %+v", got)
	}
	// Done rows are not sent again.
	p.RetryPending(context.Background(), time.Time{})
	if creator.callCount() != 3 {
		t.Fatalf("calls %d, want 3", creator.callCount())
	}
}

func TestRetryLoopSkipsNonPlaneUsers(t *testing.T) {
	store := newMemStore()
	creator := &fakeCreator{}
	p := newFeedbackProcessor(store, creator, map[string]bool{testUser: true}, discardLogger())
	dev := sampleRow()
	dev.UserID = testDev
	_, _ = store.InsertFeedback(context.Background(), dev)
	p.RetryPending(context.Background(), time.Time{})
	if creator.callCount() != 0 {
		t.Fatal("dev feedback went to Plane")
	}
}

func TestProcessRunsOneRowAtATime(t *testing.T) {
	store := newMemStore()
	creator := &fakeCreator{}
	p := newFeedbackProcessor(store, creator, map[string]bool{testUser: true}, discardLogger())
	row := sampleRow()
	_, _ = store.InsertFeedback(context.Background(), row)
	var wg sync.WaitGroup
	for range 20 {
		wg.Go(func() { _, _ = p.Process(context.Background(), row.ID) })
	}
	wg.Wait()
	if creator.callCount() != 1 {
		t.Fatalf("Plane calls = %d, want 1", creator.callCount())
	}
}
