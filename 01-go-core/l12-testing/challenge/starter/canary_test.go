package canary

import "testing"

// A first test to copy from. Replace it with a table, and keep going: verify.sh checks that
// your tests catch subtly broken versions of this package, not just that they pass.
func TestDecidePromotesHealthyCanary(t *testing.T) {
	got, err := Decide(Stats{Requests: 1000, Errors: 10}, Stats{Requests: 1000, Errors: 10},
		Policy{MaxErrorRateDelta: 0.01, MinRequests: 100})
	if err != nil || got != Promote {
		t.Fatalf("Decide = %v, %v; want promote, nil", got, err)
	}
}
