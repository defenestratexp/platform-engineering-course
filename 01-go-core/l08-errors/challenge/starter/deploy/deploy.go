// Package deploy rolls one image out to a list of targets, one target after another.
package deploy

import (
	"context"
	"errors"
	"fmt"
)

var (
	// ErrRollbackFailed is in the chain when a target failed and its rollback failed too.
	ErrRollbackFailed = errors.New("rollback failed")
	// ErrHookPanicked is in the chain when the pre-deploy hook panicked for a target.
	ErrHookPanicked = errors.New("pre-deploy hook panicked")
)

// Resolver turns image:tag into a digest. *registry.Client satisfies it.
type Resolver interface {
	Resolve(ctx context.Context, image, tag string) (string, error)
}

// Target is one place the image is deployed to.
type Target struct {
	Name     string
	Apply    func(ctx context.Context, digest string) error
	Rollback func(ctx context.Context) error // optional
}

// StepError reports which target and which step failed.
type StepError struct {
	Target string
	Step   string // "pre-hook" or "apply"
	Err    error
}

func (e *StepError) Error() string {
	return "target " + e.Target + ": " + e.Step + ": " + e.Err.Error()
}

func (e *StepError) Unwrap() error { return e.Err }

// Rollout deploys Image:Tag to every target in Targets.
type Rollout struct {
	Image    string
	Tag      string
	Resolver Resolver
	Targets  []Target
	// PreHook, if set, runs before each target's Apply. It is supplied by users of the
	// tool, so it may return an error or even panic.
	PreHook func(target, digest string) error
}

// Run resolves the image once, then deploys it to every target in order. A failing target
// does not stop the others. It returns nil only if every target succeeded.
func (r *Rollout) Run(ctx context.Context) error {
	digest, err := r.Resolver.Resolve(ctx, r.Image, r.Tag)
	if err != nil {
		return err
	}
	var errs []error
	for _, t := range r.Targets {
		errs = append(errs, r.deploy(ctx, t, digest))
	}
	return errors.Join(errs...)
}

func (r *Rollout) deploy(ctx context.Context, t Target, digest string) *StepError {
	if r.PreHook != nil {
		if err := r.PreHook(t.Name, digest); err != nil {
			return &StepError{Target: t.Name, Step: "pre-hook", Err: err}
		}
	}
	err := t.Apply(ctx, digest)
	if err == nil {
		return nil
	}
	if t.Rollback != nil {
		if rbErr := t.Rollback(ctx); rbErr != nil {
			err = fmt.Errorf("%w (then %w: %w)", err, ErrRollbackFailed, rbErr)
		}
	}
	return &StepError{Target: t.Name, Step: "apply", Err: err}
}
