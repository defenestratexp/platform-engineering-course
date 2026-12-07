// Command rollout runs one command against every host in a list: canaries first, one at a
// time, then the rest in parallel waves, stopping when the failure budget is spent.
package main

import (
	"fmt"
	"os"
)

func main() {
	// TODO: everything in the challenge README.
	fmt.Fprintln(os.Stderr, "rollout: not implemented")
	os.Exit(2)
}
