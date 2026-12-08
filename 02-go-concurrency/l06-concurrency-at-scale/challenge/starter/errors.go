// Package collector holds the three moving parts of the metrics collector: a supervisor
// that restarts a worker whose heartbeat stops (Supervise), a hedged request that asks
// several replicas and keeps the fastest answer (Hedge), and a rate limiter that enforces
// several limits at once, such as per second and per minute (Limiter).
//
// Each part's doc comment is its contract. This file holds the errors they share.
package collector

import (
	"errors"
	"fmt"
)

// ErrNoHeartbeat is the reason Supervise gives when a ward stops pulsing. The context
// of the replaced ward is cancelled with a cause that wraps it.
var ErrNoHeartbeat = errors.New("collector: ward missed its heartbeat")

// ErrGaveUp is wrapped by the error Supervise returns once its restart budget is spent.
var ErrGaveUp = errors.New("collector: supervisor gave up")

// ErrLostRace is the cause Hedge cancels the slower replicas' contexts with once another
// replica has answered.
var ErrLostRace = errors.New("collector: another replica answered first")

// PanicError is the reason Supervise gives when a ward panics.
type PanicError struct {
	Value any    // the value passed to panic
	Stack []byte // the panicking goroutine's stack, for the log
}

func (e *PanicError) Error() string { return fmt.Sprintf("ward panicked: %v", e.Value) }

// GaveUpError is returned by Supervise when the ward fails again after MaxRestarts
// restarts. errors.Is finds both ErrGaveUp and the last failure's reason in it.
type GaveUpError struct {
	Restarts int   // how many restarts were made before giving up
	Last     error // why the last instance was stopped
}

func (e *GaveUpError) Error() string {
	return fmt.Sprintf("supervisor gave up after %d restart(s): %v", e.Restarts, e.Last)
}

func (e *GaveUpError) Unwrap() []error { return []error{ErrGaveUp, e.Last} }

// ReplicaError says which replica failed and why.
type ReplicaError struct {
	Replica int
	Err     error
}

func (e *ReplicaError) Error() string { return fmt.Sprintf("replica %d: %v", e.Replica, e.Err) }

func (e *ReplicaError) Unwrap() error { return e.Err }
