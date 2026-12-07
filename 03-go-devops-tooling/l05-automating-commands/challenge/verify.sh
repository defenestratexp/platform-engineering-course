#!/usr/bin/env bash
# Grades the rollout runner in work/. Everything runs on a temporary copy:
#   1. gofmt, go vet, go test -race (your own tests, if any), offline with the vendored modules
#   2. rollout is built, and a checker program (written below) runs it against fake "hosts":
#      a small program that logs when it starts and ends, sleeps, fails or hangs as told.
#      The checker reads that log to measure concurrency and ordering, checks the JSON
#      summary and exit codes, and looks for processes left behind.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd pgrep

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade runs offline)."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

T=$(mktemp -d)
MARK="rollout-verify-linger-$$"
cleanup() {
    pkill -KILL -f "$MARK" 2>/dev/null
    pkill -KILL -f "$T/fakehost" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "gofmt, go vet, go test -race"
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
go test $race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
go build -o "$T/rollout" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o rollout . failed (the main package must be at the root of work/)."; }

# ---------------------------------------------------------------- the fake host ----
mkdir -p "$T/fake"
cat > "$T/fake/main.go" <<'GO'
// fakehost PLAN [ARGS...] HOST: one simulated host. Behaviour comes from the plan file.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"time"
)

type behaviour struct {
	SleepMS int  `json:"sleep_ms"`
	Exit    int  `json:"exit"`
	Hang    bool `json:"hang"`
}

type plan struct {
	Log    string               `json:"log"`
	Marker string               `json:"marker"`
	Hosts  map[string]behaviour `json:"hosts"`
}

func logEvent(path string, ev map[string]any) {
	b, _ := json.Marshal(ev)
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		os.Exit(99)
	}
	f.Write(append(b, '\n'))
	f.Close()
}

func main() {
	if len(os.Args) == 3 && os.Args[1] == "--linger" {
		time.Sleep(10 * time.Minute)
		return
	}
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "fakehost: need PLAN and HOST")
		os.Exit(98)
	}
	raw, err := os.ReadFile(os.Args[1])
	if err != nil {
		os.Exit(97)
	}
	var p plan
	if json.Unmarshal(raw, &p) != nil {
		os.Exit(96)
	}
	host := os.Args[len(os.Args)-1]
	b, ok := p.Hosts[host]
	if !ok {
		b = behaviour{SleepMS: 300}
	}
	logEvent(p.Log, map[string]any{"host": host, "event": "start", "t": time.Now().UnixNano(), "argv": os.Args[1:]})
	fmt.Printf("deployed %s\n", host)
	fmt.Fprintf(os.Stderr, "checking %s\n", host)
	if b.Hang {
		self, _ := os.Executable()
		c := exec.Command(self, "--linger", p.Marker)
		c.Stdout, c.Stderr = os.Stdout, os.Stderr // holds the output pipes open, like a stray daemon
		c.Start()
		time.Sleep(10 * time.Minute)
	}
	time.Sleep(time.Duration(b.SleepMS) * time.Millisecond)
	logEvent(p.Log, map[string]any{"host": host, "event": "end", "t": time.Now().UnixNano()})
	os.Exit(b.Exit)
}
GO

# ---------------------------------------------------------------- the checker ----
mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"
)

var rollout, fakehost, dir, marker string

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

type hostResult struct {
	Host       string  `json:"host"`
	Phase      string  `json:"phase"`
	Status     string  `json:"status"`
	ExitCode   *int    `json:"exit_code"`
	DurationMS *int64  `json:"duration_ms"`
	Stdout     *string `json:"stdout"`
	Stderr     *string `json:"stderr"`
}

type summary struct {
	Result    string       `json:"result"`
	Succeeded *int         `json:"succeeded"`
	Failed    *int         `json:"failed"`
	Skipped   *int         `json:"skipped"`
	Hosts     []hostResult `json:"hosts"`
}

type event struct {
	Host  string   `json:"host"`
	Event string   `json:"event"`
	T     int64    `json:"t"`
	Argv  []string `json:"argv"`
}

type behaviour struct {
	SleepMS int  `json:"sleep_ms"`
	Exit    int  `json:"exit"`
	Hang    bool `json:"hang"`
}

