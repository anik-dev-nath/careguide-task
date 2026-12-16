package main

import (
	"fmt"
	"log/slog"
	"os"
	"strconv"
	"time"
)

type config struct {
	port            int
	logLevel        slog.Level
	env             string
	shutdownTimeout time.Duration
	errorRate       float64
}

var logLevels = map[string]slog.Level{
	"debug": slog.LevelDebug,
	"info":  slog.LevelInfo,
	"warn":  slog.LevelWarn,
	"error": slog.LevelError,
}

func loadConfig() (config, error) {
	portStr := envOr("PORT", "8080")
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return config{}, fmt.Errorf("PORT must be an integer between 1 and 65535, got %q", portStr)
	}

	levelStr := envOr("LOG_LEVEL", "info")
	level, ok := logLevels[levelStr]
	if !ok {
		return config{}, fmt.Errorf("LOG_LEVEL must be one of debug, info, warn, error, got %q", levelStr)
	}

	timeoutStr := envOr("SHUTDOWN_TIMEOUT", "10s")
	timeout, err := time.ParseDuration(timeoutStr)
	if err != nil || timeout <= 0 {
		return config{}, fmt.Errorf("SHUTDOWN_TIMEOUT must be a positive Go duration, got %q", timeoutStr)
	}

	rateStr := envOr("ERROR_RATE", "0")
	rate, err := strconv.ParseFloat(rateStr, 64)
	if err != nil || rate < 0 || rate > 1 {
		return config{}, fmt.Errorf("ERROR_RATE must be a number between 0 and 1, got %q", rateStr)
	}

	return config{
		port:            port,
		logLevel:        level,
		env:             envOr("APP_ENV", "local"),
		shutdownTimeout: timeout,
		errorRate:       rate,
	}, nil
}

func envOr(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok && v != "" {
		return v
	}
	return fallback
}
