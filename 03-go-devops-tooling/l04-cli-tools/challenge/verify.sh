#!/usr/bin/env bash
# Grades the fleetctl CLI in work/. Everything runs on a temporary copy:
#   1. gofmt, go vet, and go test -race (at least one _test.go file is required)
#   2. fleetctl is built, and a checker program (written below) runs it black-box with a
#      controlled environment: every command in table and JSON form, flags in every position,
#      each layer of the settings precedence, scale with and without --dry-run, usage and
#      data errors, and drain run to completion and interrupted with SIGINT and SIGTERM.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "gofmt, go vet, go test -race"
ls ./*_test.go >/dev/null 2>&1 || fail "there are no _test.go files in work/. Test run() with injected args, environment and writers."
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
go build -o "$T/fleetctl" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o fleetctl . failed (the main package must be at the root of work/)."; }

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"syscall"
	"time"
)

var fleetctl, dir string

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

func must(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "checker setup:", err)
		os.Exit(2)
	}
}

type svc struct {
	Name     string            `json:"name"`
	Replicas int               `json:"replicas"`
	Image    string            `json:"image"`
	Labels   map[string]string `json:"labels"`
}

var fleet = []svc{
	{"web", 2, "nginx:1.27", map[string]string{"team": "storefront", "tier": "frontend"}},
	{"api", 3, "registry.example.com/api:1.4.2", map[string]string{"team": "core", "tier": "backend"}},
	{"worker", 1, "registry.example.com/worker:0.9.0", map[string]string{"team": "core", "tier": "batch"}},
	{"cache", 1, "redis:7", nil},
}

func writeFleet(path string, svcs []svc) {
	must(os.MkdirAll(filepath.Dir(path), 0o755))
	b, _ := json.MarshalIndent(map[string]any{"services": svcs}, "", "  ")
	must(os.WriteFile(path, b, 0o644))
}

func readFleet(desc, path string) map[string]svc {
	b, err := os.ReadFile(path)
	if err != nil {
		failf("%s: cannot read the fleet file: %v", desc, err)
	}
	var f struct {
		Services []svc `json:"services"`
	}
	if err := json.Unmarshal(b, &f); err != nil {
		failf("%s: the fleet file is no longer valid JSON (%v):\n%s", desc, err, b)
	}
	m := map[string]svc{}
	for _, s := range f.Services {
		m[s.Name] = s
	}
	return m
}

type result struct {
	stdout, stderr string
	code           int
}

type opts struct {
	env []string
	cwd string
}

func baseEnv(o opts) []string {
	home := filepath.Join(dir, "home-empty")
	os.MkdirAll(home, 0o755)
	env := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home}
	return append(env, o.env...)
}

func run(o opts, args ...string) result {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, fleetctl, args...)
	cmd.Env = baseEnv(o)
	cmd.Dir = o.cwd
	if cmd.Dir == "" {
		cmd.Dir = dir
	}
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	if ctx.Err() != nil {
		failf("fleetctl %s did not finish within 20s.", strings.Join(args, " "))
	}
	r := result{stdout: out.String(), stderr: errb.String()}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("could not run fleetctl: %v", err)
	}
	return r
}

func ok(desc string, r result) {
	if r.code != 0 {
		failf("%s: exit %d, want 0. stderr:\n%s", desc, r.code, r.stderr)
	}
}

func table(desc string, r result, names ...string) {
	ok(desc, r)
	lines := strings.Split(strings.TrimRight(r.stdout, "\n"), "\n")
	if len(lines) == 0 || strings.Join(strings.Fields(lines[0]), " ") != "NAME REPLICAS IMAGE" {
		failf("%s: want a table whose first line is the header NAME REPLICAS IMAGE, got:\n%s", desc, r.stdout)
	}
	byName := map[string]svc{}
	for _, s := range fleet {
		byName[s.Name] = s
	}
	if len(lines)-1 != len(names) {
		failf("%s: want %d row(s) (%s), got:\n%s", desc, len(names), strings.Join(names, ", "), r.stdout)
	}
	for i, n := range names {
		s := byName[n]
		want := []string{s.Name, fmt.Sprint(s.Replicas), s.Image}
		if got := strings.Fields(lines[i+1]); !reflect.DeepEqual(got, want) {
			failf("%s: row %d is %q, want %q (rows sorted by name). Output:\n%s", desc, i+1, got, want, r.stdout)
		}
	}
}

func norm(s svc) svc {
	if s.Labels == nil {
		s.Labels = map[string]string{}
	}
	return s
}

func items(desc string, r result, names ...string) {
	ok(desc, r)
	var got struct {
		Items []svc `json:"items"`
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal([]byte(r.stdout), &raw); err != nil || raw["items"] == nil {
		failf("%s: want one JSON object {\"items\": [...]}, got:\n%s", desc, r.stdout)
	}
	json.Unmarshal([]byte(r.stdout), &got)
	if strings.Contains(string(raw["items"]), `"labels":null`) || strings.Contains(string(raw["items"]), `"labels": null`) {
		failf("%s: labels must be an object ({} when empty), not null:\n%s", desc, r.stdout)
	}
	byName := map[string]svc{}
	for _, s := range fleet {
		byName[s.Name] = norm(s)
	}
	var want []svc
	for _, n := range names {
		want = append(want, byName[n])
	}
	for i := range got.Items {
		got.Items[i] = norm(got.Items[i])
	}
	if !reflect.DeepEqual(got.Items, want) && !(len(got.Items) == 0 && len(want) == 0) {
		failf("%s: items are wrong (want %s, sorted by name, with name/replicas/image/labels). Got:\n%s", desc, strings.Join(names, ", "), r.stdout)
	}
}

func object(desc string, r result, want svc) {
	ok(desc, r)
	var got svc
	if err := json.Unmarshal([]byte(r.stdout), &got); err != nil {
		failf("%s: want one JSON object for the service, got:\n%s", desc, r.stdout)
	}
	if !reflect.DeepEqual(norm(got), norm(want)) {
		failf("%s: got %s, want %+v", desc, strings.TrimSpace(r.stdout), want)
	}
}

func errExit(desc string, r result, code int) {
	if r.code != code {
		failf("%s: exit %d, want %d. stderr:\n%s", desc, r.code, code, r.stderr)
	}
	if strings.TrimSpace(r.stdout) != "" {
		failf("%s: stdout must be empty when the command fails, got:\n%s", desc, r.stdout)
	}
	if strings.TrimSpace(r.stderr) == "" {
		failf("%s: say what went wrong on stderr", desc)
	}
}

func inode(p string) uint64 {
	fi, err := os.Stat(p)
	if err != nil {
		return 0
	}
	return fi.Sys().(*syscall.Stat_t).Ino
}

func onlyFile(desc, d string) {
	ents, _ := os.ReadDir(d)
	if len(ents) != 1 {
		var names []string
		for _, e := range ents {
			names = append(names, e.Name())
		}
		failf("%s: the fleet file's directory should hold only the fleet file, found %v (temporary files left behind?)", desc, names)
	}
}

// drain starts a drain, optionally signals it after delay, and returns stdout lines, exit
// code, and how long it took to exit after the signal.
func drain(file, name, interval string, sig os.Signal, delay time.Duration) ([]string, int, time.Duration) {
	cmd := exec.Command(fleetctl, "drain", "service", name, "--file", file, "--interval", interval)
	cmd.Env = baseEnv(opts{})
	cmd.Dir = dir
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	must(cmd.Start())
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	var sent time.Time
	if sig != nil {
		select {
		case err := <-done:
			failf("drain exited (%v) before it was signalled; stdout:\n%s\nstderr:\n%s", err, out.String(), errb.String())
		case <-time.After(delay):
		}
		sent = time.Now()
		cmd.Process.Signal(sig)
	}
	var err error
	select {
	case err = <-done:
	case <-time.After(15 * time.Second):
		cmd.Process.Kill()
		failf("drain service %s did not exit within 15s (signal: %v)", name, sig)
	}
	code := 0
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		code = ee.ExitCode()
		if code == -1 {
			failf("drain was killed by the signal instead of handling it (no exit code). Catch SIGINT/SIGTERM and exit 130/143.")
		}
	}
	var took time.Duration
	if sig != nil {
		took = time.Since(sent)
	}
	var lines []string
	for _, l := range strings.Split(strings.TrimRight(out.String(), "\n"), "\n") {
		if l != "" {
			lines = append(lines, strings.TrimSpace(l))
		}
	}
	return lines, code, took
}

func main() {
	fleetctl, dir = os.Args[1], os.Args[2]
	f := filepath.Join(dir, "a", "fleet.json")
	writeFleet(f, fleet)
	o := opts{}

	// 1. get, table and json, flags in every position
	table("get services --file F", run(o, "get", "services", "--file", f), "api", "cache", "web", "worker")
	table("--file=F get services", run(o, "--file="+f, "get", "services"), "api", "cache", "web", "worker")
	items("get services -o json --file F", run(o, "get", "services", "-o", "json", "--file", f), "api", "cache", "web", "worker")
	items("get -o json services --file F", run(o, "get", "-o", "json", "services", "--file", f), "api", "cache", "web", "worker")
	items("--output=json --file F get services", run(o, "--output=json", "--file", f, "get", "services"), "api", "cache", "web", "worker")
	items("get services -l team=core -o json", run(o, "get", "services", "-l", "team=core", "-o", "json", "--file", f), "api", "worker")
	items("get services --selector team=core,tier=batch -o json", run(o, "get", "services", "--selector", "team=core,tier=batch", "-o", "json", "--file", f), "worker")
	items("get services -l team=nobody -o json", run(o, "get", "services", "-l", "team=nobody", "-o", "json", "--file", f))
	table("get services -l team=nobody", run(o, "get", "services", "-l", "team=nobody", "--file", f))
	table("get service api", run(o, "get", "service", "api", "--file", f), "api")
	object("get service cache -o json", run(o, "get", "service", "cache", "-o", "json", "--file", f), fleet[3])
	errExit("get service nope", run(o, "get", "service", "nope", "--file", f), 1)

	// 2. precedence
	f2 := filepath.Join(dir, "b", "fleet.json")
	writeFleet(f2, fleet[:1]) // only web
	f3 := filepath.Join(dir, "c", "fleet.json")
	writeFleet(f3, fleet[1:2]) // only api
	cfg := filepath.Join(dir, "cfg", "fleetctl.json")
	must(os.MkdirAll(filepath.Dir(cfg), 0o755))
	must(os.WriteFile(cfg, []byte(`{"file": "`+f3+`", "output": "json"}`), 0o644))
	table("--file beats FLEETCTL_FILE", run(opts{env: []string{"FLEETCTL_FILE=" + f2}}, "get", "services", "--file", f), "api", "cache", "web", "worker")
	table("FLEETCTL_FILE (no flag)", run(opts{env: []string{"FLEETCTL_FILE=" + f2}}, "get", "services"), "web")
	items("FLEETCTL_CONFIG with file and output", run(opts{env: []string{"FLEETCTL_CONFIG=" + cfg}}, "get", "services"), "api")
	items("FLEETCTL_FILE beats the config file", run(opts{env: []string{"FLEETCTL_CONFIG=" + cfg, "FLEETCTL_FILE=" + f2}}, "get", "services"), "web")
	table("FLEETCTL_OUTPUT=table beats the config file", run(opts{env: []string{"FLEETCTL_CONFIG=" + cfg, "FLEETCTL_OUTPUT=table"}}, "get", "services"), "api")
	table("-o table beats FLEETCTL_OUTPUT=json", run(opts{env: []string{"FLEETCTL_OUTPUT=json"}}, "get", "services", "-o", "table", "--file", f), "api", "cache", "web", "worker")
	items("FLEETCTL_OUTPUT=json", run(opts{env: []string{"FLEETCTL_OUTPUT=json"}}, "get", "services", "--file", f), "api", "cache", "web", "worker")
	table("FLEETCTL_FILE empty is ignored (config file used)", run(opts{env: []string{"FLEETCTL_CONFIG=" + cfg, "FLEETCTL_FILE=", "FLEETCTL_OUTPUT=table"}}, "get", "services"), "api")
	xdg := filepath.Join(dir, "xdg")
	must(os.MkdirAll(filepath.Join(xdg, "fleetctl"), 0o755))
	must(os.WriteFile(filepath.Join(xdg, "fleetctl", "config.json"), []byte(`{"output": "json"}`), 0o644))
	items("config in $XDG_CONFIG_HOME/fleetctl/config.json", run(opts{env: []string{"XDG_CONFIG_HOME=" + xdg}}, "get", "services", "--file", f), "api", "cache", "web", "worker")
	table("default: fleet.json in the current directory", run(opts{cwd: filepath.Dir(f2)}, "get", "services"), "web")
	bad := filepath.Join(dir, "cfg", "bad.json")
	must(os.WriteFile(bad, []byte(`{"output": "json",`), 0o644))
	errExit("a config file that isn't valid JSON", run(opts{env: []string{"FLEETCTL_CONFIG=" + bad}}, "get", "services", "--file", f), 3)
	must(os.WriteFile(bad, []byte(`{"output": "json", "namespace": "prod"}`), 0o644))
	errExit("a config file with an unknown key", run(opts{env: []string{"FLEETCTL_CONFIG=" + bad}}, "get", "services", "--file", f), 3)
	errExit("FLEETCTL_CONFIG pointing at nothing is fine, but then fleet.json is missing", run(opts{env: []string{"FLEETCTL_CONFIG=" + filepath.Join(dir, "none.json")}}, "get", "services"), 3)

	// 3. data errors
	errExit("--file pointing at a missing file", run(o, "get", "services", "--file", filepath.Join(dir, "missing.json")), 3)
	broken := filepath.Join(dir, "broken.json")
	must(os.WriteFile(broken, []byte(`{"services": [`), 0o644))
	errExit("--file pointing at invalid JSON", run(o, "get", "services", "--file", broken), 3)

	// 4. scale
	before, _ := os.ReadFile(f)
	ino := inode(f)
	r := run(o, "scale", "service", "api", "--replicas", "5", "--dry-run", "--file", f)
	ok("scale service api --replicas 5 --dry-run", r)
	if strings.TrimSpace(r.stdout) != "service/api scaled to 5 (dry run)" {
		failf("scale --dry-run: stdout %q, want \"service/api scaled to 5 (dry run)\"", strings.TrimSpace(r.stdout))
	}
	if after, _ := os.ReadFile(f); !bytes.Equal(before, after) || inode(f) != ino {
		failf("scale --dry-run changed the fleet file")
	}
	r = run(o, "--file", f, "scale", "service", "api", "--replicas", "5")
	ok("scale service api --replicas 5", r)
	if strings.TrimSpace(r.stdout) != "service/api scaled to 5" {
		failf("scale: stdout %q, want \"service/api scaled to 5\"", strings.TrimSpace(r.stdout))
	}
	m := readFleet("after scale", f)
	if m["api"].Replicas != 5 || len(m) != 4 || m["web"].Replicas != 2 || m["api"].Image != fleet[1].Image || m["api"].Labels["tier"] != "backend" {
		failf("after scale service api --replicas 5, the fleet file holds %+v; want api at 5 and everything else unchanged", m)
	}
	if inode(f) == ino {
		failf("scale rewrote the fleet file in place (same inode). Write a temporary file next to it and rename it over the old one.")
	}
	onlyFile("after scale", filepath.Dir(f))
	want := fleet[2]
	want.Replicas = 0
	object("scale service worker --replicas=0 -o json", run(o, "scale", "service", "worker", "--replicas=0", "-o", "json", "--file", f), want)
	if readFleet("after scale to 0", f)["worker"].Replicas != 0 {
		failf("scale service worker --replicas=0 did not write replicas 0")
	}
	writeFleet(f, fleet)
	before, _ = os.ReadFile(f)
	errExit("scale service nope --replicas 1", run(o, "scale", "service", "nope", "--replicas", "1", "--file", f), 1)

	// 5. usage errors
	for _, args := range [][]string{
		{},
		{"--file", f},
		{"get", "--file", f},
		{"get", "pods", "--file", f},
		{"get", "service", "--file", f},
		{"get", "service", "api", "web", "--file", f},
		{"frobnicate", "services", "--file", f},
		{"get", "services", "-o", "yaml", "--file", f},
		{"get", "services", "--bogus", "--file", f},
		{"get", "services", "-l", "team", "--file", f},
		{"scale", "service", "api", "--file", f},
		{"scale", "service", "api", "--replicas", "-1", "--file", f},
		{"scale", "service", "api", "--replicas", "many", "--file", f},
		{"drain", "service", "api", "--interval", "soon", "--file", f},
	} {
		errExit("fleetctl "+strings.Join(args, " "), run(o, args...), 2)
	}
	if after, _ := os.ReadFile(f); !bytes.Equal(before, after) {
		failf("a failed command changed the fleet file")
	}

	// 6. drain to completion
	lines, code, _ := drain(f, "web", "50ms", nil, 0)
	if code != 0 || !reflect.DeepEqual(lines, []string{"service/web replicas=1", "service/web replicas=0"}) {
		failf("drain service web --interval 50ms (2 replicas): exit %d, stdout %q; want exit 0 and the lines service/web replicas=1, service/web replicas=0", code, lines)
	}
	if readFleet("after drain", f)["web"].Replicas != 0 {
		failf("after a completed drain, web should have 0 replicas in the file")
	}
	onlyFile("after drain", filepath.Dir(f))

	// 7. drain interrupted by SIGINT after one step
	big := append([]svc(nil), fleet...)
	big[1].Replicas = 10
	writeFleet(f, big)
	lines, code, took := drain(f, "api", "2s", syscall.SIGINT, 2600*time.Millisecond)
	if code != 130 {
		failf("drain interrupted by SIGINT: exit %d, want 130", code)
	}
	if took > 700*time.Millisecond {
		failf("drain --interval 2s took %v to exit after SIGINT; cut the wait short instead of sleeping it out", took.Round(10*time.Millisecond))
	}
	got := readFleet("after SIGINT", f)["api"].Replicas
	if got != 9 || !reflect.DeepEqual(lines, []string{"service/api replicas=9"}) {
		failf("drain --interval 2s, SIGINT after 2.6s: the file has api at %d and stdout was %q; want exactly one completed step (9 replicas)", got, lines)
	}
	onlyFile("after SIGINT", filepath.Dir(f))

	// 8. drain interrupted by SIGTERM before any step
	writeFleet(f, big)
	lines, code, took = drain(f, "api", "2s", syscall.SIGTERM, 600*time.Millisecond)
	if code != 143 {
		failf("drain interrupted by SIGTERM: exit %d, want 143", code)
	}
	if took > 700*time.Millisecond {
		failf("drain took %v to exit after SIGTERM", took.Round(10*time.Millisecond))
	}
	if got := readFleet("after SIGTERM", f)["api"].Replicas; got != 10 || len(lines) != 0 {
		failf("drain --interval 2s, SIGTERM after 0.6s: api has %d replicas and stdout was %q; want 10 and nothing (no step completed)", got, lines)
	}

	// 9. drain of a service already at 0, and of a missing one
	big[3].Replicas = 0
	writeFleet(f, big)
	lines, code, _ = drain(f, "cache", "5s", nil, 0)
	if code != 0 || len(lines) != 0 {
		failf("drain of a service already at 0: exit %d, stdout %q; want exit 0 at once and no output", code, lines)
	}
	errExit("drain service nope", run(o, "drain", "service", "nope", "--file", f), 1)
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "running fleetctl black-box (this takes about 20 seconds)"
mkdir -p "$T/data"
"$T/checker.bin" "$T/fleetctl" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the checker could not set up its files."; }
[ $rc = 0 ] || { show "$T/.out"; fail "fleetctl does not meet the contract."; }

pass "fleetctl parses flags anywhere, resolves settings in the right order, keeps stdout for data, writes atomically and stops promptly on SIGINT and SIGTERM."
