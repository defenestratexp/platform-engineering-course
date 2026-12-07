package deploy_test

import (
	"context"
	"errors"
	"testing"

	"example.com/rollout/deploy"
)

type staticResolver string

func (s staticResolver) Resolve(ctx context.Context, image, tag string) (string, error) {
	return string(s), nil
}

func okTarget(name string, applied *[]string) deploy.Target {
	return deploy.Target{
		Name: name,
		Apply: func(ctx context.Context, digest string) error {
			*applied = append(*applied, name)
			return nil
		},
	}
}

func TestRunAllTargetsSucceed(t *testing.T) {
	var applied []string
	r := &deploy.Rollout{
		Image: "web", Tag: "1.4.2", Resolver: staticResolver("sha256:abc"),
		Targets: []deploy.Target{okTarget("eu-1", &applied), okTarget("us-1", &applied)},
	}
	if err := r.Run(context.Background()); err != nil {
		t.Fatalf("Run with two healthy targets returned %v; want nil", err)
	}
	if len(applied) != 2 {
		t.Fatalf("applied to %v; want both targets", applied)
	}
}

func TestRunSurvivesPanickingHook(t *testing.T) {
	var applied []string
	r := &deploy.Rollout{
		Image: "web", Tag: "1.4.2", Resolver: staticResolver("sha256:abc"),
		Targets: []deploy.Target{okTarget("eu-1", &applied), okTarget("us-1", &applied)},
		PreHook: func(target, digest string) error {
			if target == "eu-1" {
				var m map[string]int
				m[target]++ // a bug in someone else's hook
			}
			return nil
		},
	}
	err := r.Run(context.Background())
	if !errors.Is(err, deploy.ErrHookPanicked) {
		t.Fatalf("Run returned %v; want an error wrapping deploy.ErrHookPanicked", err)
	}
	if len(applied) != 1 || applied[0] != "us-1" {
		t.Fatalf("applied to %v; want only us-1", applied)
	}
}
