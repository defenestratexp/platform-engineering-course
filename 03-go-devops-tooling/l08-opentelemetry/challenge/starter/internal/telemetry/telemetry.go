// Package telemetry sets up OpenTelemetry for the shop services.
package telemetry

import "context"

// Setup installs the global tracer provider, meter provider and propagator for the named
// service, and returns a function that flushes and stops them.
//
// TODO: everything in the challenge README. Today it does nothing, so nothing is recorded.
func Setup(ctx context.Context, service string) (shutdown func(context.Context) error, err error) {
	return func(context.Context) error { return nil }, nil
}
