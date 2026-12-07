// Package probe holds the low-level checks behind package health. It is internal: its API
// may change at any time, so only code inside libs/health may import it.
package probe

import (
	"net"
	"time"
)

// TCP dials addr and closes the connection again.
func TCP(addr string, timeout time.Duration) error {
	c, err := net.DialTimeout("tcp", addr, timeout)
	if err != nil {
		return err
	}
	return c.Close()
}
