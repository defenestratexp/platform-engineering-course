package main

import (
	"fmt"
	"io"
	"runtime"
)

// version is the release version. The release build sets it with the linker.
var version = "dev"

func printVersion(w io.Writer) {
	fmt.Fprintf(w, "opsinfo %s\n", version)
	fmt.Fprintf(w, "go: %s\n", runtime.Version())
	fmt.Fprintf(w, "platform: %s/%s\n", runtime.GOOS, runtime.GOARCH)
}
