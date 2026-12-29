package main

import (
	"strings"
	"testing"
)

func TestLoadConfig(t *testing.T) {
	env := map[string]string{
		"DATABASE_URL":     "postgres:///x",
		"ALLOWED_USERS":    " @patrick:davlin.io , @dev:davlin.io,",
		"PLANE_BASE_URL":   "https://plane.example/api/v1/",
		"PLANE_WORKSPACE":  "ws",
		"PLANE_PROJECT_ID": "p1",
		"PLANE_STATE_ID":   "s",
		"PLANE_LABEL_ID":   "l",
	}
	c, err := loadConfig(func(k string) string { return env[k] })
	if err != nil {
		t.Fatal(err)
	}
	if c.PlaneIssuesURL != "https://plane.example/api/v1/workspaces/ws/projects/p1/issues/" {
		t.Fatalf("issues URL %q", c.PlaneIssuesURL)
	}
	if len(c.AllowedUsers) != 2 || !c.AllowedUsers[testDev] || c.ListenAddr != "127.0.0.1:8090" || len(c.PlaneUsers) != 0 {
		t.Fatalf("config %+v", c)
	}
	if c.FeedbackReadTimeout.Minutes() != 10 {
		t.Fatalf("feedback read timeout %v", c.FeedbackReadTimeout)
	}
	env["FEEDBACK_READ_TIMEOUT"] = "0s"
	if _, err := loadConfig(func(k string) string { return env[k] }); err == nil {
		t.Fatal("a 0 timeout was accepted")
	}
	delete(env, "FEEDBACK_READ_TIMEOUT")
	delete(env, "PLANE_LABEL_ID")
	delete(env, "DATABASE_URL")
	_, err = loadConfig(func(k string) string { return env[k] })
	if err == nil || !strings.Contains(err.Error(), "DATABASE_URL, PLANE_LABEL_ID") {
		t.Fatalf("missing: %v", err)
	}
}