type run struct {
	name    string
	sum     summary
	events  []event
	code    int
	elapsed time.Duration
	stderr  string
}

// scenario writes a hosts file and a plan, runs rollout in its own directory and parses
// everything it produced.
func scenario(name string, hosts []string, beh map[string]behaviour, flags []string, cmdArgs ...string) run {
	sd := filepath.Join(dir, name)
	os.MkdirAll(sd, 0o755)
	hf := filepath.Join(sd, "hosts.txt")
	os.WriteFile(hf, []byte("# "+name+"\n\n"+strings.Join(hosts, "\n")+"\n"), 0o644)
	logf := filepath.Join(sd, "events.log")
	p, _ := json.Marshal(map[string]any{"log": logf, "marker": marker, "hosts": beh})
	pf := filepath.Join(sd, "plan.json")
	os.WriteFile(pf, p, 0o644)

	args := append(append([]string{}, flags...), hf, fakehost, pf)
	args = append(args, cmdArgs...)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, rollout, args...)
	cmd.Dir = sd
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	cmd.WaitDelay = 2 * time.Second
	start := time.Now()
	err := cmd.Run()
	r := run{name: name, elapsed: time.Since(start), stderr: errb.String()}
	if ctx.Err() != nil {
		failf("[%s] rollout did not finish within 30s and was killed. Does every host have a timeout, and does a timeout kill everything the command started (its whole process group), so nothing holds its output pipes open?", name)
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("[%s] could not run rollout: %v", name, err)
	}
	dec := json.NewDecoder(bytes.NewReader(out.Bytes()))
	if err := dec.Decode(&r.sum); err != nil {
		failf("[%s] stdout is not one JSON summary object (%v). stdout:\n%s\nstderr:\n%s", name, err, clip(out.String()), clip(r.stderr))
	}
	if dec.More() {
		failf("[%s] stdout has more than one JSON value; only the summary belongs there (progress goes to stderr)", name)
	}
	if f, err := os.Open(logf); err == nil {
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			var e event
			if json.Unmarshal(sc.Bytes(), &e) == nil {
				r.events = append(r.events, e)
			}
		}
		f.Close()
	}
	r.checkShape(hosts)
	return r
}

func clip(s string) string {
	if len(s) > 1500 {
		return s[:1500] + "..."
	}
	return s
}

func (r run) checkShape(hosts []string) {
	s := r.sum
	if s.Succeeded == nil || s.Failed == nil || s.Skipped == nil {
		failf("[%s] the summary needs integer succeeded, failed and skipped keys", r.name)
	}
	if len(s.Hosts) != len(hosts) {
		failf("[%s] summary lists %d hosts, want %d (every host in the file, in file order)", r.name, len(s.Hosts), len(hosts))
	}
	var ok, failed, skipped int
	for i, h := range s.Hosts {
		if h.Host != hosts[i] {
			failf("[%s] hosts[%d].host is %q, want %q (file order, exactly as written)", r.name, i, h.Host, hosts[i])
		}
		if h.ExitCode == nil || h.DurationMS == nil || h.Stdout == nil || h.Stderr == nil {
			failf("[%s] hosts[%d] (%s) is missing exit_code, duration_ms, stdout or stderr", r.name, i, h.Host)
		}
		switch h.Status {
		case "ok":
			ok++
			if *h.ExitCode != 0 {
				failf("[%s] %s is ok but exit_code is %d", r.name, h.Host, *h.ExitCode)
			}
		case "failed", "timeout":
			failed++
		case "skipped":
			skipped++
			if *h.ExitCode != -1 || *h.DurationMS != 0 || *h.Stdout != "" || *h.Stderr != "" {
				failf("[%s] skipped host %s must have exit_code -1, duration_ms 0 and empty output", r.name, h.Host)
			}
		default:
			failf("[%s] %s has status %q; want ok, failed, timeout or skipped", r.name, h.Host, h.Status)
		}
		if h.Phase != "canary" && h.Phase != "wave" {
			failf("[%s] %s has phase %q; want canary or wave", r.name, h.Host, h.Phase)
		}
	}
	if *s.Succeeded != ok || *s.Failed != failed || *s.Skipped != skipped {
		failf("[%s] counts say succeeded=%d failed=%d skipped=%d, but the host list has %d/%d/%d", r.name, *s.Succeeded, *s.Failed, *s.Skipped, ok, failed, skipped)
	}
	started := map[string]int{}
	for _, e := range r.events {
		if e.Event == "start" {
			started[e.Host]++
		}
	}
	for _, h := range s.Hosts {
		n := started[h.Host]
		if n > 1 {
			failf("[%s] %s was run %d times; run each host exactly once", r.name, h.Host, n)
		}
		if h.Status == "skipped" && n > 0 {
			failf("[%s] %s is reported skipped, but it ran", r.name, h.Host)
		}
		if h.Status != "skipped" && n == 0 {
			failf("[%s] %s is reported %s, but it never ran", r.name, h.Host, h.Status)
		}
	}
}

