#!/usr/bin/env bash
# Grades the contract verifier in work/. Everything runs on a temporary copy, offline:
#   1. go build, gofmt, go vet
#   2. tests, written below, are added as an external test package (contract_test). They
#      run your Verify with a fixed contract against a small provider, first as written
#      (no mismatches allowed), then broken in one way at a time (renamed and retyped
#      fields, a failing regex, a short array, a wrong header, a wrong status, a body that
#      isn't JSON, a missing provider state), and compare the mismatches you report:
#      which interaction, which path. They also check that changes a consumer doesn't
#      care about (extra fields, other values where only the type matters) pass.
#   3. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package contract_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"sort"
	"strings"
	"sync"
	"testing"

	"example.com/contract"
)

const zzContract = `{
  "consumer": "web", "provider": "items",
  "interactions": [
    {
      "description": "get item",
      "provider_state": "item itm_1 exists",
      "request": {"method": "GET", "path": "/v1/items/itm_1", "headers": {"Accept": "application/json"}},
      "response": {
        "status": 200,
        "headers": {"Content-Type": "application/json", "Cache-Control": "no-cache"},
        "body": {"id": "itm_1", "sku": "BOLT-M6", "quantity": 120, "tags": ["metal"],
                 "dims": {"w": 1.5, "h": 2, "unit": "cm"}, "colors": ["red", "blue"]},
        "matchers": {
          "body.id": {"match": "regex", "regex": "^itm_[0-9]+$"},
          "body.quantity": {"match": "type"},
          "body.tags": {"match": "type", "min": 1},
          "body.dims": {"match": "type"}
        }
      }
    },
    {
      "description": "missing item",
      "request": {"method": "GET", "path": "/v1/items/itm_404"},
      "response": {
        "status": 404,
        "headers": {"Content-Type": "application/problem+json"},
        "body": {"status": 404}
      }
    },
    {
      "description": "create item",
      "request": {"method": "POST", "path": "/v1/items?dry_run=false", "body": {"sku": "NUT-1", "quantity": 5}},
      "response": {
        "status": 201,
        "body": {"id": "itm_2", "sku": "NUT-1", "active": true, "note": null},
        "matchers": {"body.id": {"match": "regex", "regex": "^itm_[0-9]+$"}}
      }
    },
    {
      "description": "list items",
      "provider_state": "two items exist",
      "request": {"method": "GET", "path": "/v1/items"},
      "response": {
        "status": 200,
        "body": {"items": [{"id": "itm_1", "quantity": 1, "labels": [{"k": "a"}]}], "next_cursor": null},
        "matchers": {
          "body.items": {"match": "type", "min": 2},
          "body.items[*].id": {"match": "regex", "regex": "^itm_[0-9]+$"}
        }
      }
    },
    {
      "description": "delete item",
      "provider_state": "item itm_1 exists",
      "request": {"method": "DELETE", "path": "/v1/items/itm_1"},
      "response": {"status": 204}
    }
  ]
}`

// zzProvider is a small items API. Each field is one way to break it.
type zzProvider struct {
	mu    sync.Mutex
	items map[string]map[string]any
	calls []string

	quantityAsString, renameTags, emptyTags, badID, otherSKU, plainText404, charset, extraFields,
	otherQuantity, badListID, oneItem, dimsWString, status500GetItem, notJSON, noCacheHeader,
	listLabelsKeyRenamed, colorsReordered, activeAsString, noteMissing bool
}

