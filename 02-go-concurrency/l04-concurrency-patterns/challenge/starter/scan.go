// Package scan checks the health of a fleet of HTTP endpoints, many at a time but never
// more than the caller allows.
package scan

import (
	"context"
	"errors"
	"net/http"
	"time"
)

// Mode says what Scan does when an endpoint is unhealthy.
type Mode int

const (
	// CollectAll scans every endpoint and reports each result.
	CollectAll Mode = iota
	// FailFast stops the whole scan at the first unhealthy endpoint.
	FailFast
)

// Options tunes Scan.
type Options struct {
	Concurrency int           // most requests in flight at once (less than 1 means 1)
	PerHost     time.Duration // time limit for each endpoint's request (0: no limit of its own)
	Mode        Mode
}

// Result is one endpoint's health.
type Result struct {
	Endpoint string // the URL, exactly as given to Scan
	Status   int    // the HTTP status code; 0 when there was no response
	Healthy  bool   // Status is 2xx
	Err      error  // why there was no response; nil when there was one
}

// ErrUnhealthy is wrapped by the error FailFast returns for a non-2xx response.
var ErrUnhealthy = errors.New("unhealthy endpoint")

// Scan sends one GET to each endpoint (a full URL; endpoints are distinct) with client,
// and returns one Result per endpoint, sorted by Endpoint, whatever order they finished in.
//
// Concurrency: at most opt.Concurrency requests are in flight at any moment, and Scan
// keeps that many in flight while endpoints are left to scan.
//
// Each response counts once its status line arrives; the body is read (and discarded) and
// closed. A request that takes longer than opt.PerHost is abandoned: its Result has
// Status 0 and an Err for which errors.Is(err, context.DeadlineExceeded) is true. A request
// that fails (refused, reset) has Status 0 and that error.
//
// CollectAll: every endpoint is scanned. The error is nil, even when endpoints are
// unhealthy: the Results say which.
//
// FailFast: the first endpoint to come back unhealthy (a non-2xx status, or no response)
// stops the scan. No new request starts, requests in flight are cancelled, and Scan returns
// soon after with an error that contains that endpoint's URL and wraps ErrUnhealthy (for a
// status) or the request's error. Endpoints that weren't scanned have a non-nil Err.
//
// ctx: if ctx ends before the scan is done (in either mode), requests in flight are
// cancelled, nothing new starts, and Scan returns within 100ms with context.Cause(ctx).
// Results are still returned, one per endpoint; those that didn't finish have a non-nil
// Err.
//
// Once Scan returns, nothing it started is still running.
func Scan(ctx context.Context, client *http.Client, endpoints []string, opt Options) ([]Result, error) {
	return nil, errors.New("not implemented")
}
