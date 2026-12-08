package collector

import (
	"context"
	"time"
)

// Hedge asks up to n replicas for the same answer and returns the first success: its
// value and the replica's number (0 to n-1). n less than 1 counts as 1.
//
// Starting replicas: replica 0 starts at once. With delay <= 0, all n start at once.
// Otherwise the next replica starts when delay has passed since the most recent one
// started with no success yet, or as soon as a replica fails, whichever comes first, until
// n have started. Each fetch gets a context derived from ctx (so it carries ctx's values).
//
// A replica succeeds (fetch returns a nil error) first: Hedge starts no more replicas,
// cancels every other fetch's context with ErrLostRace as its cause, and returns that
// replica's value within 50ms (given fetches that return soon after their context is
// done). A later success from a slower replica is discarded.
//
// Every replica fails: Hedge returns an error that joins one *ReplicaError per replica,
// in replica order, so errors.Is finds each fetch's error. The replica number is -1.
//
// ctx ends first: Hedge cancels every fetch and returns context.Cause(ctx) within 50ms.
// If ctx is already done when Hedge is called, no fetch is made.
//
// Whatever the outcome, every fetch Hedge started has returned by the time Hedge returns.
func Hedge[T any](ctx context.Context, n int, delay time.Duration, fetch func(ctx context.Context, replica int) (T, error)) (T, int, error) {
	// Starter version: asks every replica at once and keeps the first success, but the
	// losers are never told to stop, the delay is ignored, and only one error survives.
	n = max(n, 1)
	type result struct {
		v   T
		i   int
		err error
	}
	results := make(chan result, n)
	for i := range n {
		go func() {
			v, err := fetch(ctx, i)
			results <- result{v, i, err}
		}()
	}
	var last error
	for range n {
		r := <-results
		if r.err == nil {
			return r.v, r.i, nil
		}
		last = r.err
	}
	var zero T
	return zero, -1, last
}
