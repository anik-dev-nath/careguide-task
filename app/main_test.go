package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net"
	"strconv"
	"testing"
	"time"
)

func TestRunServesThenShutsDownCleanly(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	t.Setenv("PORT", strconv.Itoa(ln.Addr().(*net.TCPAddr).Port))
	t.Setenv("SHUTDOWN_TIMEOUT", "2s")

	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- run(ctx, cfg, slog.New(slog.NewJSONHandler(io.Discard, nil)), ln)
	}()

	if !eventually(t, func() bool { return runHealthcheck() == 0 }) {
		cancel()
		t.Fatal("server never became healthy")
	}

	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("run returned %v, want nil", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("run did not return after the context was cancelled")
	}

	if code := runHealthcheck(); code != 1 {
		t.Errorf("healthcheck after shutdown = %d, want 1", code)
	}
}

func TestRunFailsOnClosedListener(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	if err := ln.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}

	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}

	if err := run(context.Background(), cfg, slog.New(slog.NewJSONHandler(io.Discard, nil)), ln); err == nil {
		t.Error("run returned nil, want an error from the closed listener")
	}
}

func TestLoggerFormat(t *testing.T) {
	var buf bytes.Buffer
	newLogger(&buf, slog.LevelInfo, "staging").Warn("something happened")

	var line map[string]any
	if err := json.Unmarshal(buf.Bytes(), &line); err != nil {
		t.Fatalf("log line is not JSON: %v", err)
	}

	if line["level"] != "warn" {
		t.Errorf("level = %v, want warn", line["level"])
	}
	if line["env"] != "staging" {
		t.Errorf("env = %v, want staging", line["env"])
	}
	if line["version"] != version {
		t.Errorf("version = %v, want %s", line["version"], version)
	}
}

func TestLoggerRespectsLevel(t *testing.T) {
	var buf bytes.Buffer
	newLogger(&buf, slog.LevelInfo, "local").Debug("not emitted")

	if buf.Len() != 0 {
		t.Errorf("debug line was emitted at info level: %s", buf.String())
	}
}

func eventually(t *testing.T, cond func() bool) bool {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if cond() {
			return true
		}
		time.Sleep(20 * time.Millisecond)
	}
	return false
}
