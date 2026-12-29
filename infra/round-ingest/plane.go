package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"log/slog"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
)

// errPlaneNotConfigured: the key is empty or still the placeholder, so no
// request goes to Plane. The row stays pending, and the start-up retry sends
// it when the service restarts with the real key.
var errPlaneNotConfigured = errors.New("the Plane API key is not installed")

const (
	planeExternalSource = "round-ingest"
	planeRequestTimeout = 15 * time.Second
	retryBaseDelay      = time.Minute
	retryMaxDelay       = time.Hour
	retryTick           = 30 * time.Second
	issueNameMaxChars   = 80
)

// PlaneClient creates issues with the Plane REST API.
type PlaneClient struct {
	issuesURL  string
	apiKey     string
	stateID    string
	labelID    string
	identifier string
	http       *http.Client
}

func newPlaneClient(c Config) *PlaneClient {
	return &PlaneClient{
		issuesURL:  c.PlaneIssuesURL,
		apiKey:     c.PlaneAPIKey,
		stateID:    c.PlaneStateID,
		labelID:    c.PlaneLabelID,
		identifier: c.PlaneProjectIdentifier,
		http: &http.Client{
			Timeout: planeRequestTimeout,
			// A redirect is a failure that retries. Followed, a 301 on the
			// POST becomes a GET that returns 200, and the row would be marked
			// done with no issue.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}

func (c *PlaneClient) configured() bool {
	return c.apiKey != "" && !strings.HasPrefix(c.apiKey, "__")
}

type planeIssueRequest struct {
	Name            string   `json:"name"`
	DescriptionHTML string   `json:"description_html"`
	State           string   `json:"state"`
	Labels          []string `json:"labels"`
	// Plane refuses a second issue with the same external id and source
	// (409), so a crash between the create and the database update cannot
	// make a second ticket.
	ExternalID     string `json:"external_id"`
	ExternalSource string `json:"external_source"`
}

type planeIssueReply struct {
	ID         string          `json:"id"`
	SequenceID json.RawMessage `json:"sequence_id"`
}

// CreatedIssue is the result of a create. Issue is "MATRIX-NNN" when the
// reply gave the sequence id, else the Plane issue UUID.
type CreatedIssue struct {
	Issue   string
	IssueID *string
}

func (c *PlaneClient) issueRequest(row FeedbackRow) planeIssueRequest {
	return planeIssueRequest{
		Name:            issueName(row),
		DescriptionHTML: issueDescription(row),
		State:           c.stateID,
		Labels:          []string{c.labelID},
		ExternalID:      row.ID,
		ExternalSource:  planeExternalSource,
	}
}

func (c *PlaneClient) CreateIssue(ctx context.Context, row FeedbackRow) (CreatedIssue, error) {
	if !c.configured() {
		return CreatedIssue{}, errPlaneNotConfigured
	}
	body, err := json.Marshal(c.issueRequest(row))
	if err != nil {
		return CreatedIssue{}, err
	}
	status, reply, err := c.do(ctx, http.MethodPost, c.issuesURL, body)
	if err != nil {
		return CreatedIssue{}, err
	}
	switch {
	case status >= 200 && status < 300:
		// A 2xx with no issue id is a failure that retries. If the issue
		// does exist, the retry gets the 409 for the external id, which names
		// it, so no second ticket is made.
		created, ok := c.createdIssue(reply)
		if !ok {
			return CreatedIssue{}, fmt.Errorf("plane replied %d with no issue id: %s", status, truncate(string(reply), 300))
		}
		return created, nil
	case status == http.StatusConflict:
		return c.existingIssue(ctx, reply)
	default:
		return CreatedIssue{}, fmt.Errorf("plane replied %d: %s", status, truncate(string(reply), 300))
	}
}

// existingIssue handles the 409 for a known external id: the reply names
// the issue that already exists.
func (c *PlaneClient) existingIssue(ctx context.Context, reply []byte) (CreatedIssue, error) {
	var conflict struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(reply, &conflict); err != nil || !uuidPattern.MatchString(conflict.ID) {
		return CreatedIssue{}, fmt.Errorf("plane replied 409 with no issue id: %s", truncate(string(reply), 300))
	}
	id := strings.ToLower(conflict.ID)
	status, body, err := c.do(ctx, http.MethodGet, c.issuesURL+id+"/", nil)
	if err == nil && status == http.StatusOK {
		if created, ok := c.createdIssue(body); ok {
			return created, nil
		}
	}
	// The issue exists, but its number could not be read: keep its UUID.
	return CreatedIssue{Issue: id, IssueID: &id}, nil
}

// createdIssue reads an issue reply. ok is false if it has no issue UUID.
func (c *PlaneClient) createdIssue(reply []byte) (CreatedIssue, bool) {
	var parsed planeIssueReply
	if err := json.Unmarshal(reply, &parsed); err != nil || !uuidPattern.MatchString(parsed.ID) {
		return CreatedIssue{}, false
	}
	id := strings.ToLower(parsed.ID)
	if sequence, err := strconv.Atoi(strings.Trim(string(parsed.SequenceID), `"`)); err == nil && sequence > 0 {
		return CreatedIssue{Issue: fmt.Sprintf("%s-%d", c.identifier, sequence), IssueID: &id}, true
	}
	return CreatedIssue{Issue: id, IssueID: &id}, true
}

func (c *PlaneClient) do(ctx context.Context, method, url string, body []byte) (int, []byte, error) {
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, url, reader)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("X-API-Key", c.apiKey)
	// MATRIX-329: Plane is called with a curl user agent.
	req.Header.Set("User-Agent", "curl/8")
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return 0, nil, fmt.Errorf("plane request failed: %w", err)
	}
	defer resp.Body.Close()
	reply, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return 0, nil, fmt.Errorf("plane reply could not be read: %w", err)
	}
	return resp.StatusCode, reply, nil
}

