package main

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/prometheus/client_golang/prometheus/testutil"
)

func testServer(t *testing.T, env map[string]string) http.Handler {
	t.Helper()
	for k, v := range env {
		t.Setenv(k, v)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}
	return newServer(cfg, slog.New(slog.NewJSONHandler(io.Discard, nil))).handler()
}

func do(t *testing.T, h http.Handler, method, target string) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(method, target, nil))
	return rec
}

func TestEndpoints(t *testing.T) {
	h := testServer(t, nil)

	tests := []struct {
		name       string
		method     string
		target     string
		wantStatus int
		wantBody   string
	}{
		{"root", http.MethodGet, "/", http.StatusOK, `{"message":"Hello from DevOps Task!","status":"running","version":"dev"}`},
		{"health", http.MethodGet, "/health", http.StatusOK, `{"status":"ok"}`},
		{"unknown path", http.MethodGet, "/nope", http.StatusNotFound, `{"error":"not found"}`},
		{"nested unknown path", http.MethodGet, "/a/b/c", http.StatusNotFound, `{"error":"not found"}`},
		{"root with wrong method", http.MethodPost, "/", http.StatusNotFound, `{"error":"not found"}`},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			rec := do(t, h, tc.method, tc.target)

			if rec.Code != tc.wantStatus {
				t.Errorf("status = %d, want %d", rec.Code, tc.wantStatus)
			}
			if got := rec.Header().Get("Content-Type"); got != "application/json" {
				t.Errorf("content type = %q, want application/json", got)
			}
			if got := strings.TrimSpace(rec.Body.String()); got != tc.wantBody {
				t.Errorf("body = %s, want %s", got, tc.wantBody)
			}
		})
	}
}

func TestMetricsEndpoint(t *testing.T) {
	h := testServer(t, nil)
	do(t, h, http.MethodGet, "/")

	rec := do(t, h, http.MethodGet, "/metrics")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}

	body := rec.Body.String()
	for _, name := range []string{
		"http_requests_total",
		"http_request_errors_total",
		"http_request_duration_seconds_bucket",
		"go_goroutines",
	} {
		if !strings.Contains(body, name) {
			t.Errorf("metrics output is missing %s", name)
		}
	}

	if want := `http_request_errors_total{method="GET",path="/"} 0`; !strings.Contains(body, want) {
		t.Errorf("metrics output does not carry a zeroed error counter (%s)", want)
	}
}

func TestRequestsCounted(t *testing.T) {
	h := testServer(t, nil)

	before := testutil.ToFloat64(httpRequests.WithLabelValues(http.MethodGet, "/", "200"))
	do(t, h, http.MethodGet, "/")
	after := testutil.ToFloat64(httpRequests.WithLabelValues(http.MethodGet, "/", "200"))

	if after-before != 1 {
		t.Errorf("http_requests_total moved by %v, want 1", after-before)
	}
}

func TestUnknownPathsShareOneLabel(t *testing.T) {
	h := testServer(t, nil)

	before := testutil.ToFloat64(httpRequests.WithLabelValues(http.MethodGet, "other", "404"))
	do(t, h, http.MethodGet, "/scanner/one")
	do(t, h, http.MethodGet, "/scanner/two")
	after := testutil.ToFloat64(httpRequests.WithLabelValues(http.MethodGet, "other", "404"))

	if after-before != 2 {
		t.Errorf("other label moved by %v, want 2", after-before)
	}
}

func TestErrorRateInjectsFailures(t *testing.T) {
	h := testServer(t, map[string]string{"ERROR_RATE": "1"})

	before := testutil.ToFloat64(httpErrors.WithLabelValues(http.MethodGet, "/"))
	const calls = 5
	for range calls {
		rec := do(t, h, http.MethodGet, "/")
		if rec.Code != http.StatusInternalServerError {
			t.Fatalf("status = %d, want 500", rec.Code)
		}
	}
	after := testutil.ToFloat64(httpErrors.WithLabelValues(http.MethodGet, "/"))

	if after-before != calls {
		t.Errorf("http_request_errors_total moved by %v, want %d", after-before, calls)
	}
}

func TestHealthFailsOnceShutdownStarts(t *testing.T) {
	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}
	s := newServer(cfg, slog.New(slog.NewJSONHandler(io.Discard, nil)))
	h := s.handler()

	if rec := do(t, h, http.MethodGet, "/health"); rec.Code != http.StatusOK {
		t.Fatalf("status before shutdown = %d, want 200", rec.Code)
	}

	s.ready.Store(false)

	rec := do(t, h, http.MethodGet, "/health")
	if rec.Code != http.StatusServiceUnavailable {
		t.Errorf("status after shutdown = %d, want 503", rec.Code)
	}

	var body statusResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if body.Status != "shutting down" {
		t.Errorf("status = %q, want %q", body.Status, "shutting down")
	}
}

func TestRequestIDIsEchoedAndGenerated(t *testing.T) {
	h := testServer(t, nil)

	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("X-Request-ID", "from-caller")
	h.ServeHTTP(rec, req)

	if got := rec.Header().Get("X-Request-ID"); got != "from-caller" {
		t.Errorf("request id = %q, want from-caller", got)
	}

	if got := do(t, h, http.MethodGet, "/").Header().Get("X-Request-ID"); len(got) != 16 {
		t.Errorf("generated request id = %q, want 16 hex characters", got)
	}
}

func TestRequestLogLevels(t *testing.T) {
	tests := []struct {
		name      string
		target    string
		errorRate string
		want      string
	}{
		{"success logs at info", "/", "0", "info"},
		{"probe logs at debug", "/health", "0", "debug"},
		{"failure logs at error", "/", "1", "error"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("ERROR_RATE", tc.errorRate)
			cfg, err := loadConfig()
			if err != nil {
				t.Fatalf("loadConfig: %v", err)
			}

			var buf bytes.Buffer
			h := newServer(cfg, newLogger(&buf, slog.LevelDebug, "test")).handler()
			h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, tc.target, nil))

			var line map[string]any
			if err := json.Unmarshal(buf.Bytes(), &line); err != nil {
				t.Fatalf("log line is not JSON: %q", buf.String())
			}
			if line["level"] != tc.want {
				t.Errorf("level = %v, want %v (status %v)", line["level"], tc.want, line["status"])
			}
		})
	}
}

func TestRouteLabel(t *testing.T) {
	tests := map[string]string{
		"/":             "/",
		"/health":       "/health",
		"/metrics":      "/metrics",
		"/admin":        "other",
		"/../../etc":    "other",
		"/health/extra": "other",
	}

	for path, want := range tests {
		if got := routeLabel(path); got != want {
			t.Errorf("routeLabel(%q) = %q, want %q", path, got, want)
		}
	}
}
