#!/usr/bin/env bash
# Grades the mlint manifest linter in work/. Everything runs on a temporary copy, offline:
#   1. gofmt (your files, not vendor/), go vet, go test -race (your own tests, if any)
#   2. mlint is built with GOFLAGS=-mod=vendor and GOPROXY=off, then a checker program (written
#      below) writes hidden manifest fixtures and configs, runs mlint on them, and compares
#      the findings (as a set), document counts, -list output (as JSON values), stdout/stderr
#      separation and exit codes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor/ is missing. The YAML library is vendored there; copy it back from starter/vendor/."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "gofmt, go vet, go test -race (offline, vendored modules)"
unformatted=$(find . -name '*.go' -not -path './vendor/*' -print0 | xargs -0 -r gofmt -l 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
export GOFLAGS=-mod=vendor GOPROXY=off
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems (or the module doesn't build offline from vendor/)."; }
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
go build -o "$T/mlint" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o mlint . failed (the main package must be at the root of work/)."; }
unset GOFLAGS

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
	"sort"
	"strings"
	"time"
)

var mlint, dir string

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

const apps = `# rendered by a template engine
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  labels:
    app.kubernetes.io/name: web
    team: storefront
spec:
  replicas: 3
  template:
    spec:
      initContainers:
        - name: migrate
          image: registry.example.com:5000/store/migrate
          resources:
            limits: {cpu: 100m, memory: 64Mi}
      containers:
        - name: nginx
          image: nginx:1.27
          resources:
            limits:
              cpu: 500m
        - name: app
          image: registry.example.com:5000/store/web:2.3.1
          resources:
            limits: {cpu: "1", memory: 256Mi}
---
---
# only a comment in this one
---
apiVersion: v1
kind: Service
metadata:
  name: web
  labels:
    app.kubernetes.io/name: web
spec:
  ports: [{port: 80}]
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: report
  labels:
    app.kubernetes.io/name: ""
    team: finance
spec:
  schedule: "0 3 * * *"
  jobTemplate:
    spec:
      template:
        spec:
          containers:
            - name: report
              image: tools/report:latest
            - name: pinned
              image: tools/report@sha256:0123abcd
              resources: {limits: {cpu: 1, memory: 1Gi}}
---
null
---
kind: ConfigMap
metadata:
  labels: {app.kubernetes.io/name: x, team: y}
data: {}
---
apiVersion: v1
kind: Pod
metadata:
  name: debug
  labels: {app.kubernetes.io/name: debug}
spec:
  containers:
    - name: shell
      image: busybox
      resources: {limits: {cpu: 100m, memory: 32Mi}}
`

const piped = `apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: db
spec:
  template:
    spec:
      containers:
        - name: pg
          image: postgres:16
          resources: {limits: {memory: 1Gi}}
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: agent, labels: {app.kubernetes.io/name: agent}}
spec:
  template:
    spec:
      containers:
        - {name: agent, image: "agent:latest", resources: {limits: {cpu: 50m, memory: 50Mi}}}
---
apiVersion: v1
kind: Secret
metadata: {name: creds}
---
apiVersion: batch/v1
kind: Job
metadata: {name: once, labels: {app.kubernetes.io/name: once}}
spec:
  template:
    spec:
      containers: [{name: run, image: "tools/run:v1"}]
---
apiVersion: 1
kind: ReplicaSet
metadata: {name: rs}
---
apiVersion: apps/v1
kind: ReplicaSet
spec: {}
`

const clean = `apiVersion: apps/v1
kind: Deployment
metadata:
  name: ok
  labels: {app.kubernetes.io/name: ok}
spec:
  template:
    spec:
      containers:
        - name: c
          image: "registry.example.com:5000/ok:1.0@sha256:feed"
          resources: {limits: {cpu: 1, memory: 1Gi}}
---
apiVersion: v1
kind: Namespace
metadata: {name: ok, labels: {app.kubernetes.io/name: ok}}
`

const listIn = `---
apiVersion: v1
kind: ConfigMap
metadata:
  name: base
  labels: &lbl
    app.kubernetes.io/name: shop
    tier: "1"
data:
  flag: "true"
  mode: on
  ratio: 0.5
  big: 9007199254740993
  empty: null
  list: [a, 2, false]
---
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: copy
  labels: *lbl
`

const listWant = `{"apiVersion":"v1","kind":"List","items":[
 {"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"base","labels":{"app.kubernetes.io/name":"shop","tier":"1"}},
  "data":{"flag":"true","mode":"on","ratio":0.5,"big":9007199254740993,"empty":null,"list":["a",2,false]}},
 {"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"copy","labels":{"app.kubernetes.io/name":"shop","tier":"1"}}}]}`

const broken = `apiVersion: v1
kind: ConfigMap
metadata: {name: fine}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: broken
   labels: {}
`

type result struct {
	stdout, stderr string
	code           int
}

func write(name, content string) string {
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	return p
}

func run(stdin string, args ...string) result {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, mlint, args...)
	cmd.Dir = dir
	cmd.Stdin = strings.NewReader(stdin)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	if ctx.Err() != nil {
		failf("mlint %s did not finish within 20s.", strings.Join(args, " "))
	}
	r := result{stdout: out.String(), stderr: errb.String()}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("could not run mlint: %v", err)
	}
	return r
}

