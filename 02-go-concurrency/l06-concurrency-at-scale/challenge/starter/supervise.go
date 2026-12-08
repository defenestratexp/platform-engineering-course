package collector

import (
	"context"
	"time"
)

// Ward is a long-running worker that Supervise runs and restarts. While it is healthy it
// calls pulse at least once per Policy.Timeout (pulse never blocks and is safe to call
// from any goroutine). It must return soon after ctx is done. Returning nil means its work
// is finished; returning an error, or panicking, means it failed.
type Ward func(ctx context.Context, pulse func()) error

// Policy configures Supervise.
type Policy struct {
	// Timeout is how long the current instance may go without a pulse before it counts as
	// hung. The clock starts when the instance starts and restarts at every pulse.
	Timeout time.Duration

	// MaxRestarts is how many restarts Supervise makes before giving up (0: none).
	MaxRestarts int

	// OnRestart, if not nil, is called before each restart with the restart's number
	// (1, 2, ...) and the reason the previous instance was stopped.
	OnRestart func(restart int, reason error)
}

// Supervise runs w and keeps it running.
//
// Each instance of w gets its own context, derived from ctx (so it carries ctx's values),
// and its own pulse function.
//
// Hung: the current instance has not pulsed for Timeout. Supervise cancels that
// instance's context with a cause that wraps ErrNoHeartbeat (the reason), and starts the
// next instance within 50ms of the timeout expiring. It does not wait for the hung
// instance to return first: a hung ward may take a long time to notice. Pulses from an
// instance that has been replaced count for nothing.
//
// Failed: the current instance returns an error (the reason), or panics (the reason is a
// *PanicError; the panic must not crash the process). The next instance starts at once.
//
// Before each restart, if MaxRestarts restarts have already been made, Supervise gives up
// and returns a *GaveUpError holding the number of restarts and the last reason.
// Otherwise it calls OnRestart, if set, and starts the next instance.
//
// Finished: the current instance returns nil. Supervise returns nil.
//
// ctx ends: Supervise cancels the current instance and returns context.Cause(ctx) within
// 100ms.
//
// Whatever the outcome, every instance Supervise started has returned by the time
// Supervise returns (given wards that return soon after their context is done).
func Supervise(ctx context.Context, p Policy, w Ward) error {
	// Starter version: restarts a ward that returns an error, and nothing else. It never
	// notices a hung ward, a panic crashes the whole process, and it can't be stopped
	// while a ward is running.
	for restarts := 0; ; restarts++ {
		err := w(ctx, func() {})
		if err == nil || ctx.Err() != nil {
			return err
		}
		if restarts == p.MaxRestarts {
			return &GaveUpError{Restarts: restarts, Last: err}
		}
		if p.OnRestart != nil {
			p.OnRestart(restarts+1, err)
		}
	}
}
