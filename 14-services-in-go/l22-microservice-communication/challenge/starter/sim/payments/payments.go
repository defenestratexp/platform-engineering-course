// Package payments is a flaky payment provider: an HTTP handler standing in for a
// third-party API. Provided by the course: don't edit it.
//
// POST /authorize with a JSON body {"order_id": "...", "amount_cents": 1234} authorizes
// a payment and answers 200 {"authorization_id": "..."}. Amounts over 1,000,000 cents are
// declined with 402. A malformed body is 400.
//
// Idempotency: with an Idempotency-Key header, the provider authorizes at most once per
// key and replays the first successful answer to later requests with the same key.
// Without one, every request it processes is a new authorization.
//
// Failure modes, each controlled by Options or SetDown:
//   - down: every request gets 503 and nothing is processed.
//   - FailRate: a request gets 503 before it is processed.
//   - AmbiguousRate: a request is processed (the authorization exists) and then gets 503
//     anyway, as when the response is lost on the way back.
//   - FailFirst / AmbiguousFirst: the first N requests for each order fail that way.
//   - Latency: every request takes this long.
package payments

import (
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"net/http"
	"sync"
	"time"
)

// Options sets the provider's behaviour. The zero value always succeeds.
type Options struct {
	Seed           uint64
	FailRate       float64
	AmbiguousRate  float64
	FailFirst      int
	AmbiguousFirst int
	Latency        time.Duration
}

// Provider is an http.Handler.
type Provider struct {
	opts     Options
	mu       sync.Mutex
	rng      *rand.Rand
	down     bool
	requests int
	perOrder map[string]int    // requests seen per order
	auths    map[string]int    // authorizations per order
	byKey    map[string]string // idempotency key -> authorization id
	next     int
}

// New returns a provider.
func New(opts Options) *Provider {
	return &Provider{opts: opts, rng: rand.New(rand.NewPCG(opts.Seed, opts.Seed^0x5851f42d4c957f2d)),
		perOrder: map[string]int{}, auths: map[string]int{}, byKey: map[string]string{}}
}

// SetDown makes every request fail with 503 until SetDown(false).
func (p *Provider) SetDown(down bool) {
	p.mu.Lock()
	p.down = down
	p.mu.Unlock()
}

// Requests returns how many HTTP requests have arrived, failed ones included.
func (p *Provider) Requests() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.requests
}

// Authorizations returns how many authorizations exist for each order.
func (p *Provider) Authorizations() map[string]int {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := map[string]int{}
	for k, v := range p.auths {
		out[k] = v
	}
	return out
}

func (p *Provider) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if p.opts.Latency > 0 {
		select {
		case <-time.After(p.opts.Latency):
		case <-r.Context().Done():
			return
		}
	}
	if r.Method != http.MethodPost || r.URL.Path != "/authorize" {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	var req struct {
		OrderID     string `json:"order_id"`
		AmountCents int64  `json:"amount_cents"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&req); err != nil || req.OrderID == "" {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	key := r.Header.Get("Idempotency-Key")

	p.mu.Lock()
	p.requests++
	p.perOrder[req.OrderID]++
	n := p.perOrder[req.OrderID]
	if p.down || n <= p.opts.FailFirst || (p.opts.FailRate > 0 && p.rng.Float64() < p.opts.FailRate) {
		p.mu.Unlock()
		http.Error(w, "service unavailable", http.StatusServiceUnavailable)
		return
	}
	if req.AmountCents > 1_000_000 {
		p.mu.Unlock()
		http.Error(w, "declined", http.StatusPaymentRequired)
		return
	}
	id, replay := "", false
	if key != "" {
		id, replay = p.byKey[key]
	}
	if !replay {
		p.next++
		id = fmt.Sprintf("auth_%06d", p.next)
		p.auths[req.OrderID]++
		if key != "" {
			p.byKey[key] = id
		}
	}
	ambiguous := n <= p.opts.FailFirst+p.opts.AmbiguousFirst || (p.opts.AmbiguousRate > 0 && p.rng.Float64() < p.opts.AmbiguousRate)
	p.mu.Unlock()
	if ambiguous {
		http.Error(w, "service unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]string{"authorization_id": id})
}
