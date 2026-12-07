// Package canary decides whether a canary deployment should be promoted or rolled back by
// comparing its error rate with the baseline's.
package canary

import (
	"context"
	"errors"
	"fmt"
)

var (
	// ErrInvalidStats is wrapped by every error about impossible request counts.
	ErrInvalidStats = errors.New("invalid stats")
	// ErrInvalidPolicy is wrapped by every error about an impossible policy.
	ErrInvalidPolicy = errors.New("invalid policy")
)

// Stats are request counts for one deployment over the analysis window.
type Stats struct {
	Requests int `json:"requests"`
	Errors   int `json:"errors"`
}

// Policy sets how strict the comparison is.
type Policy struct {
	// MaxErrorRateDelta is how much higher (as a fraction, 0 to 1) the canary's error rate
	// may be than the baseline's before it is rolled back.
	MaxErrorRateDelta float64
	// MinRequests is how many requests each deployment needs before any decision.
	MinRequests int
}

// Verdict is the outcome of an analysis.
type Verdict int

const (
	Wait Verdict = iota
	Promote
	Rollback
)

func (v Verdict) String() string {
	switch v {
	case Wait:
		return "wait"
	case Promote:
		return "promote"
	case Rollback:
		return "rollback"
	}
	return fmt.Sprintf("Verdict(%d)", int(v))
}

func validate(name string, s Stats) error {
	if s.Requests < 0 || s.Errors < 0 {
		return fmt.Errorf("%s: negative count (%d requests, %d errors): %w", name, s.Requests, s.Errors, ErrInvalidStats)
	}
	if s.Errors > s.Requests {
		return fmt.Errorf("%s: %d errors out of %d requests: %w", name, s.Errors, s.Requests, ErrInvalidStats)
	}
	return nil
}

func rate(s Stats) float64 {
	if s.Requests == 0 {
		return 0
	}
	return float64(s.Errors) / float64(s.Requests)
}

// Decide compares a canary with its baseline. See the challenge README for the rules.
func Decide(baseline, canary Stats, p Policy) (Verdict, error) {
	if p.MinRequests < 0 || p.MaxErrorRateDelta < 0 || p.MaxErrorRateDelta > 1 {
		return Wait, fmt.Errorf("min requests %d, max delta %v: %w", p.MinRequests, p.MaxErrorRateDelta, ErrInvalidPolicy)
	}
	if err := validate("baseline", baseline); err != nil {
		return Wait, err
	}
	if err := validate("canary", canary); err != nil {
		return Wait, err
	}
	if baseline.Requests < p.MinRequests || canary.Requests < p.MinRequests {
		return Wait, nil
	}
	delta := rate(canary) - rate(baseline)
	if delta > p.MaxErrorRateDelta {
		return Rollback, nil
	}
	return Promote, nil
}

// Source fetches the stats for one deployment.
type Source interface {
	Stats(ctx context.Context, deployment string) (Stats, error)
}

// Evaluate fetches stats for the baseline and canary deployments from src and decides.
func Evaluate(ctx context.Context, src Source, baseline, canary string, p Policy) (Verdict, error) {
	b, err := src.Stats(ctx, baseline)
	if err != nil {
		return Wait, fmt.Errorf("stats for %s: %w", baseline, err)
	}
	c, err := src.Stats(ctx, canary)
	if err != nil {
		return Wait, fmt.Errorf("stats for %s: %w", canary, err)
	}
	return Decide(b, c, p)
}
