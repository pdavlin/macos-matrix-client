package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const (
	testUser  = "@patrick:davlin.io"
	testDev   = "@dev:davlin.io"
	testOther = "@mallory:example.org"
)

type fakeSynapse struct {
	server *httptest.Server
	calls  atomic.Int32
	status atomic.Int32 // 0: normal
}

func newFakeSynapse(t *testing.T) *fakeSynapse {
	t.Helper()
	f := &fakeSynapse{}
	tokens := map[string]string{"good": testUser, "other": testOther, "a&b=c": testDev}
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.calls.Add(1)
		if r.URL.Path != "/_matrix/federation/v1/openid/userinfo" {
			http.NotFound(w, r)
			return
		}
		if status := f.status.Load(); status != 0 {
			w.WriteHeader(int(status))
			return
		}
		user, ok := tokens[r.URL.Query().Get("access_token")]
		if !ok {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"errcode":"M_UNKNOWN_TOKEN","error":"Access Token unknown or expired"}`))
			return
		}
		_, _ = w.Write([]byte(`{"sub":"` + user + `"}`))
	}))
	t.Cleanup(f.server.Close)
	return f
}

func newTestAuthenticator(f *fakeSynapse) (*openIDAuthenticator, *time.Time) {
	a := newOpenIDAuthenticator(f.server.URL, map[string]bool{testUser: true, testDev: true})
	now := time.Date(2026, 12, 29, 12, 0, 0, 0, time.UTC)
	a.now = func() time.Time { return now }
	return a, &now
}

func wantHTTPError(t *testing.T, err error, status int) {
	t.Helper()
	he, ok := asHTTPError(err)
	if !ok || he.status != status {
		t.Fatalf("got error %v, want HTTP status %d", err, status)
	}
}

func TestAuthGoodToken(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	user, err := a.Authenticate(context.Background(), "Bearer good")
	if err != nil || user != testUser {
		t.Fatalf("got %q, %v", user, err)
	}
}

func TestAuthBadAndMissingToken(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	_, err := a.Authenticate(context.Background(), "Bearer nope")
	wantHTTPError(t, err, http.StatusUnauthorized)
	for _, header := range []string{"", "Bearer", "Bearer   ", "Basic good", "good"} {
		_, err := a.Authenticate(context.Background(), header)
		wantHTTPError(t, err, http.StatusUnauthorized)
	}
	// A bad token is not cached: the next try asks Synapse again.
	before := synapse.calls.Load()
	_, _ = a.Authenticate(context.Background(), "Bearer nope")
	if synapse.calls.Load() != before+1 {
		t.Fatal("a bad token was cached")
	}
}

func TestAuthLongTokenNeverReachesSynapse(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	_, err := a.Authenticate(context.Background(), "Bearer "+strings.Repeat("x", maxTokenLen+1))
	wantHTTPError(t, err, http.StatusUnauthorized)
	if synapse.calls.Load() != 0 {
		t.Fatal("a long token was sent to Synapse")
	}
}

func TestAuthUserNotAllowed(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	_, err := a.Authenticate(context.Background(), "Bearer other")
	wantHTTPError(t, err, http.StatusForbidden)
}

func TestAuthTokenIsQueryEscaped(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	user, err := a.Authenticate(context.Background(), "Bearer a&b=c")
	if err != nil || user != testDev {
		t.Fatalf("got %q, %v", user, err)
	}
}

func TestAuthCacheTenMinutes(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, now := newTestAuthenticator(synapse)
	for range 3 {
		if _, err := a.Authenticate(context.Background(), "Bearer good"); err != nil {
			t.Fatal(err)
		}
	}
	if got := synapse.calls.Load(); got != 1 {
		t.Fatalf("Synapse calls = %d, want 1", got)
	}
	*now = now.Add(9*time.Minute + 59*time.Second)
	_, _ = a.Authenticate(context.Background(), "Bearer good")
	if got := synapse.calls.Load(); got != 1 {
		t.Fatalf("Synapse calls before 10 min = %d, want 1", got)
	}
	*now = now.Add(time.Second)
	_, _ = a.Authenticate(context.Background(), "Bearer good")
	if got := synapse.calls.Load(); got != 2 {
		t.Fatalf("Synapse calls at 10 min = %d, want 2", got)
	}
}

func TestAuthSynapseFailureIs503AndNotCached(t *testing.T) {
	synapse := newFakeSynapse(t)
	a, _ := newTestAuthenticator(synapse)
	synapse.status.Store(http.StatusBadGateway)
	_, err := a.Authenticate(context.Background(), "Bearer good")
	wantHTTPError(t, err, http.StatusServiceUnavailable)
	synapse.status.Store(0)
	if _, err := a.Authenticate(context.Background(), "Bearer good"); err != nil {
		t.Fatalf("after Synapse came back: %v", err)
	}

	down := newOpenIDAuthenticator("http://127.0.0.1:1", map[string]bool{testUser: true})
	_, err = down.Authenticate(context.Background(), "Bearer good")
	wantHTTPError(t, err, http.StatusServiceUnavailable)
}
