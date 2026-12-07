// Package retry runs an operation until it succeeds or the policy gives up.
//
// v2 replaced the v1 functional options with the Policy struct. That was a breaking
// change, so this module is at major version 2.
package retry

import (
	"context"
	"time"

	"example.com/platform/libs/retry/backoff"
)

// Policy says how many times to try and how long to wait between tries.
type Policy struct {
	Attempts int           // total tries, including the first
	Base     time.Duration // wait before the first retry
	Max      time.Duration // the longest any single wait may be
}

// Delays returns the wait before each retry: Attempts-1 values.
func (p Policy) Delays() []time.Duration {
	if p.Attempts < 2 {
		return nil
	}
	return backoff.Exponential(p.Base, p.Max, p.Attempts-1)
}

// Do calls fn until it returns nil, the attempts run out, or ctx is done. It returns the
// last error from fn, or ctx.Err().
func (p Policy) Do(ctx context.Context, fn func(context.Context) error) error {
	var err error
	delays := p.Delays()
	for i := 0; ; i++ {
		if err = fn(ctx); err == nil || i >= len(delays) {
			return err
		}
		t := time.NewTimer(delays[i])
		select {
		case <-ctx.Done():
			t.Stop()
			return ctx.Err()
		case <-t.C:
		}
	}
}
