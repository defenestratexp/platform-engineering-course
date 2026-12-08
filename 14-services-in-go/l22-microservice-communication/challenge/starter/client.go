package orders

import (
	"context"
	"errors"
	"net/http"
	"time"
)

// Errors from the payments client.
var (
	// ErrCircuitOpen: the breaker refused the attempt; nothing was sent.
	ErrCircuitOpen = errors.New("payments: circuit open")
	// ErrDeclined: the provider declined the payment (402). Not retried.
	ErrDeclined = errors.New("payments: declined")
)

// ClientConfig configures a PaymentsClient. See the contract for what each field means.
type ClientConfig struct {
	BaseURL    string       // e.g. http://127.0.0.1:9000 ; the client POSTs to BaseURL+"/authorize"
	HTTPClient *http.Client // nil means a client with a 5s timeout

	MaxAttempts int           // attempts per call, first one included (>= 1)
	BaseDelay   time.Duration // backoff base (> 0)

	// Retry budget.
	MaxTokens  float64 // > 0
	TokenRatio float64 // > 0

	// Circuit breaker. Window 0 disables the breaker.
	Window         int           // outcomes remembered (>= 0)
	MinRequests    int           // 1..Window
	FailureRatio   float64       // (0, 1]
	OpenFor        time.Duration // > 0
	HalfOpenProbes int           // >= 1

	// Now is the clock the breaker uses. nil means time.Now.
	Now func() time.Time
}

// PaymentsClient calls the payment provider. Safe for concurrent use.
type PaymentsClient struct {
	// TODO
}

// NewPaymentsClient validates cfg and returns a client.
func NewPaymentsClient(cfg ClientConfig) (*PaymentsClient, error) {
	return nil, errTODO
}

// Authorize authorizes amountCents for orderID. See the contract.
func (c *PaymentsClient) Authorize(ctx context.Context, orderID string, amountCents int64) error {
	return errTODO
}

// State returns "closed", "open" or "half-open" ("closed" when the breaker is disabled).
func (c *PaymentsClient) State() string {
	return "closed"
}
