// Command specrun validates a feature spec, schedules its tasks, and builds a
// traceability matrix and a lineage record from a git log export. The contract is in
// ../README.md.
//
//	specrun -spec spec.md [-parallel N] [-approve TASK-ID[,TASK-ID...]] [-log gitlog.json]
//
// Exit 0: the spec is valid (report on stdout). Exit 1: the spec has problems (report
// on stdout). Exit 2: a usage error (message on stderr).
package main

import (
	"flag"
	"fmt"
	"os"
)

func main() {
	specPath := flag.String("spec", "", "the spec file (Markdown)")
	parallel := flag.Int("parallel", 1, "how many tasks may run at once")
	logPath := flag.String("log", "", "a git log export (JSON) for the lineage record")
	flag.Parse()
	_, _, _ = specPath, parallel, logPath

	// TODO: parse the spec, validate it, schedule the tasks, build the matrix and,
	// with -log, the lineage record. Add the -approve flag (repeatable, or a comma
	// list).
	fmt.Fprintln(os.Stderr, "specrun: not implemented")
	os.Exit(2)
}
