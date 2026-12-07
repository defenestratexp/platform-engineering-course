// Command shipit is a small release helper. For now it only has to tell you exactly which
// build of itself you are running.
package main

import (
	"fmt"
	"os"
)

func main() {
	// TODO: the version command, and everything else in the challenge README.
	fmt.Fprintln(os.Stderr, "shipit: not implemented")
	os.Exit(1)
}