func (p *zzProvider) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.calls = append(p.calls, r.Method+" "+r.URL.String())
	js := func(status int, v any) {
		ct := "application/json"
		if p.charset {
			ct += "; charset=utf-8"
		}
		w.Header().Set("Content-Type", ct)
		w.WriteHeader(status)
		json.NewEncoder(w).Encode(v)
	}
	switch {
	case r.Method == "GET" && r.URL.Path == "/v1/items/itm_1":
		if p.status500GetItem {
			w.WriteHeader(500)
			return
		}
		it, ok := p.items["itm_1"]
		if !ok {
			w.Header().Set("Content-Type", "application/problem+json")
			w.WriteHeader(404)
			return
		}
		if r.Header.Get("Accept") != "application/json" {
			w.WriteHeader(406)
			return
		}
		if !p.noCacheHeader {
			w.Header().Set("Cache-Control", "no-cache")
		}
		if p.notJSON {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(200)
			io.WriteString(w, "<html>oops</html>")
			return
		}
		js(200, it)
	case r.Method == "GET" && r.URL.Path == "/v1/items/itm_404":
		ct := "application/problem+json"
		if p.plainText404 {
			ct = "text/plain"
		}
		w.Header().Set("Content-Type", ct)
		w.WriteHeader(404)
		io.WriteString(w, `{"type":"about:blank","title":"Not Found","status":404}`)
	case r.Method == "POST" && r.URL.Path == "/v1/items":
		if mt, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); mt != "application/json" || r.URL.Query().Get("dry_run") != "false" {
			w.WriteHeader(415)
			return
		}
		var in map[string]any
		if json.NewDecoder(r.Body).Decode(&in) != nil || in["sku"] != "NUT-1" || in["quantity"] != 5.0 {
			w.WriteHeader(400)
			return
		}
		out := map[string]any{"id": "itm_77", "sku": "NUT-1", "active": true, "note": nil, "quantity": 5}
		if p.activeAsString {
			out["active"] = "true"
		}
		if p.noteMissing {
			delete(out, "note")
		}
		js(201, out)
	case r.Method == "GET" && r.URL.Path == "/v1/items":
		var list []any
		var ids []string
		for id := range p.items {
			ids = append(ids, id)
		}
		sort.Strings(ids)
		for _, id := range ids {
			lk := "k"
			if p.listLabelsKeyRenamed {
				lk = "key"
			}
			list = append(list, map[string]any{"id": id, "quantity": 3, "labels": []any{map[string]any{lk: "x"}, map[string]any{lk: "y"}}})
		}
		if p.badListID && len(list) > 1 {
			list[1].(map[string]any)["id"] = "item-2"
		}
		js(200, map[string]any{"items": list, "next_cursor": nil})
	case r.Method == "DELETE" && r.URL.Path == "/v1/items/itm_1":
		if _, ok := p.items["itm_1"]; !ok {
			w.WriteHeader(404)
			return
		}
		delete(p.items, "itm_1")
		w.WriteHeader(204)
	default:
		w.WriteHeader(404)
	}
}

func (p *zzProvider) itm1() map[string]any {
	it := map[string]any{"id": "itm_1", "sku": "BOLT-M6", "quantity": 120, "tags": []any{"metal"},
		"dims": map[string]any{"w": 1.5, "h": 2, "unit": "cm"}, "colors": []any{"red", "blue"}}
	switch {
	case p.quantityAsString:
		it["quantity"] = "120"
	case p.otherQuantity:
		it["quantity"] = 7
	}
	if p.renameTags {
		delete(it, "tags")
		it["labels"] = []any{"metal"}
	}
	if p.emptyTags {
		it["tags"] = []any{}
	}
	if p.badID {
		it["id"] = "item-1"
	}
	if p.otherSKU {
		it["sku"] = "BOLT-M8"
	}
	if p.extraFields {
		it["warehouse"] = "east"
		it["dims"].(map[string]any)["d"] = 9
	}
	if p.dimsWString {
		it["dims"].(map[string]any)["w"] = "1.5"
	}
	if p.colorsReordered {
		it["colors"] = []any{"blue", "red"}
	}
	return it
}

func (p *zzProvider) states() map[string]contract.StateFunc {
	return map[string]contract.StateFunc{
		"item itm_1 exists": func() error {
			p.mu.Lock()
			defer p.mu.Unlock()
			p.calls = append(p.calls, "STATE item itm_1 exists")
			p.items = map[string]map[string]any{"itm_1": p.itm1()}
			return nil
		},
		"two items exist": func() error {
			p.mu.Lock()
			defer p.mu.Unlock()
			p.calls = append(p.calls, "STATE two items exist")
			p.items = map[string]map[string]any{"itm_1": p.itm1(), "itm_2": p.itm1()}
			return nil
		},
	}
}

func zzLoad(t *testing.T) contract.Contract {
	t.Helper()
	var c contract.Contract
	if err := json.Unmarshal([]byte(zzContract), &c); err != nil {
		t.Fatal(err)
	}
	return c
}

func zzKeys(ms []contract.Mismatch) []string {
	var out []string
	for _, m := range ms {
		out = append(out, m.Interaction+" @ "+m.Path)
	}
	sort.Strings(out)
	return out
}

func zzRun(t *testing.T, name string, p *zzProvider, states map[string]contract.StateFunc, want ...string) {
	t.Helper()
	if states == nil {
		states = p.states()
	}
	ms := contract.Verify(zzLoad(t), p, states)
	got := zzKeys(ms)
	sort.Strings(want)
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		var lines []string
		for _, m := range ms {
			lines = append(lines, "    "+m.String())
		}
		w := strings.Join(want, "\n    ")
		if w == "" {
			w = "(none)"
		}
		if len(lines) == 0 {
			lines = []string{"    (none)"}
		}
		t.Fatalf("%s:\n  want mismatches (interaction @ path):\n    %s\n  got:\n%s", name, w, strings.Join(lines, "\n"))
	}
	for _, m := range ms {
		if m.Detail == "" {
			t.Fatalf("%s: mismatch %s @ %s has no Detail", name, m.Interaction, m.Path)
		}
	}
}