type finding struct {
	File   string `json:"file"`
	Doc    int    `json:"doc"`
	Kind   string `json:"kind"`
	Name   string `json:"name"`
	Rule   string `json:"rule"`
	Detail string `json:"detail"`
}

func (f finding) String() string {
	return fmt.Sprintf("%s doc %d %s/%s %s %s", f.File, f.Doc, f.Kind, f.Name, f.Rule, f.Detail)
}

func report(desc string, r result) (int, []string) {
	var raw map[string]json.RawMessage
	if err := json.Unmarshal([]byte(r.stdout), &raw); err != nil {
		failf("%s: stdout is not one JSON object (%v). stdout:\n%s\nstderr:\n%s", desc, err, r.stdout, r.stderr)
	}
	var docs int
	if err := json.Unmarshal(raw["documents"], &docs); err != nil {
		failf("%s: \"documents\" must be an integer, got %s", desc, raw["documents"])
	}
	fr := bytes.TrimSpace(raw["findings"])
	if len(fr) == 0 || fr[0] != '[' {
		failf("%s: \"findings\" must be a JSON array (use [] when empty), got %s", desc, raw["findings"])
	}
	var fs []finding
	if err := json.Unmarshal(fr, &fs); err != nil {
		failf("%s: findings do not have the contract's fields and types: %v", desc, err)
	}
	var out []string
	for _, f := range fs {
		out = append(out, f.String())
	}
	sort.Strings(out)
	return docs, out
}

func expect(desc string, r result, wantCode, wantDocs int, want []finding) {
	if r.code != wantCode {
		failf("%s: exit %d, want %d. stderr:\n%s", desc, r.code, wantCode, r.stderr)
	}
	docs, got := report(desc, r)
	var w []string
	for _, f := range want {
		w = append(w, f.String())
	}
	sort.Strings(w)
	if docs != wantDocs {
		failf("%s: documents is %d, want %d (empty documents are not counted)", desc, docs, wantDocs)
	}
	if !reflect.DeepEqual(got, w) && !(len(got) == 0 && len(w) == 0) {
		var missing, extra []string
		in := func(s string, l []string) bool {
			for _, x := range l {
				if x == s {
					return true
				}
			}
			return false
		}
		for _, s := range w {
			if !in(s, got) {
				missing = append(missing, s)
			}
		}
		for _, s := range got {
			if !in(s, w) {
				extra = append(extra, s)
			}
		}
		failf("%s: findings differ.\n    missing (expected, not reported):\n      %s\n    unexpected (reported, not expected):\n      %s",
			desc, strings.Join(missing, "\n      "), strings.Join(extra, "\n      "))
	}
}

func hardError(desc string, r result, mention string) {
	if r.code != 2 {
		failf("%s: exit %d, want 2. stderr:\n%s", desc, r.code, r.stderr)
	}
	if strings.TrimSpace(r.stdout) != "" {
		failf("%s: stdout must be empty on a hard error, got:\n%s", desc, r.stdout)
	}
	if mention != "" && !strings.Contains(r.stderr, mention) {
		failf("%s: stderr should mention %q, got:\n%s", desc, mention, r.stderr)
	}
}

