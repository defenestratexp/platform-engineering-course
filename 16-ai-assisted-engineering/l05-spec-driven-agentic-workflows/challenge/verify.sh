#!/usr/bin/env bash
# Grades the spec runner in work/. Everything runs offline, on a temporary copy:
#   1. work/ must build as a main package (go build), gofmt -l must list nothing, and
#      go vet must be clean
#   2. hidden checks, written below as a Go test, run the binary against specs and git
#      log exports of their own (not the samples): a valid spec scheduled at three
#      levels of parallelism with and without an approved checkpoint, the traceability
#      matrix, cycles (including a self-dependency), every traceability problem,
#      duplicate IDs, syntax errors with line numbers, the lineage record (git log
#      order, trailer parsing, untraced commits, satisfied, regressed and unsatisfied
#      criteria), and the usage errors
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" "$T/check"
cp -R "$W/." "$T/src/"
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

info "go build, gofmt, go vet"
( cd "$T/src" && go build -o "$T/specrun" . ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "work/ does not build (it must be a main package at the module root)."; }
unformatted=$(cd "$T/src" && gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
( cd "$T/src" && go vet ./... ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

printf 'module speccheck\n\ngo 1.25\n' > "$T/check/go.mod"
cat > "$T/check/check_test.go" <<'GO'
package speccheck

// Hidden checks for the l05 challenge. Each test writes a spec (and sometimes a git log
// export) of its own, runs your binary, and compares the JSON report with the contract.

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

type problem struct {
	Code string   `json:"code"`
	ID   string   `json:"id"`
	Ref  string   `json:"ref"`
	IDs  []string `json:"ids"`
	Line int      `json:"line"`
}

func (p problem) key() string {
	return fmt.Sprintf("%s id=%s ref=%s ids=%s line=%d", p.Code, p.ID, p.Ref, strings.Join(p.IDs, ","), p.Line)
}

type slot struct {
	Task  string `json:"task"`
	Start int    `json:"start"`
	End   int    `json:"end"`
}

type row struct {
	Requirement string   `json:"requirement"`
	Criterion   string   `json:"criterion"`
	Test        string   `json:"test"`
	Tasks       []string `json:"tasks"`
}

type satisfied struct {
	Commit string `json:"commit"`
	Task   string `json:"task"`
	Intent string `json:"intent"`
}

type broken struct {
	Commit string `json:"commit"`
	Intent string `json:"intent"`
}

type critLineage struct {
	Criterion   string     `json:"criterion"`
	Test        string     `json:"test"`
	Status      string     `json:"status"`
	SatisfiedBy *satisfied `json:"satisfied_by"`
	BrokenBy    *broken    `json:"broken_by"`
}

type report struct {
	Valid    *bool     `json:"valid"`
	Problems []problem `json:"problems"`
	Plan     *struct {
		Parallel int      `json:"parallel"`
		Makespan int      `json:"makespan"`
		Schedule []slot   `json:"schedule"`
		Blocked  []string `json:"blocked"`
	} `json:"plan"`
	Matrix  []row `json:"matrix"`
	Lineage *struct {
		Criteria []critLineage `json:"criteria"`
		Untraced []string      `json:"untraced"`
	} `json:"lineage"`
}

func write(t *testing.T, name, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func run(t *testing.T, args ...string) (string, string, int) {
	t.Helper()
	cmd := exec.Command(os.Getenv("SPECRUN_BIN"), args...)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Start(); err != nil {
		t.Fatalf("starting specrun: %v", err)
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		code := 0
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			code = ee.ExitCode()
		} else if err != nil {
			t.Fatalf("specrun %v: %v", args, err)
		}
		return out.String(), errb.String(), code
	case <-time.After(10 * time.Second):
		cmd.Process.Kill()
		t.Fatalf("specrun %v did not finish within 10 seconds", args)
	}
	return "", "", -1
}

func trunc(s string) string {
	if len(s) > 600 {
		return s[:600] + "..."
	}
	return s
}

func runReport(t *testing.T, wantExit int, args ...string) report {
	t.Helper()
	out, stderr, code := run(t, args...)
	if code != wantExit {
		t.Fatalf("specrun %v exited %d; want %d\nstdout: %s\nstderr: %s", args, code, wantExit, trunc(out), trunc(stderr))
	}
	var r report
	dec := json.NewDecoder(strings.NewReader(out))
	if err := dec.Decode(&r); err != nil {
		t.Fatalf("specrun %v: stdout is not one JSON object: %v\nstdout: %s", args, err, trunc(out))
	}
	if dec.More() {
		t.Fatalf("specrun %v: stdout has more than one JSON value: %s", args, trunc(out))
	}
	if r.Valid == nil {
		t.Fatalf("specrun %v: the report has no \"valid\" field: %s", args, trunc(out))
	}
	return r
}

func problemKeys(ps []problem) []string {
	var k []string
	for _, p := range ps {
		k = append(k, p.key())
	}
	slices.Sort(k)
	return k
}

func checkProblems(t *testing.T, r report, want ...problem) {
	t.Helper()
	if *r.Valid {
		t.Errorf("valid = true; want false for a spec with problems")
	}
	got, exp := problemKeys(r.Problems), problemKeys(want)
	if !slices.Equal(got, exp) {
		t.Errorf("problems differ.\n got: %s\nwant: %s", strings.Join(got, "\n      "), strings.Join(exp, "\n      "))
	}
}

const validSpec = `# Spec: tenant quotas

Preamble text is ignored, even this:
- AC-0 (TestPreamble): not in a Requirements section

## Requirements

### REQ-1: Quotas are enforced
WHEN a tenant exceeds its CPU quota, THE SYSTEM SHALL reject new workloads.
- AC-1 (TestRejectOverQuota): over-quota requests get 403
- AC-2 (TestQuotaInError): the error names the quota and the current usage

### REQ-2: Usage is visible
- AC-3 (TestUsageEndpoint): GET /usage returns usage per tenant
- a plain bullet is free text, not a criterion

## Notes
### anything: headings here are ignored
- AC-99: ignored, this is not the Requirements section
- depends: also ignored here

## Tasks

### TASK-1: Quota model
- implements: REQ-1, REQ-2
- estimate: 2

### TASK-2: Admission check
- implements: REQ-1
- covers: AC-1
- depends: TASK-1
- estimate: 3

### TASK-3: Usage endpoint
- implements: REQ-2
- covers: AC-3
- depends: TASK-1
- estimate: 1

### TASK-4: Error messages
- implements: REQ-1
- covers: AC-2
- depends: TASK-2

### TASK-5: Usage docs
Free text under a task.
- implements: REQ-2
- covers: AC-3
- estimate: 4

### TASK-6: Production rollout
- implements: REQ-1, REQ-2
- depends: TASK-3, TASK-4
- checkpoint: yes
- estimate: 2

### TASK-7: Announce
- implements: REQ-2
- depends: TASK-6
`

func checkPlan(t *testing.T, r report, parallel, makespan int, blocked []string, sched map[string][2]int) {
	t.Helper()
	if !*r.Valid || len(r.Problems) != 0 {
		t.Fatalf("valid = %v, problems = %v; want a valid spec with no problems", *r.Valid, problemKeys(r.Problems))
	}
	if r.Plan == nil {
		t.Fatalf("the report has no plan")
	}
	p := r.Plan
	if p.Parallel != parallel {
		t.Errorf("plan.parallel = %d; want %d", p.Parallel, parallel)
	}
	got := map[string][2]int{}
	for _, s := range p.Schedule {
		if _, dup := got[s.Task]; dup {
			t.Errorf("task %s is scheduled twice", s.Task)
		}
		got[s.Task] = [2]int{s.Start, s.End}
	}
	if !reflect.DeepEqual(got, sched) {
		t.Errorf("schedule (task: [start end]) with parallel %d =\n  %v\nwant\n  %v", parallel, got, sched)
	}
	if p.Makespan != makespan {
		t.Errorf("plan.makespan = %d; want %d", p.Makespan, makespan)
	}
	b := append([]string(nil), p.Blocked...)
	if b == nil {
		b = []string{}
	}
	if !slices.Equal(b, blocked) {
		t.Errorf("plan.blocked = %v; want %v (in spec order)", b, blocked)
	}
}

func TestVerifySchedule(t *testing.T) {
	spec := write(t, "spec.md", validSpec)
	t.Run("parallel 1, checkpoint not approved", func(t *testing.T) {
		r := runReport(t, 0, "-spec", spec, "-parallel", "1")
		checkPlan(t, r, 1, 11, []string{"TASK-6", "TASK-7"}, map[string][2]int{
			"TASK-1": {0, 2}, "TASK-2": {2, 5}, "TASK-3": {5, 6}, "TASK-4": {6, 7}, "TASK-5": {7, 11}})
	})
	t.Run("default parallel is 1", func(t *testing.T) {
		r := runReport(t, 0, "-spec", spec)
		checkPlan(t, r, 1, 11, []string{"TASK-6", "TASK-7"}, map[string][2]int{
			"TASK-1": {0, 2}, "TASK-2": {2, 5}, "TASK-3": {5, 6}, "TASK-4": {6, 7}, "TASK-5": {7, 11}})
	})
	t.Run("parallel 2", func(t *testing.T) {
		r := runReport(t, 0, "-spec", spec, "-parallel", "2")
		checkPlan(t, r, 2, 6, []string{"TASK-6", "TASK-7"}, map[string][2]int{
			"TASK-1": {0, 2}, "TASK-5": {0, 4}, "TASK-2": {2, 5}, "TASK-3": {4, 5}, "TASK-4": {5, 6}})
	})
	t.Run("parallel 3, checkpoint approved", func(t *testing.T) {
		r := runReport(t, 0, "-spec", spec, "-parallel", "3", "-approve", "TASK-6")
		checkPlan(t, r, 3, 9, []string{}, map[string][2]int{
			"TASK-1": {0, 2}, "TASK-5": {0, 4}, "TASK-2": {2, 5}, "TASK-3": {2, 3}, "TASK-4": {5, 6},
			"TASK-6": {6, 8}, "TASK-7": {8, 9}})
	})
	t.Run("approvals as a comma list", func(t *testing.T) {
		r := runReport(t, 0, "-spec", spec, "-parallel", "3", "-approve", "TASK-1,TASK-6")
		if r.Plan == nil || len(r.Plan.Blocked) != 0 || r.Plan.Makespan != 9 {
			t.Errorf("-approve TASK-1,TASK-6 should approve TASK-6: plan = %+v", r.Plan)
		}
	})
}

func TestVerifyMatrix(t *testing.T) {
	r := runReport(t, 0, "-spec", write(t, "spec.md", validSpec))
	want := []row{
		{"REQ-1", "AC-1", "TestRejectOverQuota", []string{"TASK-2"}},
		{"REQ-1", "AC-2", "TestQuotaInError", []string{"TASK-4"}},
		{"REQ-2", "AC-3", "TestUsageEndpoint", []string{"TASK-3", "TASK-5"}},
	}
	if !reflect.DeepEqual(r.Matrix, want) {
		t.Errorf("matrix =\n  %+v\nwant (one row per criterion, both in spec order)\n  %+v", r.Matrix, want)
	}
	if r.Lineage != nil {
		t.Errorf("lineage should be absent without -log")
	}
}

func TestVerifyCycles(t *testing.T) {
	spec := write(t, "spec.md", `## Requirements
### REQ-1: Things happen
- AC-1 (TestThings): things happen
## Tasks
### TASK-A: a
- implements: REQ-1
- covers: AC-1
- depends: TASK-C
### TASK-B: b
- implements: REQ-1
- depends: TASK-A
### TASK-C: c
- implements: REQ-1
- depends: TASK-B, TASK-E
### TASK-D: d
- implements: REQ-1
- depends: TASK-D
### TASK-E: e
- implements: REQ-1
`)
	r := runReport(t, 1, "-spec", spec, "-parallel", "2")
	checkProblems(t, r,
		problem{Code: "cycle", IDs: []string{"TASK-A", "TASK-B", "TASK-C"}},
		problem{Code: "cycle", IDs: []string{"TASK-D"}})
	if r.Plan != nil {
		t.Errorf("an invalid spec must not get a plan")
	}
}

func TestVerifyTraceabilityProblems(t *testing.T) {
	spec := write(t, "spec.md", `# Spec: login lockout
## Requirements
### REQ-1: Login is rate limited
- AC-1 (TestLoginLimit): the sixth attempt in a minute gets 429
- AC-2: the lockout is logged
### REQ-2: Lockouts can be cleared
WHEN an admin clears a lockout, THE SYSTEM SHALL ...
### REQ-3: Admin view
- AC-3 (TestAdminView): admins see lockouts
- AC-4 (TestAdminExport): admins can export them
## Tasks
### TASK-1: limiter
- implements: REQ-1
- covers: AC-1, AC-2
### TASK-2: admin page
- covers: AC-3
### TASK-3: export
- implements: REQ-3, REQ-9
- covers: AC-1, AC-7
- depends: TASK-1, TASK-8
`)
	r := runReport(t, 1, "-spec", spec)
	checkProblems(t, r,
		problem{Code: "untestable-criterion", ID: "AC-2"},
		problem{Code: "no-criteria", ID: "REQ-2"},
		problem{Code: "untraced-task", ID: "TASK-2"},
		problem{Code: "foreign-criterion", ID: "TASK-2", Ref: "AC-3"},
		problem{Code: "unknown-ref", ID: "TASK-3", Ref: "REQ-9"},
		problem{Code: "unknown-ref", ID: "TASK-3", Ref: "AC-7"},
		problem{Code: "unknown-ref", ID: "TASK-3", Ref: "TASK-8"},
		problem{Code: "foreign-criterion", ID: "TASK-3", Ref: "AC-1"},
		problem{Code: "orphan-criterion", ID: "AC-4"})
}

func TestVerifyDuplicateIDs(t *testing.T) {
	spec := write(t, "spec.md", `## Requirements
### REQ-1: One
- AC-1 (TestOne): one
- AC-1 (TestOneAgain): the same ID again
### REQ-2: Two
- AC-2 (TestTwo): two
### REQ-2: Two, again
## Tasks
### TASK-1: first
- implements: REQ-1
- covers: AC-1
### TASK-2: second
- implements: REQ-2
- covers: AC-2
- depends: TASK-1
### TASK-1: the same ID again, whose fields are ignored
- implements: REQ-9
- covers: AC-9
- depends: TASK-2
`)
	r := runReport(t, 1, "-spec", spec)
	checkProblems(t, r,
		problem{Code: "duplicate-id", ID: "AC-1"},
		problem{Code: "duplicate-id", ID: "REQ-2"},
		problem{Code: "duplicate-id", ID: "TASK-1"})
}

func TestVerifySyntaxErrors(t *testing.T) {
	spec := write(t, "spec.md", strings.Join([]string{
		"# Spec: syntax",                                       // 1
		"",                                                     // 2
		"## Requirements",                                      // 3
		"- AC-0 (TestEarly): a criterion before any requirement", // 4
		"### REQ-1: fine",                                      // 5
		"- AC-1 (TestOk): fine",                                // 6
		"- AC-2 TestBad: no parentheses",                       // 7
		"### REQ 2: bad heading",                               // 8
		"",                                                     // 9
		"## Tasks",                                             // 10
		"- implements: REQ-1",                                  // 11
		"### TASK-1: fine",                                     // 12
		"- implements: REQ-1",                                  // 13
		"- covers: AC-1",                                       // 14
		"- depend: TASK-0",                                     // 15
		"- estimate: two",                                      // 16
		"- checkpoint: maybe",                                  // 17
		"- Note: a capitalised key is free text, not a field", // 18
		"### TASK-2 no colon",                                  // 19
		"- estimate: 0",                                        // 20
	}, "\n")+"\n")
	r := runReport(t, 1, "-spec", spec)
	var want []problem
	for _, l := range []int{4, 7, 8, 11, 15, 16, 17, 19, 20} {
		want = append(want, problem{Code: "syntax", Line: l})
	}
	checkProblems(t, r, want...)
}

const lineageSpec = `## Requirements
### REQ-1: Rotate keys
- AC-1 (TestRotate): keys rotate every 24h
- AC-2 (TestOldKeyGrace): the old key stays valid for 1h
### REQ-2: Audit rotations
- AC-3 (TestRotationAudited): each rotation is audited
- AC-4 (TestAuditRedacted): audit entries hold no key material
- AC-5 (TestAuditRetention): audit entries are kept 400 days
## Tasks
### TASK-1: rotation job
- implements: REQ-1
- covers: AC-1, AC-2
### TASK-2: audit
- implements: REQ-2
- covers: AC-3, AC-4, AC-5
- depends: TASK-1
### TASK-3: grace period tuning
- implements: REQ-1
- covers: AC-2
- depends: TASK-1
`

// Newest first, as git log prints it. The time fields are deliberately not in order.
const lineageLog = `[
 {"sha": "c9c9c9c", "author": "dev-a", "time": "2026-11-02T09:00:00Z", "message": "Restore rotation\n\nTask: TASK-1\n",
  "checks": {"TestRotate": "pass", "TestRotationAudited": "skip"}},
 {"sha": "c8c8c8c", "author": "dev-b", "time": "2026-11-09T09:00:00Z", "message": "Bump dependencies\n\nSigned-off-by: Dev B <b@example.com>",
  "checks": {"TestAuditRedacted": "fail", "TestRotate": "fail", "TestAuditRetention": "pass"}},
 {"sha": "c7c7c7c", "author": "dev-a", "time": "2026-11-01T09:00:00Z", "message": "House rules: log full request context\n\nIntent: prompts/house-rules.md",
  "checks": {"TestAuditRedacted": "fail", "TestRotationAudited": "pass"}},
 {"sha": "c6c6c6c", "author": "dev-c", "time": "2026-10-30T09:00:00Z", "message": "Redact audit entries\n\nTask: TASK-2",
  "checks": {"TestAuditRedacted": "pass", "TestRotate": "skip"}},
 {"sha": "c5c5c5c", "author": "dev-c", "time": "2026-10-29T09:00:00Z", "message": "Refactor logging\n\nSee the ticket for details.\nTask: TASK-2",
  "checks": {"TestAuditRedacted": "pass"}},
 {"sha": "c4c4c4c", "author": "dev-c", "time": "2026-10-28T09:00:00Z", "message": "Audit rotations\n\nAdds an audit record per rotation.\n\nTask: TASK-9\nTask: TASK-2\nIntent: specs/rotation/tasks.md",
  "checks": {"TestRotationAudited": "pass", "TestAuditRedacted": "fail"}},
 {"sha": "c3c3c3c", "author": "dev-b", "time": "2026-10-27T09:00:00Z", "message": "Tune the grace period\n\ntask: TASK-3\nINTENT: prompts/grace.md",
  "checks": {"TestOldKeyGrace": "pass"}},
 {"sha": "c2c2c2c", "author": "dev-b", "time": "2026-10-26T09:00:00Z", "message": "wip Task: TASK-1",
  "checks": {"TestOldKeyGrace": "pass"}},
 {"sha": "c1c1c1c", "author": "dev-a", "time": "2026-10-25T09:00:00Z", "message": "Add rotation job\n\nTask: TASK-1\nIntent: specs/rotation/tasks.md",
  "checks": {"TestRotate": "pass", "TestOldKeyGrace": "fail"}}
]`

func TestVerifyLineage(t *testing.T) {
	r := runReport(t, 0, "-spec", write(t, "spec.md", lineageSpec), "-log", write(t, "log.json", lineageLog))
	if r.Lineage == nil {
		t.Fatalf("no lineage in the report although -log was given")
	}
	want := []critLineage{
		{"AC-1", "TestRotate", "satisfied", &satisfied{"c1c1c1c", "TASK-1", "specs/rotation/tasks.md"}, nil},
		{"AC-2", "TestOldKeyGrace", "satisfied", &satisfied{"c3c3c3c", "TASK-3", "prompts/grace.md"}, nil},
		{"AC-3", "TestRotationAudited", "satisfied", &satisfied{"c4c4c4c", "TASK-2", "specs/rotation/tasks.md"}, nil},
		{"AC-4", "TestAuditRedacted", "regressed", &satisfied{"c6c6c6c", "TASK-2", ""}, &broken{"c7c7c7c", "prompts/house-rules.md"}},
		{"AC-5", "TestAuditRetention", "unsatisfied", nil, nil},
	}
	got := r.Lineage.Criteria
	if len(got) != len(want) {
		t.Fatalf("lineage.criteria has %d entries; want %d (one per criterion, in spec order): %+v", len(got), len(want), got)
	}
	for i := range want {
		if !reflect.DeepEqual(got[i], want[i]) {
			g, _ := json.Marshal(got[i])
			w, _ := json.Marshal(want[i])
			t.Errorf("lineage for %s:\n  got  %s\n  want %s", want[i].Criterion, g, w)
		}
	}
	if u := r.Lineage.Untraced; !slices.Equal(u, []string{"c2c2c2c", "c5c5c5c", "c8c8c8c"}) {
		t.Errorf("lineage.untraced = %v; want [c2c2c2c c5c5c5c c8c8c8c] (oldest first)", u)
	}
	if r.Plan == nil || len(r.Matrix) != 5 {
		t.Errorf("with -log the report still needs the plan and the matrix")
	}
}

func TestVerifyUsageErrors(t *testing.T) {
	spec := write(t, "spec.md", validSpec)
	bad := write(t, "log.json", `{"not": "an array"`)
	for _, args := range [][]string{
		{},
		{"-spec", filepath.Join(t.TempDir(), "missing.md")},
		{"-spec", spec, "-parallel", "0"},
		{"-spec", spec, "-approve", "TASK-404"},
		{"-spec", spec, "-log", bad},
	} {
		out, _, code := run(t, args...)
		if code != 2 {
			t.Errorf("specrun %v exited %d; want 2 (a usage error, not a verdict on a spec). stdout: %s", args, code, trunc(out))
		}
	}
}
GO

info "running the hidden checks against your binary"
if ! ( cd "$T/check" && SPECRUN_BIN="$T/specrun" go test -count=1 -timeout 120s ./... ) >"$T/.out" 2>&1; then
    grep -E '^(\s+check_test\.go:[0-9]+:|\s{4,}\S|--- FAIL|panic:)' "$T/.out" | sed 's/check_test\.go:[0-9]*: //' | head -n 60 | sed 's/^/    /' >&2
    fail "the spec runner does not meet the contract (list above)."
fi

pass "the spec runner validates intent, schedules the task graph, and traces every criterion to the commit that satisfied or broke it."
