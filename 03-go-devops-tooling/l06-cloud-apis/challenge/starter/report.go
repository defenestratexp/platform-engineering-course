package hygiene

import (
	"context"
	"errors"
)

// Report scans the given clouds (either may be nil, meaning "skip it") and returns every
// finding, sorted by Cloud, then Kind, then ID. See the challenge README for the rules.
func Report(ctx context.Context, aws AWSAPI, gcp GCPAPI, opts Options) ([]Finding, error) {
	// TODO
	return nil, errors.New("not implemented")
}
