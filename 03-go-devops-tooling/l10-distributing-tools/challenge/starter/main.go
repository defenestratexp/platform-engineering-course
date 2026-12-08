// Command opsinfo prints facts about itself and where it keeps its data. It is the tool the
// release script ships.
package main

import (
	"fmt"
	"io"
	"os"
)

func main() {
	os.Exit(run(os.Args[1:], os.Getenv, os.Stdout, os.Stderr))
}

func run(args []string, getenv func(string) string, stdout, stderr io.Writer) int {
	if len(args) != 1 {
		usage(stderr)
		return 2
	}
	switch args[0] {
	case "version":
		printVersion(stdout)
	case "paths":
		fmt.Fprintf(stdout, "data: %s\n", defaultDataDir(getenv))
	case "help", "-h", "--help":
		usage(stdout)
	default:
		usage(stderr)
		return 2
	}
	return 0
}

func usage(w io.Writer) {
	fmt.Fprintln(w, "usage: opsinfo version | paths | help")
}