func (r run) host(name string) hostResult {
	for _, h := range r.sum.Hosts {
		if h.Host == name {
			return h
		}
	}
	failf("[%s] no entry for %s", r.name, name)
	return hostResult{}
}

func (r run) times(host string) (start, end int64) {
	for _, e := range r.events {
		if e.Host == host && e.Event == "start" {
			start = e.T
		}
		if e.Host == host && e.Event == "end" {
			end = e.T
		}
	}
	return
}

// maxOverlap is the most hosts that were running at the same moment.
func (r run) maxOverlap(hosts []string) int {
	type pt struct {
		t int64
		d int
	}
	var pts []pt
	for _, h := range hosts {
		s, e := r.times(h)
		if s == 0 {
			continue
		}
		if e == 0 {
			e = s + int64(time.Hour)
		}
		pts = append(pts, pt{s, 1}, pt{e, -1})
	}
	sort.Slice(pts, func(i, j int) bool {
		if pts[i].t == pts[j].t {
			return pts[i].d < pts[j].d
		}
		return pts[i].t < pts[j].t
	})
	cur, best := 0, 0
	for _, p := range pts {
		cur += p.d
		best = max(best, cur)
	}
	return best
}

func leaks() []string {
	out, _ := exec.Command("pgrep", "-af", fakehost).Output()
	more, _ := exec.Command("pgrep", "-af", marker).Output()
	self := fmt.Sprint(os.Getpid())
	var l []string
	for _, line := range strings.Split(string(out)+string(more), "\n") {
		f := strings.Fields(line)
		if len(f) > 0 && f[0] != self && !slices.Contains(l, line) {
			l = append(l, line)
		}
	}
	return l
}

