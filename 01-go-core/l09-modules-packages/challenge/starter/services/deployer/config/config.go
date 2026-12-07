// Package config holds the deployer's settings.
package config

import (
	"fmt"
	"os"
	"time"

	"example.com/platform/libs/retry/v2"
	"example.com/platform/services/deployer/plan"
)

// DefaultRegion is read from the environment when the package loads.
var DefaultRegion string

func init() {
	DefaultRegion = os.Getenv("DEPLOYER_REGION")
	if DefaultRegion == "" {
		panic("config: DEPLOYER_REGION is not set")
	}
}

// Config is everything a plan needs.
type Config struct {
	Region   string
	Strategy string
	Retry    retry.Policy
}

// New builds a Config. An empty region means "use the default".
func New(region, strategy string) (Config, error) {
	if region == "" {
		region = DefaultRegion
	}
	known := false
	for _, s := range plan.Strategies {
		if s == strategy {
			known = true
		}
	}
	if !known {
		return Config{}, fmt.Errorf("unknown strategy %q (want one of %v)", strategy, plan.Strategies)
	}
	return Config{
		Region:   region,
		Strategy: strategy,
		Retry:    retry.Policy{Attempts: 4, Base: 200 * time.Millisecond, Max: time.Second},
	}, nil
}
