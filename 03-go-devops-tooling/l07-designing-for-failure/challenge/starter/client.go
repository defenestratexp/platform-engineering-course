// Package resilient is an HTTP client for a flaky downstream service: rate limited, retrying
// with backoff and jitter, careful with non-idempotent requests, and protected by a circuit
// breaker. The contract is in the challenge README.
package resilient

import (
	"context"
	"errors"
	"net/http"
	"time"
)

// ErrCircuitOpen is returned (possibly wrapped) when the breaker refuses a request.
var ErrCircuitOpen = errors.New("circuit breaker is open")

// Config configures a Client. See the challenge README for what each field means.
type Config struct {
	BaseURL          string
	RateLimit        float64 // sustained requests per second, across all calls
	Burst            int     // requests that may be sent at once after an idle period
	MaxAttempts      int     // attempts per call, including the first
	BaseDelay        time.Duration
	MaxDelay         time.Duration
	FailureThreshold int           // consecutive failed attempts that open the breaker
	Cooldown         time.Duration // how long the breaker stays open
	HTTPClient       *http.Client  // nil means a client with a 10s timeout
}

// Response is what a call returns when the downstream answered.
type Response struct {
	Status int
	Body   []byte
}

// Client is safe for concurrent use.
type Client struct {
	// TODO
}

// New validates cfg and returns a Client.
func New(cfg Config) (*Client, error) {
	return nil, errors.New("not implemented")
}

// Get sends GET BaseURL+path.
func (c *Client) Get(ctx context.Context, path string) (*Response, error) {
	return nil, errors.New("not implemented")
}

// Post sends POST BaseURL+path with body. idempotencyKey may be empty.
func (c *Client) Post(ctx context.Context, path string, body []byte, idempotencyKey string) (*Response, error) {
	return nil, errors.New("not implemented")
}

// State reports the breaker state: "closed", "open" or "half-open".
func (c *Client) State() string {
	return "closed"
}
