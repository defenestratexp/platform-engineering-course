// Package logging builds the structured logger every service uses.
package logging

import (
	"log/slog"
	"os"
)

// New returns a JSON logger on standard output that stamps every line with the
// service name.
func New(service string) *slog.Logger {
	h := slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo})
	return slog.New(h).With("service", service)
}
