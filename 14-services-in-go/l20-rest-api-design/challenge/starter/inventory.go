// Package inventory serves the Inventory API described in ../openapi.yaml.
//
// Keep the exported names and signatures below: verify.sh builds its contract tests
// against them. Everything else (more files, packages, types) is up to you. Standard
// library only.
package inventory

import (
	"net/http"
	"time"
)

// Config is the server's configuration.
type Config struct {
	// RateLimit is the number of requests each client may make per RateWindow.
	// 0 means no limit.
	RateLimit int
	// RateWindow is the length of the rate-limit window. Ignored when RateLimit is 0.
	RateWindow time.Duration
}

// New returns the API's handler, with an empty, in-memory store. Each call to New
// returns an independent server: no state is shared between two handlers.
func New(cfg Config) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "not implemented", http.StatusNotImplemented)
	})
}
