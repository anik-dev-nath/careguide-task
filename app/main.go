// Command hello-devops is the small HTTP service this assessment ships:
// a JSON greeting, a health probe and Prometheus metrics.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Set at build time with -ldflags "-X main.version=...". It describes the
// build, not the environment, so it is not read from the env.
var version = "dev"

func main() {
	if len(os.Args) > 1 {
		if os.Args[1] != "healthcheck" {
			fmt.Fprintf(os.Stderr, "unknown argument %q, expected no arguments or \"healthcheck\"\n", os.Args[1])
			os.Exit(1)
		}
		os.Exit(runHealthcheck())
	}

	cfg, err := loadConfig()
	if err != nil {
		newLogger(os.Stdout, slog.LevelInfo, "unknown").Error("invalid configuration", "error", err.Error())
		os.Exit(1)
	}

	log := newLogger(os.Stdout, cfg.logLevel, cfg.env)

	ln, err := net.Listen("tcp", net.JoinHostPort("", strconv.Itoa(cfg.port)))
	if err != nil {
		log.Error("listen failed", "error", err.Error())
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	if err := run(ctx, cfg, log, ln); err != nil {
		log.Error("server failed", "error", err.Error())
		os.Exit(1)
	}
	log.Info("shutdown complete")
}

func run(ctx context.Context, cfg config, log *slog.Logger, ln net.Listener) error {
	s := newServer(cfg, log)
	srv := &http.Server{
		Handler:           s.handler(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	errCh := make(chan error, 1)
	go func() {
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
		}
	}()
	log.Info("server listening", "addr", ln.Addr().String(), "error_rate", cfg.errorRate)

	select {
	case err := <-errCh:
		return err
	case <-ctx.Done():
	}

	// Fail readiness first so a load balancer stops sending new requests
	// while the in-flight ones drain.
	s.ready.Store(false)
	log.Info("shutdown started", "timeout", cfg.shutdownTimeout.String())

	shutdownCtx, cancel := context.WithTimeout(context.Background(), cfg.shutdownTimeout)
	defer cancel()
	return srv.Shutdown(shutdownCtx)
}

// runHealthcheck backs the container HEALTHCHECK. The distroless runtime
// image has no shell and no curl, so the binary probes itself.
func runHealthcheck() int {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	url := "http://127.0.0.1:" + envOr("PORT", "8080") + "/health"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return 1
	}

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return 1
	}
	defer func() { _ = resp.Body.Close() }()

	if resp.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

func newLogger(w io.Writer, level slog.Level, env string) *slog.Logger {
	h := slog.NewJSONHandler(w, &slog.HandlerOptions{
		Level: level,
		ReplaceAttr: func(_ []string, a slog.Attr) slog.Attr {
			if a.Key == slog.LevelKey {
				a.Value = slog.StringValue(strings.ToLower(a.Value.String()))
			}
			return a
		},
	})
	return slog.New(h).With("env", env, "version", version)
}
