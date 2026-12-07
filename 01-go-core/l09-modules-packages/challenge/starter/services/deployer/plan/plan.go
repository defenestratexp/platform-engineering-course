// Package plan turns a config and a list of targets into ordered deploy steps.
package plan

import (
	"errors"
	"strings"

	"example.com/platform/services/deployer/config"
)

// Strategies are the rollout strategies the deployer knows.
var Strategies = []string{"rolling", "canary", "all-at-once"}

// Step is one stage of a rollout: the targets in it are deployed together.
type Step struct {
	Targets []string
	Note    string
}

func (s Step) String() string {
	out := strings.Join(s.Targets, ",")
	if s.Note != "" {
		out += " (" + s.Note + ")"
	}
	return out
}

// Build returns the steps for deploying to targets with cfg's strategy.
func Build(cfg config.Config, targets []string) ([]Step, error) {
	if len(targets) == 0 {
		return nil, errors.New("no targets")
	}
	var steps []Step
	switch cfg.Strategy {
	case "all-at-once":
		steps = append(steps, Step{Targets: targets})
	case "canary":
		steps = append(steps, Step{Targets: targets[:1], Note: "canary"})
		for _, t := range targets[1:] {
			steps = append(steps, Step{Targets: []string{t}})
		}
	default:
		for _, t := range targets {
			steps = append(steps, Step{Targets: []string{t}})
		}
	}
	return steps, nil
}
