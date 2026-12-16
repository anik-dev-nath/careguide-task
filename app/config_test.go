package main

import (
	"log/slog"
	"testing"
	"time"
)

func TestLoadConfigDefaults(t *testing.T) {
	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}

	if cfg.port != 8080 {
		t.Errorf("port = %d, want 8080", cfg.port)
	}
	if cfg.logLevel != slog.LevelInfo {
		t.Errorf("logLevel = %v, want info", cfg.logLevel)
	}
	if cfg.env != "local" {
		t.Errorf("env = %q, want local", cfg.env)
	}
	if cfg.shutdownTimeout != 10*time.Second {
		t.Errorf("shutdownTimeout = %v, want 10s", cfg.shutdownTimeout)
	}
	if cfg.errorRate != 0 {
		t.Errorf("errorRate = %v, want 0", cfg.errorRate)
	}
}

func TestLoadConfigFromEnv(t *testing.T) {
	t.Setenv("PORT", "9000")
	t.Setenv("LOG_LEVEL", "debug")
	t.Setenv("APP_ENV", "staging")
	t.Setenv("SHUTDOWN_TIMEOUT", "250ms")
	t.Setenv("ERROR_RATE", "0.25")

	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}

	if cfg.port != 9000 {
		t.Errorf("port = %d, want 9000", cfg.port)
	}
	if cfg.logLevel != slog.LevelDebug {
		t.Errorf("logLevel = %v, want debug", cfg.logLevel)
	}
	if cfg.env != "staging" {
		t.Errorf("env = %q, want staging", cfg.env)
	}
	if cfg.shutdownTimeout != 250*time.Millisecond {
		t.Errorf("shutdownTimeout = %v, want 250ms", cfg.shutdownTimeout)
	}
	if cfg.errorRate != 0.25 {
		t.Errorf("errorRate = %v, want 0.25", cfg.errorRate)
	}
}

func TestLoadConfigRejectsBadValues(t *testing.T) {
	tests := []struct {
		name  string
		key   string
		value string
	}{
		{"port not a number", "PORT", "http"},
		{"port out of range", "PORT", "70000"},
		{"port zero", "PORT", "0"},
		{"unknown log level", "LOG_LEVEL", "verbose"},
		{"shutdown timeout without unit", "SHUTDOWN_TIMEOUT", "10"},
		{"negative shutdown timeout", "SHUTDOWN_TIMEOUT", "-5s"},
		{"error rate above one", "ERROR_RATE", "1.5"},
		{"error rate below zero", "ERROR_RATE", "-0.1"},
		{"error rate not a number", "ERROR_RATE", "half"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv(tc.key, tc.value)
			if _, err := loadConfig(); err == nil {
				t.Fatalf("%s=%s was accepted, want an error", tc.key, tc.value)
			}
		})
	}
}

func TestEnvOrFallsBackOnEmptyValue(t *testing.T) {
	t.Setenv("APP_ENV", "")
	if got := envOr("APP_ENV", "local"); got != "local" {
		t.Errorf("envOr = %q, want local", got)
	}
}
