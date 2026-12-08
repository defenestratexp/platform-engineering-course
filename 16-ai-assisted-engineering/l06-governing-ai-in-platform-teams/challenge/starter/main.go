// Command govreport compares AI-assisted changes with other changes, per risk tier:
// change failure rate, review time and rework, plus policy violations and the AI cost
// per accepted change. The contract is in ../README.md.
//
//	govreport -data DIR
//
// Exit 0 with the report on stdout; exit 2 (message on stderr) when -data is missing or
// a file can't be read or parsed.
package main

import (
	"flag"
	"fmt"
	"os"
)

// The input records, as they appear in the data directory. Times are RFC 3339 strings.

type PR struct {
	ID           int      `json:"id"`
	Team         string   `json:"team"`
	Author       string   `json:"author"`
	Labels       []string `json:"labels"`
	Trailers     []string `json:"trailers"`
	Opened       string   `json:"opened"`
	Approved     *string  `json:"approved"` // null: merged without an approval, or not approved yet
	Merged       *string  `json:"merged"`   // null: not merged
	Paths        []string `json:"paths"`
	LinesChanged int      `json:"lines_changed"`
	AICostUSD    float64  `json:"ai_cost_usd"`
	Reverts      int      `json:"reverts"` // the ID of the PR this one reverts, or 0
}

type Deploy struct {
	ID         string `json:"id"`
	Service    string `json:"service"`
	At         string `json:"at"`
	PRs        []int  `json:"prs"`
	RollbackOf string `json:"rollback_of"` // the deploy this one rolls back, or ""
}

type Incident struct {
	ID             string `json:"id"`
	Severity       string `json:"severity"`
	CausedByDeploy string `json:"caused_by_deploy"`
	CausedByPR     int    `json:"caused_by_pr"` // 0 when the postmortem didn't name one PR
}

type Tiers struct {
	Supervised []string `json:"supervised"` // path prefixes
	Prohibited []string `json:"prohibited"`
}

func main() {
	dir := flag.String("data", "", "directory with prs.json, deploys.json, incidents.json and risk-tiers.json")
	flag.Parse()
	_ = dir

	// TODO: load the four files, classify, attribute failures and rework, and print the
	// report as one JSON object.
	fmt.Fprintln(os.Stderr, "govreport: not implemented")
	os.Exit(2)
}
