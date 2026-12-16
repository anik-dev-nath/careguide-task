package main

import (
	"net/http"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
)

var (
	httpRequests = promauto.NewCounterVec(prometheus.CounterOpts{
		Name: "http_requests_total",
		Help: "Total HTTP requests by method, route and status code.",
	}, []string{"method", "path", "status"})

	httpErrors = promauto.NewCounterVec(prometheus.CounterOpts{
		Name: "http_request_errors_total",
		Help: "HTTP requests that returned a 5xx status.",
	}, []string{"method", "path"})

	httpDuration = promauto.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "http_request_duration_seconds",
		Help:    "HTTP request duration in seconds.",
		Buckets: []float64{.005, .01, .025, .05, .1, .25, .5, 1, 2.5},
	}, []string{"method", "path"})
)

var knownRoutes = []string{"/", "/health", "/metrics", "other"}

// A label combination is only exported once it has been used. Without this an
// error rate query returns no series at all until the first 5xx, which is
// exactly when a dashboard or alert needs it to read zero.
func initMetrics() {
	for _, route := range knownRoutes {
		httpErrors.WithLabelValues(http.MethodGet, route)
		httpDuration.WithLabelValues(http.MethodGet, route)
	}
}

// routeLabel maps a URL onto the fixed set of routes this service serves.
// Using the raw path would let any scanner walking random URLs create one
// time series per path.
func routeLabel(path string) string {
	switch path {
	case "/", "/health", "/metrics":
		return path
	}
	return "other"
}

type recorder struct {
	http.ResponseWriter
	status int
}

func (r *recorder) WriteHeader(status int) {
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}