func main() {
	mlint, dir = os.Args[1], os.Args[2]
	write("apps.yaml", apps)
	write("clean.yaml", clean)

	F := func(file string, doc int, kind, name, rule, detail string) finding {
		return finding{file, doc, kind, name, rule, detail}
	}
	const nl = "app.kubernetes.io/name"

	// 1. defaults, two inputs, one on stdin
	r := run(piped, "apps.yaml", "-")
	expect("mlint apps.yaml - (defaults)", r, 1, 11, []finding{
		F("apps.yaml", 1, "Deployment", "web", "latest-tag", "migrate"),
		F("apps.yaml", 1, "Deployment", "web", "no-limits", "nginx"),
		F("apps.yaml", 3, "CronJob", "report", "missing-label", nl),
		F("apps.yaml", 3, "CronJob", "report", "no-limits", "report"),
		F("apps.yaml", 3, "CronJob", "report", "latest-tag", "report"),
		F("apps.yaml", 4, "ConfigMap", "", "missing-field", "apiVersion"),
		F("apps.yaml", 4, "ConfigMap", "", "missing-field", "metadata.name"),
		F("apps.yaml", 5, "Pod", "debug", "latest-tag", "shell"),
		F("-", 1, "StatefulSet", "db", "missing-label", nl),
		F("-", 1, "StatefulSet", "db", "no-limits", "pg"),
		F("-", 2, "DaemonSet", "agent", "latest-tag", "agent"),
		F("-", 3, "Secret", "creds", "missing-label", nl),
		F("-", 4, "Job", "once", "no-limits", "run"),
		F("-", 5, "ReplicaSet", "rs", "missing-field", "apiVersion"),
		F("-", 6, "ReplicaSet", "", "missing-field", "metadata.name"),
	})

	// 2. a config that overrides everything
	write("strict.yaml", "requiredLabels: [team]\nallowLatestTag: true\nskipKinds: [CronJob]\n")
	r = run("", "-config", "strict.yaml", "apps.yaml")
	expect("mlint -config (requiredLabels: [team], allowLatestTag: true, skipKinds: [CronJob]) apps.yaml", r, 1, 5, []finding{
		F("apps.yaml", 1, "Deployment", "web", "no-limits", "nginx"),
		F("apps.yaml", 2, "Service", "web", "missing-label", "team"),
		F("apps.yaml", 4, "ConfigMap", "", "missing-field", "apiVersion"),
		F("apps.yaml", 4, "ConfigMap", "", "missing-field", "metadata.name"),
		F("apps.yaml", 5, "Pod", "debug", "missing-label", "team"),
	})

	// 3. a config that sets one key: the others keep their defaults
	write("partial.yaml", "# only skip some kinds\nskipKinds:\n  - Service\n  - ConfigMap\n  - Pod\n  - CronJob\n")
	r = run("", "-config", "partial.yaml", "apps.yaml")
	expect("mlint -config (only skipKinds set) apps.yaml", r, 1, 5, []finding{
		F("apps.yaml", 1, "Deployment", "web", "latest-tag", "migrate"),
		F("apps.yaml", 1, "Deployment", "web", "no-limits", "nginx"),
	})
	write("nolabels.yaml", "requiredLabels: []\n")
	r = run(piped, "-config", "nolabels.yaml", "-")
	expect("mlint -config (requiredLabels: []) -", r, 1, 6, []finding{
		F("-", 1, "StatefulSet", "db", "no-limits", "pg"),
		F("-", 2, "DaemonSet", "agent", "latest-tag", "agent"),
		F("-", 4, "Job", "once", "no-limits", "run"),
		F("-", 5, "ReplicaSet", "rs", "missing-field", "apiVersion"),
		F("-", 6, "ReplicaSet", "", "missing-field", "metadata.name"),
	})

	// 4. clean input
	r = run("", "clean.yaml")
	expect("mlint clean.yaml (digest-pinned image behind a registry port)", r, 0, 2, nil)

	// 5. -list
	write("list.yaml", listIn)
	r = run("", "-list", "list.yaml")
	if r.code != 0 {
		failf("mlint -list list.yaml: exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	var got, want any
	d := json.NewDecoder(strings.NewReader(r.stdout))
	d.UseNumber()
	if err := d.Decode(&got); err != nil {
		failf("mlint -list: stdout is not JSON (%v):\n%s", err, r.stdout)
	}
	d = json.NewDecoder(strings.NewReader(listWant))
	d.UseNumber()
	d.Decode(&want)
	if !reflect.DeepEqual(got, want) {
		g, _ := json.Marshal(got)
		w, _ := json.Marshal(want)
		failf("mlint -list list.yaml: output differs as JSON.\n    got:  %s\n    want: %s\n    (check how numbers, booleans and the unquoted 'on' were converted)", g, w)
	}

	// 6. hard errors
	write("broken.yaml", broken)
	hardError("mlint clean.yaml broken.yaml (invalid YAML in document 2)", run("", "clean.yaml", "broken.yaml"), "broken.yaml")
	hardError("mlint -list broken.yaml", run("", "-list", "broken.yaml"), "broken.yaml")
	write("seq.yaml", "apiVersion: v1\nkind: Namespace\nmetadata: {name: a}\n---\n- just\n- a list\n")
	hardError("mlint seq.yaml (a document that is a list, not a mapping)", run("", "seq.yaml"), "seq.yaml")
	hardError("mlint missing.yaml", run("", "missing.yaml"), "missing.yaml")
	hardError("mlint (no files)", run(""), "")
	write("typo.yaml", "requiredLabels: [team]\nallowLatestTags: true\n")
	hardError("mlint -config typo.yaml (unknown key allowLatestTags)", run("", "-config", "typo.yaml", "clean.yaml"), "allowLatestTags")
	write("wrongtype.yaml", "requiredLabels: team\n")
	hardError("mlint -config wrongtype.yaml (requiredLabels: team)", run("", "-config", "wrongtype.yaml", "clean.yaml"), "")
	hardError("mlint -config nope.yaml", run("", "-config", "nope.yaml", "clean.yaml"), "")
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "running mlint on hidden fixtures"
mkdir -p "$T/data"
"$T/checker.bin" "$T/mlint" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the checker could not write its fixtures."; }
[ $rc = 0 ] || { show "$T/.out"; fail "mlint does not meet the contract."; }

pass "mlint reads multi-document YAML, applies every rule and the config, converts to a JSON List, and fails hard on broken input."