func main() {
	rollout, fakehost, dir, marker = os.Args[1], os.Args[2], os.Args[3], os.Args[4]

	// 1. Happy path: canaries one at a time, then at most 3 at once; arguments passed verbatim.
	hosts := []string{"web-01", "web-02", "web-03", "web-04", "web-05", "web-06", "db-1$(touch PWNED)", "cache;touch PWNED2", "web-09", "it's web-10"}
	r := scenario("happy", hosts, map[string]behaviour{}, []string{"-canaries", "2", "-concurrency", "3", "-timeout", "5s"}, "--mode=fast")
	if r.code != 0 || r.sum.Result != "completed" {
		failf("[happy] 10 healthy hosts: exit %d, result %q; want exit 0, result \"completed\". stderr:\n%s", r.code, r.sum.Result, clip(r.stderr))
	}
	for i, h := range r.sum.Hosts {
		want := "wave"
		if i < 2 {
			want = "canary"
		}
		if h.Phase != want {
			failf("[happy] %s has phase %q, want %q (-canaries 2)", h.Host, h.Phase, want)
		}
		if h.Status != "ok" || *h.Stdout != "deployed "+h.Host+"\n" || *h.Stderr != "checking "+h.Host+"\n" {
			failf("[happy] %s: status %q stdout %q stderr %q; want ok with stdout %q and stderr %q captured separately", h.Host, h.Status, *h.Stdout, *h.Stderr, "deployed "+h.Host+"\n", "checking "+h.Host+"\n")
		}
	}
	for _, f := range []string{"PWNED", "PWNED2"} {
		if _, err := os.Stat(filepath.Join(dir, "happy", f)); err == nil {
			failf("[happy] a host name was interpreted by a shell (the file %s was created). Run the command directly with the host as one argument; never build a shell string.", f)
		}
	}
	for _, e := range r.events {
		if e.Event == "start" {
			want := []string{filepath.Join(dir, "happy", "plan.json"), "--mode=fast", e.Host}
			if !slices.Equal(e.Argv, want) {
				failf("[happy] the command for %s got arguments %q, want %q (COMMAND's own arguments, then the host)", e.Host, e.Argv, want)
			}
		}
	}
	s1, e1 := r.times("web-01")
	s2, e2 := r.times("web-02")
	if !(e1 <= s2) {
		failf("[happy] the two canaries overlapped; canaries run one at a time")
	}
	_ = s1
	for _, h := range hosts[2:] {
		if s, _ := r.times(h); s < e2 {
			failf("[happy] wave host %s started before the last canary finished", h)
		}
	}
	if m := r.maxOverlap(hosts[2:]); m > 3 {
		failf("[happy] %d wave hosts ran at the same time with -concurrency 3", m)
	} else if m < 2 {
		failf("[happy] wave hosts never ran in parallel (max %d at once) with -concurrency 3", m)
	}

	// 2. The second of three canaries fails: nothing else runs.
	hosts = []string{"a1", "a2", "a3", "a4", "a5", "a6"}
	r = scenario("canary", hosts, map[string]behaviour{"a2": {SleepMS: 50, Exit: 3}}, []string{"-canaries", "3", "-concurrency", "2", "-timeout", "5s", "-max-failures", "3"})
	if r.code != 1 || r.sum.Result != "canary_failed" {
		failf("[canary] second canary exits 3: exit %d, result %q; want exit 1, result \"canary_failed\"", r.code, r.sum.Result)
	}
	if h := r.host("a2"); h.Status != "failed" || *h.ExitCode != 3 {
		failf("[canary] a2 exited 3: status %q exit_code %d; want failed, 3", h.Status, *h.ExitCode)
	}
	if h := r.host("a1"); h.Status != "ok" || h.Phase != "canary" {
		failf("[canary] a1: status %q phase %q; want ok, canary", h.Status, h.Phase)
	}
	for i, h := range hosts[2:] {
		want := "wave"
		if i == 0 {
			want = "canary"
		}
		if x := r.host(h); x.Status != "skipped" || x.Phase != want {
			failf("[canary] %s: status %q phase %q; want skipped, %s (a failed canary stops the rollout, whatever -max-failures says)", h, x.Status, x.Phase, want)
		}
	}

	// 3. The failure budget: the second wave failure stops new hosts.
	hosts = []string{"b01", "b02", "b03", "b04", "b05", "b06", "b07", "b08", "b09", "b10", "b11", "b12"}
	beh := map[string]behaviour{}
	for _, h := range hosts {
		beh[h] = behaviour{SleepMS: 400}
	}
	beh["b04"] = behaviour{SleepMS: 50, Exit: 1}
	beh["b06"] = behaviour{SleepMS: 50, Exit: 1}
	r = scenario("budget", hosts, beh, []string{"-canaries", "1", "-concurrency", "2", "-max-failures", "1", "-timeout", "5s"})
	if r.code != 1 || r.sum.Result != "budget_exceeded" {
		failf("[budget] two wave failures with -max-failures 1: exit %d, result %q; want exit 1, result \"budget_exceeded\". stderr:\n%s", r.code, r.sum.Result, clip(r.stderr))
	}
	for _, h := range []string{"b04", "b06"} {
		if x := r.host(h); x.Status != "failed" || *x.ExitCode != 1 {
			failf("[budget] %s: status %q exit_code %d; want failed, 1", h, x.Status, *x.ExitCode)
		}
	}
	seenSkip := false
	for i, h := range r.sum.Hosts {
		if h.Status == "skipped" {
			seenSkip = true
		} else if seenSkip {
			failf("[budget] %s ran after an earlier host was skipped; hosts start in file order", h.Host)
		}
		if i >= 7 && h.Status != "skipped" {
			failf("[budget] %s ran, but the budget was spent when b06 failed; with -concurrency 2 nothing after b07 may start", h.Host)
		}
	}
	if m := r.maxOverlap(hosts[1:]); m > 2 {
		failf("[budget] %d hosts ran at once with -concurrency 2", m)
	}

	// 4. A host that hangs and leaves a child holding its output open.
	hosts = []string{"c1", "c2", "c3", "c4", "c5", "c6"}
	r = scenario("timeout", hosts, map[string]behaviour{"c3": {Hang: true}, "c5": {SleepMS: 100, Exit: 2}}, []string{"-canaries", "1", "-concurrency", "3", "-max-failures", "2", "-timeout", "1s"})
	if r.code != 1 || r.sum.Result != "completed" {
		failf("[timeout] one hang and one failure within -max-failures 2: exit %d, result %q; want exit 1, result \"completed\". stderr:\n%s", r.code, r.sum.Result, clip(r.stderr))
	}
	h := r.host("c3")
	if h.Status != "timeout" || *h.ExitCode != -1 {
		failf("[timeout] c3 hangs: status %q exit_code %d; want timeout, -1", h.Status, *h.ExitCode)
	}
	if *h.DurationMS < 900 || *h.DurationMS > 3000 {
		failf("[timeout] c3 with -timeout 1s: duration_ms %d, want about 1000", *h.DurationMS)
	}
	if !strings.Contains(*h.Stdout, "deployed c3") {
		failf("[timeout] c3 printed \"deployed c3\" before hanging; keep the output a timed-out host wrote (stdout was %q)", *h.Stdout)
	}
	if x := r.host("c5"); x.Status != "failed" || *x.ExitCode != 2 {
		failf("[timeout] c5: status %q exit_code %d; want failed, 2", x.Status, *x.ExitCode)
	}
	if r.elapsed > 8*time.Second {
		failf("[timeout] the run took %v; a 1s per-host timeout should finish it in a few seconds", r.elapsed.Round(time.Second))
	}
	time.Sleep(300 * time.Millisecond)
	if l := leaks(); len(l) > 0 {
		failf("[timeout] processes started for a host are still running after rollout exited:\n    %s\nOn timeout, kill the host's whole process group, not just the direct child.", strings.Join(l, "\n    "))
	}

	// 5. Usage errors: exit 2 and nothing runs.
	usage := func(desc string, args ...string) {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, rollout, args...)
		cmd.Dir = dir
		var out bytes.Buffer
		cmd.Stdout = &out
		err := cmd.Run()
		var ee *exec.ExitError
		code := 0
		if errors.As(err, &ee) {
			code = ee.ExitCode()
		}
		if code != 2 {
			failf("[usage] %s: exit %d, want 2", desc, code)
		}
	}
	os.WriteFile(filepath.Join(dir, "two.txt"), []byte("u1\nu2\n"), 0o644)
	os.WriteFile(filepath.Join(dir, "empty.txt"), []byte("# nobody\n\n"), 0o644)
	plan := filepath.Join(dir, "happy", "plan.json")
	usage("no arguments")
	usage("a hosts file but no command", "two.txt")
	usage("a missing hosts file", "nope.txt", fakehost, plan)
	usage("a hosts file with no hosts", "empty.txt", fakehost, plan)
	usage("a command that does not exist", "two.txt", filepath.Join(dir, "no-such-command"))
	usage("-concurrency 0", "-concurrency", "0", "two.txt", fakehost, plan)
	usage("-timeout soon", "-timeout", "soon", "two.txt", fakehost, plan)
	usage("-max-failures -1", "-max-failures", "-1", "two.txt", fakehost, plan)
}
GO
for d in fake checker; do
    ( cd "$T/$d" && GOFLAGS= go mod init "verify/$d" >/dev/null 2>&1 && GOFLAGS= go build -o "$T/$d.bin" . ) >"$T/.out" 2>&1 \
        || { show "$T/.out"; unrunnable "could not build the verify $d."; }
done
cp "$T/fake.bin" "$T/fakehost"

info "running rollout against fake hosts (about 15 seconds)"
mkdir -p "$T/data"
"$T/checker.bin" "$T/rollout" "$T/fakehost" "$T/data" "$MARK" 2>"$T/.out"; rc=$?
[ $rc = 0 ] || { show "$T/.out"; fail "rollout does not meet the contract."; }

pass "rollout runs canaries first, respects concurrency and the failure budget, times out hosts without leaking processes, and reports JSON."
