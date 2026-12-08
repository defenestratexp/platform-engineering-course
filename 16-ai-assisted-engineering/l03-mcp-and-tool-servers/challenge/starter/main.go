// Command catalog-mcp is an MCP server, over stdio, that gives agents read-only access
// to the service catalog: list services, read one service's SLO, and read the SLO
// policy. The contract is in the challenge README.
//
// Build it with `go build -o catalog-mcp .` and run it as
//
//	./catalog-mcp -catalog catalog.json -policy slo-policy.md
//
// It reads JSON-RPC messages from stdin, one per line, and writes responses to stdout,
// one per line. Anything else you want to print goes to stderr.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"
)

func main() {
	catalogPath := flag.String("catalog", "", "path to the service catalog (JSON)")
	policyPath := flag.String("policy", "", "path to the SLO policy (Markdown), served as a resource")
	flag.Parse()
	if *catalogPath == "" || *policyPath == "" {
		fmt.Fprintln(os.Stderr, "usage: catalog-mcp -catalog catalog.json -policy slo-policy.md")
		os.Exit(2)
	}

	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		// TODO: parse the line as JSON-RPC 2.0 and answer it (see the README).
		fmt.Fprintf(os.Stderr, "catalog-mcp: ignoring %d bytes\n", len(in.Bytes()))
	}
}
