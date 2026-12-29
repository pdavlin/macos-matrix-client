package main

import (
	"bytes"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRemoveStaleUploads(t *testing.T) {
	dir := t.TempDir()
	now := time.Now()
	write := func(name string, age time.Duration) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("x"), 0o640); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, now.Add(-age), now.Add(-age)); err != nil {
			t.Fatal(err)
		}
		return path
	}
	stale := write(".upload-old", 2*time.Hour)
	fresh := write(".upload-new", time.Minute)
	shot := write(uuidN(1)+".png", 48*time.Hour)

	removed, err := removeStaleUploads(dir, now.Add(-staleUploadAge))
	if err != nil || removed != 1 {
		t.Fatalf("removed %d, %v", removed, err)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatal("the stale temp file is still there")
	}
	for _, path := range []string{fresh, shot} {
		if _, err := os.Stat(path); err != nil {
			t.Fatalf("%s was removed", path)
		}
	}
}

func TestStartupWarnings(t *testing.T) {
	var out bytes.Buffer
	log := slog.New(slog.NewTextHandler(&out, nil))
	config := Config{PlaneAPIKey: "__ORCHESTRATOR_INSTALLS__"}
	logStartupWarnings(log, config, newPlaneClient(config))
	if !strings.Contains(out.String(), "PLANE_API_KEY is not installed") || !strings.Contains(out.String(), "PLANE_USERS is empty") {
		t.Fatalf("warnings: %s", out.String())
	}
	out.Reset()
	config = Config{PlaneAPIKey: "real", PlaneUsers: map[string]bool{testUser: true}}
	logStartupWarnings(log, config, newPlaneClient(config))
	if out.Len() != 0 {
		t.Fatalf("unexpected warnings: %s", out.String())
	}
}
