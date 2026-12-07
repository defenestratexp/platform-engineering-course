package triage_test

import (
	"errors"
	"fmt"
	"testing"

	"example.com/rollout/registry"
	"example.com/rollout/triage"
)

func TestClassifyBasics(t *testing.T) {
	for _, tt := range []struct {
		name string
		err  error
		want triage.Class
	}{
		{"nil", nil, triage.OK},
		{"unknown", errors.New("something odd"), triage.Page},
		{"not found", fmt.Errorf("deploy: %w", registry.ErrNotFound), triage.Fail},
		{"503", fmt.Errorf("deploy: %w", &registry.HTTPError{StatusCode: 503}), triage.Retry},
	} {
		if got := triage.Classify(tt.err); got != tt.want {
			t.Errorf("%s: Classify(%v) = %v, want %v", tt.name, tt.err, got, tt.want)
		}
	}
}
