// Package health answers "is this endpoint up?" for deploy tooling.
package health

import (
	"time"

	"example.com/platform/libs/health/internal/probe"
)

// Status is the result of a check.
type Status string

const (
	Up   Status = "up"
	Down Status = "down"
)

// Check reports whether something accepts TCP connections at addr (host:port) within
// timeout.
func Check(addr string, timeout time.Duration) Status {
	if err := probe.TCP(addr, timeout); err != nil {
		return Down
	}
	return Up
}
