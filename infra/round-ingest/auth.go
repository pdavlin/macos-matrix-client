package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// httpError is an error with the HTTP status and the errcode to send back.
type httpError struct {
	status int
	code   string
	msg    string
}

func (e *httpError) Error() string { return e.msg }

var (
	errNoToken     = &httpError{http.StatusUnauthorized, "missing_token", "no bearer token"}
	errBadToken    = &httpError{http.StatusUnauthorized, "bad_token", "the token is unknown or expired"}
	errNotAllowed  = &httpError{http.StatusForbidden, "not_allowed", "this user is not allowed"}
	errSynapseDown = &httpError{http.StatusServiceUnavailable, "synapse_unavailable", "the homeserver did not answer the token check"}
)

// Authenticator checks a Matrix OpenID token against Synapse
// (GET /_matrix/federation/v1/openid/userinfo) and the user allowlist.
type Authenticator interface {
	Authenticate(ctx context.Context, authorization string) (string, error)
}

type openIDAuthenticator struct {
	synapseURL string
	client     *http.Client
	allowed    map[string]bool
	ttl        time.Duration
	now        func() time.Time

	mu    sync.Mutex
	cache map[[sha256.Size]byte]cachedUser
}

type cachedUser struct {
	user    string
	expires time.Time
}

const (
	tokenCacheTTL = 10 * time.Minute
	// Synapse's OpenID tokens are short random strings. A longer bearer
	// is refused before it reaches Synapse.
	maxTokenLen = 256
)

func newOpenIDAuthenticator(synapseURL string, allowed map[string]bool) *openIDAuthenticator {
	return &openIDAuthenticator{
		synapseURL: synapseURL,
		client:     &http.Client{Timeout: 5 * time.Second},
		allowed:    allowed,
		ttl:        tokenCacheTTL,
		now:        time.Now,
		cache:      map[[sha256.Size]byte]cachedUser{},
	}
}

func bearerToken(authorization string) (string, bool) {
	scheme, token, ok := strings.Cut(strings.TrimSpace(authorization), " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") {
		return "", false
	}
	token = strings.TrimSpace(token)
	return token, token != ""
}

func (a *openIDAuthenticator) Authenticate(ctx context.Context, authorization string) (string, error) {
	token, ok := bearerToken(authorization)
	if !ok {
		return "", errNoToken
	}
	// The cache key is a hash, so the service keeps no token in memory longer
	// than one request.
	if len(token) > maxTokenLen {
		return "", errBadToken
	}
	key := sha256.Sum256([]byte(token))
	user, found := a.cached(key)
	if !found {
		var err error
		user, err = a.userInfo(ctx, token)
		if err != nil {
			return "", err
		}
		a.store(key, user)
	}
	if !a.allowed[user] {
		return user, errNotAllowed
	}
	return user, nil
}

func (a *openIDAuthenticator) cached(key [sha256.Size]byte) (string, bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	entry, ok := a.cache[key]
	if !ok {
		return "", false
	}
	if !a.now().Before(entry.expires) {
		delete(a.cache, key)
		return "", false
	}
	return entry.user, true
}

func (a *openIDAuthenticator) store(key [sha256.Size]byte, user string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	now := a.now()
	if len(a.cache) >= 256 {
		for k, entry := range a.cache {
			if !now.Before(entry.expires) {
				delete(a.cache, k)
			}
		}
	}
	a.cache[key] = cachedUser{user: user, expires: now.Add(a.ttl)}
}

func (a *openIDAuthenticator) userInfo(ctx context.Context, token string) (string, error) {
	endpoint := a.synapseURL + "/_matrix/federation/v1/openid/userinfo?access_token=" + url.QueryEscape(token)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return "", errSynapseDown
	}
	resp, err := a.client.Do(req)
	if err != nil {
		return "", errSynapseDown
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return "", errSynapseDown
	}
	switch {
	case resp.StatusCode == http.StatusOK:
		var info struct {
			Sub string `json:"sub"`
		}
		if err := json.Unmarshal(body, &info); err != nil || info.Sub == "" {
			return "", errSynapseDown
		}
		return info.Sub, nil
	case resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden:
		return "", errBadToken
	default:
		return "", errSynapseDown
	}
}

func asHTTPError(err error) (*httpError, bool) {
	var he *httpError
	ok := errors.As(err, &he)
	return he, ok
}