func issueName(row FeedbackRow) string {
	first := ""
	for _, line := range strings.Split(row.Text, "\n") {
		if line = strings.TrimSpace(line); line != "" {
			first = line
			break
		}
	}
	if runes := []rune(first); len(runes) > issueNameMaxChars {
		first = strings.TrimSpace(string(runes[:issueNameMaxChars]))
	}
	return fmt.Sprintf("Feedback (%s): %s", row.Platform, first)
}

func issueDescription(row FeedbackRow) string {
	var b strings.Builder
	esc := html.EscapeString
	for _, paragraph := range strings.Split(strings.ReplaceAll(row.Text, "\r\n", "\n"), "\n\n") {
		if paragraph = strings.TrimSpace(paragraph); paragraph == "" {
			continue
		}
		b.WriteString("<p>")
		b.WriteString(strings.ReplaceAll(esc(paragraph), "\n", "<br>"))
		b.WriteString("</p>")
	}
	b.WriteString("<ul>")
	item := func(label, value string) {
		fmt.Fprintf(&b, "<li>%s: %s</li>", esc(label), esc(value))
	}
	item("platform", row.Platform)
	item("app version", fmt.Sprintf("%s (build %s)", row.AppVersion, row.Build))
	item("OS", row.OSVersion)
	item("device", row.DeviceID)
	item("user", row.UserID)
	item("time", row.TS.UTC().Format(time.RFC3339))
	b.WriteString("</ul>")
	if len(row.Context) > 0 {
		b.WriteString("<p>Context:</p><ul>")
		keys := make([]string, 0, len(row.Context))
		for key := range row.Context {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		for _, key := range keys {
			fmt.Fprintf(&b, "<li><code>%s</code>: %s</li>", esc(key), esc(contextValue(row.Context[key])))
		}
		b.WriteString("</ul>")
	}
	if row.ScreenshotPath != nil {
		fmt.Fprintf(&b, "<p>Screenshot on davlin-matrix: <code>%s</code></p>", esc(*row.ScreenshotPath))
	}
	fmt.Fprintf(&b, "<p>recent events: %d, in round_analytics.feedback id <code>%s</code></p>", len(row.RecentEvents), esc(row.ID))
	return b.String()
}

func contextValue(raw json.RawMessage) string {
	var s string
	if err := json.Unmarshal(raw, &s); err == nil {
		return s
	}
	return string(raw)
}

func truncate(s string, n int) string {
	if runes := []rune(s); len(runes) > n {
		return string(runes[:n]) + "…"
	}
	return s
}

// retryDelay is the wait after the n-th failed attempt: 1 min, doubled each
// time, at most 1 h.
func retryDelay(attempts int) time.Duration {
	delay := retryBaseDelay
	for i := 1; i < attempts && delay < retryMaxDelay; i++ {
		delay *= 2
	}
	return min(delay, retryMaxDelay)
}

// issueCreator is the part of PlaneClient that FeedbackProcessor uses.
type issueCreator interface {
	CreateIssue(ctx context.Context, row FeedbackRow) (CreatedIssue, error)
}

// FeedbackProcessor makes the Plane issue for a stored feedback row. The
// POST handler and the retry loop both go through Process, which runs one
// row at a time, so one feedback never gets two issues from this process.
type FeedbackProcessor struct {
	store      Store
	plane      issueCreator
	planeUsers []string
	now        func() time.Time
	log        *slog.Logger
	sem        chan struct{}
}

func newFeedbackProcessor(store Store, plane issueCreator, planeUsers map[string]bool, log *slog.Logger) *FeedbackProcessor {
	users := make([]string, 0, len(planeUsers))
	for user := range planeUsers {
		users = append(users, user)
	}
	sort.Strings(users)
	return &FeedbackProcessor{store: store, plane: plane, planeUsers: users, now: time.Now, log: log, sem: make(chan struct{}, 1)}
}

// sendsToPlane is false for every user if PLANE_USERS is empty.
func (p *FeedbackProcessor) sendsToPlane(user string) bool {
	for _, u := range p.planeUsers {
		if u == user {
			return true
		}
	}
	return false
}

// Process creates the Plane issue for the row if it has none, and gives the
// row as it is afterwards.
func (p *FeedbackProcessor) Process(ctx context.Context, id string) (FeedbackRow, error) {
	select {
	case p.sem <- struct{}{}:
	case <-ctx.Done():
		return FeedbackRow{}, ctx.Err()
	}
	defer func() { <-p.sem }()

	row, err := p.store.GetFeedback(ctx, id)
	if err != nil {
		return FeedbackRow{}, err
	}
	if row.PlaneIssue != nil || !p.sendsToPlane(row.UserID) {
		return row, nil
	}
	created, err := p.plane.CreateIssue(ctx, row)
	if err != nil {
		attempts := row.PlaneAttempts + 1
		next := p.now().Add(retryDelay(attempts))
		// Use a fresh context: the request context can be done by now.
		markCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if markErr := p.store.MarkFeedbackFailure(markCtx, id, truncate(err.Error(), 500), next); markErr != nil {
			return row, markErr
		}
		p.log.Warn("plane issue not created", "feedback_id", id, "attempts", attempts, "next_attempt", next, "error", err)
		message := err.Error()
		row.LastError = &message
		row.PlaneAttempts = attempts
		row.NextAttemptAt = next
		return row, nil
	}
	markCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := p.store.MarkFeedbackIssue(markCtx, id, created.Issue, created.IssueID); err != nil {
		p.log.Error("plane issue created but not saved", "feedback_id", id, "issue", created.Issue, "error", err)
		return row, err
	}
	p.log.Info("plane issue created", "feedback_id", id, "issue", created.Issue)
	row.PlaneIssue = &created.Issue
	row.PlaneIssueID = created.IssueID
	row.LastError = nil
	return row, nil
}

// RetryPending sends every pending row (all of them if dueBy is zero, else
// the rows that are due).
func (p *FeedbackProcessor) RetryPending(ctx context.Context, dueBy time.Time) {
	if len(p.planeUsers) == 0 {
		return
	}
	ids, err := p.store.PendingFeedback(ctx, dueBy, p.planeUsers)
	if err != nil {
		p.log.Error("pending feedback query failed", "error", err)
		return
	}
	for _, id := range ids {
		if ctx.Err() != nil {
			return
		}
		attemptCtx, cancel := context.WithTimeout(ctx, planeRequestTimeout+5*time.Second)
		if _, err := p.Process(attemptCtx, id); err != nil {
			p.log.Error("feedback retry failed", "feedback_id", id, "error", err)
		}
		cancel()
	}
}

// RunRetries sends all pending rows at start, then the due rows every 30 s.
func (p *FeedbackProcessor) RunRetries(ctx context.Context) {
	p.RetryPending(ctx, time.Time{})
	ticker := time.NewTicker(retryTick)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			p.RetryPending(ctx, p.now())
		}
	}
}