func TestZZHonouredContract(t *testing.T) {
	p := &zzProvider{}
	zzRun(t, "a provider that honours the contract", p, nil)
	want := []string{
		"STATE item itm_1 exists", "GET /v1/items/itm_1", "GET /v1/items/itm_404", "POST /v1/items?dry_run=false",
		"STATE two items exist", "GET /v1/items", "STATE item itm_1 exists", "DELETE /v1/items/itm_1",
	}
	if fmt.Sprint(p.calls) != fmt.Sprint(want) {
		t.Fatalf("calls reaching the provider, in order:\n  got  %v\n  want %v\n(each interaction's provider state is set up right before it, and every interaction runs once)", p.calls, want)
	}
}

func TestZZChangesTheConsumerDoesNotCareAbout(t *testing.T) {
	zzRun(t, "extra fields in objects", &zzProvider{extraFields: true}, nil)
	zzRun(t, "another quantity (only its type matters)", &zzProvider{otherQuantity: true}, nil)
	zzRun(t, "Content-Type with a charset parameter", &zzProvider{charset: true}, nil)
}

func TestZZBrokenProviders(t *testing.T) {
	zzRun(t, "quantity became a string", &zzProvider{quantityAsString: true}, nil, "get item @ body.quantity")
	zzRun(t, "tags renamed to labels", &zzProvider{renameTags: true}, nil, "get item @ body.tags")
	zzRun(t, "tags empty but the matcher wants at least 1", &zzProvider{emptyTags: true}, nil, "get item @ body.tags")
	zzRun(t, "id no longer matches the regex", &zzProvider{badID: true}, nil, "get item @ body.id")
	zzRun(t, "sku has another value (no matcher: exact)", &zzProvider{otherSKU: true}, nil, "get item @ body.sku")
	zzRun(t, "a nested field under a type matcher changed type", &zzProvider{dimsWString: true}, nil, "get item @ body.dims.w")
	zzRun(t, "an array without a matcher in another order", &zzProvider{colorsReordered: true}, nil, "get item @ body.colors[0]", "get item @ body.colors[1]")
	zzRun(t, "the 404 is text/plain", &zzProvider{plainText404: true}, nil, "missing item @ header.Content-Type")
	zzRun(t, "Cache-Control is gone", &zzProvider{noCacheHeader: true}, nil, "get item @ header.Cache-Control")
	zzRun(t, "a boolean became a string", &zzProvider{activeAsString: true}, nil, "create item @ body.active")
	zzRun(t, "a field that must be null is missing", &zzProvider{noteMissing: true}, nil, "create item @ body.note")
	zzRun(t, "the second list element's id breaks the [*] regex", &zzProvider{badListID: true}, nil, "list items @ body.items[1].id")
	zzRun(t, "a key inside nested list elements renamed", &zzProvider{listLabelsKeyRenamed: true}, nil,
		"list items @ body.items[0].labels[0].k", "list items @ body.items[0].labels[1].k",
		"list items @ body.items[1].labels[0].k", "list items @ body.items[1].labels[1].k")
	zzRun(t, "get item answers 500 (only the status is reported)", &zzProvider{status500GetItem: true}, nil, "get item @ status")
	zzRun(t, "get item's body is not JSON", &zzProvider{notJSON: true}, nil, "get item @ body")
	zzRun(t, "two faults in two interactions", &zzProvider{badID: true, plainText404: true}, nil, "get item @ body.id", "missing item @ header.Content-Type")
}

func TestZZProviderStates(t *testing.T) {
	p := &zzProvider{}
	states := p.states()
	delete(states, "two items exist")
	zzRun(t, "no handler for one provider state", p, states, "list items @ state")
	for _, c := range p.calls {
		if c == "GET /v1/items" {
			t.Fatalf("an interaction whose provider state couldn't be set up was still sent")
		}
	}

	p = &zzProvider{}
	states = p.states()
	states["two items exist"] = func() error {
		p.mu.Lock()
		p.items = map[string]map[string]any{"itm_1": p.itm1()} // only one
		p.mu.Unlock()
		return nil
	}
	zzRun(t, "the state sets up one item but the consumer needs at least 2", p, states, "list items @ body.items")

	p = &zzProvider{}
	states = p.states()
	states["two items exist"] = func() error { return errors.New("database unavailable") }
	zzRun(t, "a state handler that fails", p, states, "list items @ state")
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|\s{2,}\S.*|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the verifier reports exactly the changes that break a consumer, at the right paths, and ignores the ones that don't."
