package collector

import (
	"context"
	"fmt"
	"sync"
	"time"
)

// Tier is one limit: at most Limit grants in any window of length Per.
type Tier struct {
	Limit int
	Per   time.Duration
}

// Limiter enforces several tiers at once, for example 10 per second and 300 per minute.
// It is safe for use by many goroutines.
//
// A grant is a call to Wait that returns nil or a call to Allow that returns true. The
// contract, across every goroutine using the Limiter:
//
//   - For every tier, there are never more than Limit grants in any window of length Per
//     (a sliding window, not fixed clock buckets).
//   - A grant counts against every tier at once. A caller that is still waiting, or gave
//     up, uses nothing from any tier.
//   - No waiting longer than needed: a Wait is granted within 30ms of the moment every
//     tier would allow it (unless other waiters take those slots first).
//   - NewLimiter and the methods start no goroutines, so a Limiter needs no Close.
type Limiter struct {
	mu    sync.Mutex
	tiers []Tier
	state []window
}

type window struct {
	start time.Time
	count int
}

// NewLimiter returns a Limiter enforcing every tier given. With no tiers, everything is
// allowed. It panics if a tier has a Limit below 1 or a Per of zero or less.
func NewLimiter(tiers ...Tier) *Limiter {
	for _, t := range tiers {
		if t.Limit < 1 || t.Per <= 0 {
			panic(fmt.Sprintf("collector: invalid tier %+v", t))
		}
	}
	return &Limiter{tiers: tiers, state: make([]window, len(tiers))}
}

// Allow reports whether a grant is possible right now, and takes it if so.
func (l *Limiter) Allow() bool {
	// Starter version: fixed windows that start at the first request.
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	for i, t := range l.tiers {
		w := &l.state[i]
		if now.Sub(w.start) >= t.Per {
			w.start, w.count = now, 0
		}
		if w.count >= t.Limit {
			return false
		}
	}
	for i := range l.tiers {
		l.state[i].count++
	}
	return true
}

// Wait blocks until a grant is possible, takes it, and returns nil. If ctx is done first,
// it returns context.Cause(ctx) and takes nothing.
func (l *Limiter) Wait(ctx context.Context) error {
	// Starter version: polls Allow.
	for !l.Allow() {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		time.Sleep(5 * time.Millisecond)
	}
	return nil
}
