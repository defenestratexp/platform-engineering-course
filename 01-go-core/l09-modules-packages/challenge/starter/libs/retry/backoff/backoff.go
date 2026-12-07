// Package backoff computes wait times between attempts.
package backoff

import "time"

// Exponential returns n delays starting at base and doubling each time, never more than max.
func Exponential(base, max time.Duration, n int) []time.Duration {
	out := make([]time.Duration, 0, n)
	d := base
	for range n {
		out = append(out, min(d, max))
		d *= 2
	}
	return out
}
