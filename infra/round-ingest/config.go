package main

import (
	"errors"
	"fmt"
	"os"
	"sort"
	"strings"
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
	// PlaneUsers limits which users' feedback becomes a Plane issue. Empty
	// means every allowed user. Feedback from other users is stored only.
	PlaneUsers map[string]bool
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

func loadConfigFromEnv() (Config, error) { return loadConfig(os.Getenv) }
