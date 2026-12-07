// Package span parses and formats human-friendly time spans such as "1w2d" or "90m",
// the kind people write in retention settings and expiry flags.
//
// The standard library's time.ParseDuration stops at hours. Spans add days and weeks.
//
// A span is one or more components, each a run of decimal digits followed by a unit:
//
//	w  week   (7 days)
//	d  day    (24 hours)
//	h  hour
//	m  minute
//	s  second
//
// See README.md in the challenge directory for the full rules.
package span

import (
	"errors"
	"time"
)

// ErrInvalid is returned (possibly wrapped) for every input Parse rejects.
var ErrInvalid = errors.New("invalid span")

// Parse converts a span such as "1w2d3h" into a time.Duration.
func Parse(s string) (time.Duration, error) {
	return 0, errors.New("not implemented")
}

// Format renders d as a span, largest units first, omitting zero components.
func Format(d time.Duration) string {
	return ""
}
