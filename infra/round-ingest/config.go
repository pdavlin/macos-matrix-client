package main

import (
	"errors"
	"fmt"
	"os"
	"sort"
	"strings"
	"time"
)

// Config comes from the environment (on the box: /etc/round-ingest/env,
// read by the systemd unit). env.example lists every variable.
type Config struct {
	ListenAddr    string
	DatabaseURL   string
	AllowedUsers  map[string]bool
	SynapseURL    string
	ScreenshotDir string

	// PlaneIssuesURL is <PLANE_BASE_URL>/workspaces/<ws>/projects/<id>/issues/.
	PlaneIssuesURL         string
	PlaneProjectIdentifier string
	PlaneAPIKey            string
	PlaneStateID           string
	PlaneLabelID           string
	// PlaneUsers lists the users whose feedback becomes a Plane issue.
	// Feedback from other users is stored only. Empty or missing means no
	// user (fail closed).
	PlaneUsers map[string]bool
	// FeedbackReadTimeout is the time a feedback upload may take (12 MiB
	// on a slow phone link). Other requests have the server's 2 minutes.
	FeedbackReadTimeout time.Duration
}

func loadConfig(getenv func(string) string) (Config, error) {
	get := func(key, fallback string) string {
		if v := strings.TrimSpace(getenv(key)); v != "" {
			return v
		}
		return fallback
	}
	c := Config{
		ListenAddr:             get("LISTEN_ADDR", "127.0.0.1:8090"),
		DatabaseURL:            get("DATABASE_URL", ""),
		AllowedUsers:           userSet(get("ALLOWED_USERS", "")),
		SynapseURL:             strings.TrimRight(get("SYNAPSE_URL", "http://127.0.0.1:8008"), "/"),
		ScreenshotDir:          get("SCREENSHOT_DIR", "/var/lib/round-ingest/screenshots"),
		PlaneProjectIdentifier: get("PLANE_PROJECT_IDENTIFIER", "MATRIX"),
		PlaneAPIKey:            get("PLANE_API_KEY", ""),
		PlaneStateID:           get("PLANE_STATE_ID", ""),
		PlaneLabelID:           get("PLANE_LABEL_ID", ""),
		PlaneUsers:             userSet(get("PLANE_USERS", "")),
	}
	var err error
	var missing []string
	for key, value := range map[string]string{
		"DATABASE_URL":     c.DatabaseURL,
		"ALLOWED_USERS":    get("ALLOWED_USERS", ""),
		"PLANE_BASE_URL":   get("PLANE_BASE_URL", ""),
		"PLANE_WORKSPACE":  get("PLANE_WORKSPACE", ""),
		"PLANE_PROJECT_ID": get("PLANE_PROJECT_ID", ""),
		"PLANE_STATE_ID":   c.PlaneStateID,
		"PLANE_LABEL_ID":   c.PlaneLabelID,
	} {
		if value == "" {
			missing = append(missing, key)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		return Config{}, fmt.Errorf("missing environment variables: %s", strings.Join(missing, ", "))
	}
	c.PlaneIssuesURL = fmt.Sprintf("%s/workspaces/%s/projects/%s/issues/",
		strings.TrimRight(get("PLANE_BASE_URL", ""), "/"), get("PLANE_WORKSPACE", ""), get("PLANE_PROJECT_ID", ""))
	if len(c.AllowedUsers) == 0 {
		return Config{}, errors.New("ALLOWED_USERS has no user")
	}
	if c.FeedbackReadTimeout, err = parseDuration(get("FEEDBACK_READ_TIMEOUT", "10m")); err != nil {
		return Config{}, fmt.Errorf("FEEDBACK_READ_TIMEOUT: %w", err)
	}
	return c, nil
}

func userSet(list string) map[string]bool {
	set := map[string]bool{}
	for _, user := range strings.Split(list, ",") {
		if user = strings.TrimSpace(user); user != "" {
			set[user] = true
		}
	}
	return set
}

func parseDuration(value string) (time.Duration, error) {
	d, err := time.ParseDuration(value)
	if err == nil && d <= 0 {
		err = errors.New("must be more than 0")
	}
	return d, err
}

func loadConfigFromEnv() (Config, error) { return loadConfig(os.Getenv) }
