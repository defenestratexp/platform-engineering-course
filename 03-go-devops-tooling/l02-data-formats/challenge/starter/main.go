// Command mlint lints Kubernetes-style multi-document YAML manifests and reports findings as JSON.
package main

import (
	"fmt"
	"os"

	"go.yaml.in/yaml/v3" // vendored in vendor/; see the challenge README
)

// The decoder is here so the vendored module stays in use. Replace all of this.
var _ = yaml.NewDecoder

func main() {
	// TODO: everything in the challenge README.
	fmt.Fprintln(os.Stderr, "mlint: not implemented")
	os.Exit(2)
}
