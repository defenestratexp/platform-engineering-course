#!/usr/bin/env bash
# Grades the Inventory API in work/ against openapi.yaml. Everything runs on a temporary
# copy, offline:
#   1. go build, gofmt, go vet
#   2. contract tests, written below, are added as an external test package
#      (inventory_test). They start the handler from inventory.New behind a real HTTP
#      server and act as API clients: status codes, headers, problem+json bodies,
#      ETag/If-Match/If-None-Match, Idempotency-Key replays, cursor walks with inserts and
#      deletes in between, concurrent writers, and the rate limiter.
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
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_contract_test.go" <<'GO'
package inventory_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"example.com/inventory"
)

type zzAPI struct {
	t   *testing.T
	url string
}

type zzResp struct {
	status int
	h      http.Header
	body   []byte
}

func zzStart(t *testing.T, cfg inventory.Config) *zzAPI {
	t.Helper()
	h := inventory.New(cfg)
	if h == nil {
		t.Fatalf("inventory.New returned nil")
	}
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return &zzAPI{t: t, url: srv.URL}
}

// do sends a request. hdr is "Name: value" pairs; a body is sent as application/json
// unless hdr sets Content-Type.
func (a *zzAPI) do(method, path, body string, hdr ...string) zzResp {
	a.t.Helper()
	var rd io.Reader
	if body != "" {
		rd = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, a.url+path, rd)
	if err != nil {
		a.t.Fatal(err)
	}
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	for _, kv := range hdr {
		k, v, _ := strings.Cut(kv, ": ")
		req.Header.Set(k, v)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		a.t.Fatalf("%s %s: %v", method, path, err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return zzResp{res.StatusCode, res.Header, b}
}

func (r zzResp) String() string {
	b := string(r.body)
	if len(b) > 300 {
		b = b[:300] + "..."
	}
	return fmt.Sprintf("%d %s", r.status, strings.TrimSpace(b))
}

func (a *zzAPI) want(r zzResp, status int, what string) {
	a.t.Helper()
	if r.status != status {
		a.t.Fatalf("%s: got %s; want status %d", what, r, status)
	}
}

// problem checks an RFC 9457 error response.
func (a *zzAPI) problem(r zzResp, status int, what string) map[string]any {
	a.t.Helper()
	a.want(r, status, what)
	if ct := r.h.Get("Content-Type"); !strings.HasPrefix(ct, "application/problem+json") {
		a.t.Fatalf("%s: Content-Type %q; every error is application/problem+json (RFC 9457)", what, ct)
	}
	var p map[string]any
	if err := json.Unmarshal(r.body, &p); err != nil {
		a.t.Fatalf("%s: problem body is not a JSON object: %v", what, err)
	}
	if s, ok := p["status"].(float64); !ok || int(s) != status {
		a.t.Fatalf("%s: problem member \"status\" is %v; want %d, the HTTP status", what, p["status"], status)
	}
	if s, _ := p["title"].(string); s == "" {
		a.t.Fatalf("%s: problem has no \"title\"", what)
	}
	if s, _ := p["type"].(string); s == "" {
		a.t.Fatalf("%s: problem has no \"type\"", what)
	}
	return p
}

type zzItem struct {
	ID        string    `json:"id"`
	SKU       string    `json:"sku"`
	Name      string    `json:"name"`
	Quantity  int       `json:"quantity"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

func (a *zzAPI) item(r zzResp, what string) zzItem {
	a.t.Helper()
	if ct := r.h.Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		a.t.Fatalf("%s: Content-Type %q, want application/json", what, ct)
	}
	var it zzItem
	if err := json.Unmarshal(r.body, &it); err != nil {
		a.t.Fatalf("%s: body is not an Item: %v (%s)", what, err, r)
	}
	if it.ID == "" || it.SKU == "" || it.CreatedAt.IsZero() || it.UpdatedAt.IsZero() {
		a.t.Fatalf("%s: Item lacks id, sku, created_at or updated_at: %s", what, r)
	}
	return it
}

func (a *zzAPI) etag(r zzResp, what string) string {
	a.t.Helper()
	e := r.h.Get("ETag")
	if len(e) < 2 || e[0] != '"' || e[len(e)-1] != '"' {
		a.t.Fatalf("%s: ETag %q; want a strong, quoted entity tag like \"abc\" (no W/)", what, e)
	}
	return e
}

func zzBody(sku, name string, qty int) string {
	return fmt.Sprintf(`{"sku":%q,"name":%q,"quantity":%d}`, sku, name, qty)
}

func (a *zzAPI) create(sku string, qty int) (zzItem, string) {
	a.t.Helper()
	r := a.do("POST", "/v1/items", zzBody(sku, "item "+sku, qty))
	a.want(r, 201, "POST /v1/items "+sku)
	return a.item(r, "POST /v1/items"), a.etag(r, "POST /v1/items")
}

type zzPage struct {
	Items      []zzItem `json:"items"`
	NextCursor *string  `json:"next_cursor"`
}

func (a *zzAPI) page(q url.Values) zzPage {
	a.t.Helper()
	r := a.do("GET", "/v1/items?"+q.Encode(), "")
	a.want(r, 200, "GET /v1/items?"+q.Encode())
	var p zzPage
	if err := json.Unmarshal(r.body, &p); err != nil || p.Items == nil {
		a.t.Fatalf("GET /v1/items: body is not an ItemPage with an items array: %s", r)
	}
	return p
}

func TestZZCreateAndGet(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	r := a.do("POST", "/v1/items", zzBody("BOLT-M6", "M6 bolt", 120))
	a.want(r, 201, "POST /v1/items")
	it := a.item(r, "POST /v1/items")
	tag := a.etag(r, "POST /v1/items")
	if it.SKU != "BOLT-M6" || it.Name != "M6 bolt" || it.Quantity != 120 {
		t.Fatalf("POST /v1/items: the stored item is %+v, not what was sent", it)
	}
	if loc := r.h.Get("Location"); loc != "/v1/items/"+it.ID && !strings.HasSuffix(loc, "/v1/items/"+it.ID) {
		t.Fatalf("POST /v1/items: Location %q, want /v1/items/%s", loc, it.ID)
	}
	g := a.do("GET", "/v1/items/"+it.ID, "")
	a.want(g, 200, "GET /v1/items/{id}")
	if got := a.item(g, "GET /v1/items/{id}"); got.ID != it.ID || got.Quantity != 120 {
		t.Fatalf("GET /v1/items/%s returned %+v", it.ID, got)
	}
	if e := a.etag(g, "GET"); e != tag {
		t.Fatalf("GET returned ETag %s but the create returned %s for the same, unchanged item", e, tag)
	}
	if e := a.etag(a.do("GET", "/v1/items/"+it.ID, ""), "GET again"); e != tag {
		t.Fatalf("two GETs of an unchanged item returned different ETags (%s, %s)", tag, e)
	}
	if cc := g.h.Get("Cache-Control"); !strings.Contains(cc, "no-cache") {
		t.Fatalf("GET /v1/items/{id}: Cache-Control %q; the contract says caches must revalidate (no-cache)", cc)
	}
	a.problem(a.do("GET", "/v1/items/nope-404", ""), 404, "GET of an unknown id")
	r2 := a.do("POST", "/v1/items", zzBody("BOLT-M8", "M8 bolt", 1))
	if a.item(r2, "second POST").ID == it.ID {
		t.Fatalf("two creates returned the same id")
	}
	r3 := a.do("DELETE", "/v1/items", "")
	a.want(r3, 405, "DELETE /v1/items")
	if al := r3.h.Get("Allow"); !strings.Contains(al, "GET") || !strings.Contains(al, "POST") {
		t.Fatalf("DELETE /v1/items: 405 with Allow %q; want GET and POST listed", al)
	}
}

func TestZZErrors(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	a.problem(a.do("POST", "/v1/items", `{"sku":"AB-1",`), 400, "POST with truncated JSON")
	a.problem(a.do("POST", "/v1/items", `["AB-1"]`), 400, "POST with a JSON array")
	a.problem(a.do("POST", "/v1/items", `{"sku":"AB-100","name":"x","quantity":"ten"}`), 400, "POST with quantity as a string")
	a.problem(a.do("POST", "/v1/items", zzBody("AB-100", "x", 1), "Content-Type: text/plain"), 415, "POST with Content-Type text/plain")
	a.want(a.do("POST", "/v1/items", zzBody("AB-100", "x", 1), "Content-Type: application/json; charset=utf-8"), 201, "POST with Content-Type application/json; charset=utf-8")

	p := a.problem(a.do("POST", "/v1/items", `{"sku":"bad sku","name":"","quantity":-1}`), 422, "POST breaking three rules")
	pointers := map[string]bool{}
	errs, _ := p["errors"].([]any)
	for _, e := range errs {
		m, _ := e.(map[string]any)
		ptr, _ := m["pointer"].(string)
		pointers[ptr] = true
	}
	for _, want := range []string{"/sku", "/name", "/quantity"} {
		if !pointers[want] {
			t.Fatalf("422 for a body breaking three rules: \"errors\" = %v; want one entry per broken rule, with pointer %s among them", p["errors"], want)
		}
	}
	p = a.problem(a.do("POST", "/v1/items", `{"sku":"AB-200","name":"no quantity"}`), 422, "POST without quantity")
	if !strings.Contains(fmt.Sprint(p["errors"]), "/quantity") {
		t.Fatalf("POST without quantity: errors %v; want a pointer to /quantity (a missing member is not the same as 0)", p["errors"])
	}
	a.want(a.do("POST", "/v1/items", `{"sku":"AB-300","name":"zero is fine","quantity":0}`), 201, "POST with quantity 0")
	a.problem(a.do("POST", "/v1/items", zzBody("AB-300", "dup", 1)), 409, "POST with a SKU that exists")

	big := `{"sku":"AB-400","name":"big","quantity":1,"pad":"` + strings.Repeat("x", 2<<20) + `"}`
	a.problem(a.do("POST", "/v1/items", big), 413, "POST with a 2 MiB body")
}

func TestZZConditional(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	it, tag := a.create("NUT-M6", 50)
	path := "/v1/items/" + it.ID

	r := a.do("GET", path, "", "If-None-Match: "+tag)
	a.want(r, 304, "GET with If-None-Match: <current ETag>")
	if len(r.body) != 0 {
		t.Fatalf("304 had a body (%d bytes)", len(r.body))
	}
	if r.h.Get("ETag") != tag {
		t.Fatalf("304: ETag header %q; a 304 repeats the current ETag %s", r.h.Get("ETag"), tag)
	}
	a.want(a.do("GET", path, "", `If-None-Match: "nope", `+tag), 304, "GET with If-None-Match listing two tags, one current")
	a.want(a.do("GET", path, "", "If-None-Match: *"), 304, "GET with If-None-Match: *")
	a.want(a.do("GET", path, "", `If-None-Match: "nope"`), 200, "GET with a stale If-None-Match")

	a.problem(a.do("PUT", path, zzBody("NUT-M6", "nut", 40)), 428, "PUT without If-Match")
	a.problem(a.do("PUT", path, zzBody("NUT-M6", "nut", 40), `If-Match: "nope"`), 412, "PUT with a wrong If-Match")
	a.problem(a.do("PUT", "/v1/items/nope-404", zzBody("NUT-M6", "nut", 40), "If-Match: *"), 404, "PUT to an unknown id")

	// lost update: A and B both read tag; A writes; B's write must be refused
	ra := a.do("PUT", path, zzBody("NUT-M6", "nut (A)", 49), "If-Match: "+tag)
	a.want(ra, 200, "PUT with the current If-Match")
	tagA := a.etag(ra, "PUT")
	if tagA == tag {
		t.Fatalf("PUT succeeded but the ETag did not change (%s)", tag)
	}
	if got := a.item(ra, "PUT"); got.Name != "nut (A)" || got.Quantity != 49 || got.ID != it.ID {
		t.Fatalf("PUT returned %+v", got)
	}
	a.problem(a.do("PUT", path, zzBody("NUT-M6", "nut (B)", 10), "If-Match: "+tag), 412, "second writer's PUT with the ETag both read (a lost update)")
	if got := a.item(a.do("GET", path, ""), "GET after the refused PUT"); got.Name != "nut (A)" {
		t.Fatalf("after a 412 the item changed anyway: %+v", got)
	}
	a.want(a.do("GET", path, "", "If-None-Match: "+tag), 200, "GET with the pre-update ETag after a PUT")
	a.want(a.do("PUT", path, zzBody("NUT-M6", "nut", 48), `If-Match: "old", `+tagA), 200, "PUT with If-Match listing the current tag")

	other, _ := a.create("NUT-M8", 1)
	a.problem(a.do("PUT", "/v1/items/"+other.ID, zzBody("NUT-M6", "steal", 1), "If-Match: *"), 409, "PUT taking another item's SKU")
	a.problem(a.do("PUT", "/v1/items/"+other.ID, zzBody("NUT-M8", "", 1), "If-Match: *"), 422, "PUT with an invalid body")

	a.problem(a.do("DELETE", path, "", `If-Match: "nope"`), 412, "DELETE with a wrong If-Match")
	d := a.do("DELETE", path, "")
	a.want(d, 204, "DELETE")
	if len(d.body) != 0 {
		t.Fatalf("204 had a body")
	}
	a.problem(a.do("GET", path, ""), 404, "GET after DELETE")
	a.problem(a.do("DELETE", path, ""), 404, "second DELETE")
}

func TestZZConcurrentWriters(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	it, tag := a.create("GEAR-1", 5)
	var wg sync.WaitGroup
	codes := make([]int, 20)
	for i := range codes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i] = a.do("PUT", "/v1/items/"+it.ID, zzBody("GEAR-1", fmt.Sprintf("writer %d", i), i), "If-Match: "+tag).status
		}()
	}
	wg.Wait()
	ok, refused := 0, 0
	for _, c := range codes {
		switch c {
		case 200:
			ok++
		case 412:
			refused++
		}
	}
	if ok != 1 || refused != 19 {
		t.Fatalf("20 concurrent PUTs with the same If-Match: %d got 200 and %d got 412; want exactly 1 and 19 (check-and-write must be atomic)", ok, refused)
	}
}

func TestZZIdempotencyKey(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	body := zzBody("WIDGET-1", "widget", 7)
	r1 := a.do("POST", "/v1/items", body, "Idempotency-Key: 3f1c9a7e-order-1")
	a.want(r1, 201, "POST with a new Idempotency-Key")
	it := a.item(r1, "POST with key")
	r2 := a.do("POST", "/v1/items", body, "Idempotency-Key: 3f1c9a7e-order-1")
	a.want(r2, 201, "the same POST again with the same key (a client retry)")
	if !bytes.Equal(r1.body, r2.body) {
		t.Fatalf("replayed POST returned a different body:\n first:  %s\n replay: %s", r1.body, r2.body)
	}
	if r2.h.Get("Location") != r1.h.Get("Location") || r2.h.Get("ETag") != r1.h.Get("ETag") {
		t.Fatalf("replay: Location/ETag %q/%q, first response had %q/%q", r2.h.Get("Location"), r2.h.Get("ETag"), r1.h.Get("Location"), r1.h.Get("ETag"))
	}
	if r2.h.Get("Idempotent-Replayed") != "true" {
		t.Fatalf("replay: no Idempotent-Replayed: true header")
	}
	if r1.h.Get("Idempotent-Replayed") != "" {
		t.Fatalf("the first response carried Idempotent-Replayed; only replays do")
	}
	if n := len(a.page(url.Values{"sku_prefix": {"WIDGET-"}}).Items); n != 1 {
		t.Fatalf("after a POST and its replay there are %d items; want 1", n)
	}
	// key reuse with another body
	a.problem(a.do("POST", "/v1/items", zzBody("WIDGET-2", "other", 1), "Idempotency-Key: 3f1c9a7e-order-1"), 422, "same Idempotency-Key, different body")
	if n := len(a.page(url.Values{"sku_prefix": {"WIDGET-"}}).Items); n != 1 {
		t.Fatalf("a key reused with a different body created an item")
	}
	// the replay survives the item's deletion: it's a stored response, not a lookup
	a.want(a.do("DELETE", "/v1/items/"+it.ID, ""), 204, "DELETE")
	r3 := a.do("POST", "/v1/items", body, "Idempotency-Key: 3f1c9a7e-order-1")
	if r3.status != 201 || !bytes.Equal(r3.body, r1.body) {
		t.Fatalf("a replay after the item was deleted: %s; want the stored 201 again", r3)
	}
	if n := len(a.page(url.Values{"sku_prefix": {"WIDGET-"}}).Items); n != 0 {
		t.Fatalf("a replay re-created a deleted item")
	}
	// bad keys
	a.problem(a.do("POST", "/v1/items", zzBody("WIDGET-3", "w", 1), "Idempotency-Key: "+strings.Repeat("k", 256)), 400, "Idempotency-Key of 256 characters")
	// a different key is a different operation
	a.want(a.do("POST", "/v1/items", zzBody("WIDGET-4", "w", 1), "Idempotency-Key: k-a"), 201, "POST with key k-a")
	a.problem(a.do("POST", "/v1/items", zzBody("WIDGET-4", "w", 1), "Idempotency-Key: k-b"), 409, "same body, new key, SKU now taken")
	// the stored outcome of a failed create replays too
	f1 := a.do("POST", "/v1/items", `{"sku":"x"}`, "Idempotency-Key: k-bad")
	a.problem(f1, 422, "invalid body with a key")
	f2 := a.do("POST", "/v1/items", `{"sku":"x"}`, "Idempotency-Key: k-bad")
	a.problem(f2, 422, "invalid body with the same key again")
}

func TestZZIdempotencyConcurrent(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	body := zzBody("RACE-1", "race", 1)
	var wg sync.WaitGroup
	res := make([]zzResp, 20)
	for i := range res {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res[i] = a.do("POST", "/v1/items", body, "Idempotency-Key: same-key-20x")
		}()
	}
	wg.Wait()
	var first []byte
	for _, r := range res {
		switch r.status {
		case 201:
			if first == nil {
				first = r.body
			} else if !bytes.Equal(first, r.body) {
				t.Fatalf("20 concurrent POSTs with one key returned two different 201 bodies:\n %s\n %s", first, r.body)
			}
		case 409:
			a.problem(r, 409, "concurrent POST with a key in progress")
		default:
			t.Fatalf("concurrent POST with one key: %s; want 201 (the stored response) or 409 (still in progress)", r)
		}
	}
	if n := len(a.page(url.Values{"sku_prefix": {"RACE-"}}).Items); n != 1 {
		t.Fatalf("20 concurrent POSTs with one Idempotency-Key created %d items; want 1", n)
	}
}

func TestZZPagination(t *testing.T) {
	a := zzStart(t, inventory.Config{})
	ids := map[string]string{}
	for i := 24; i >= 0; i-- { // created out of order on purpose
		it, _ := a.create(fmt.Sprintf("M-%03d", i), i)
		ids[it.SKU] = it.ID
	}
	p := a.page(url.Values{})
	if len(p.Items) != 20 || p.NextCursor == nil || *p.NextCursor == "" {
		t.Fatalf("GET /v1/items with 25 items: %d items, next_cursor %v; want the default page size 20 and a cursor", len(p.Items), p.NextCursor)
	}
	for _, bad := range []string{"0", "101", "-1", "ten"} {
		a.problem(a.do("GET", "/v1/items?limit="+bad, ""), 400, "GET /v1/items?limit="+bad)
	}
	a.problem(a.do("GET", "/v1/items?cursor=not-a-real-cursor!", ""), 400, "GET /v1/items with a made-up cursor")

	p1 := a.page(url.Values{"limit": {"10"}})
	if len(p1.Items) != 10 || p1.NextCursor == nil {
		t.Fatalf("limit=10: %d items, cursor %v", len(p1.Items), p1.NextCursor)
	}
	for i, it := range p1.Items {
		if want := fmt.Sprintf("M-%03d", i); it.SKU != want {
			t.Fatalf("page 1 item %d is %s; want %s (ascending SKU order)", i, it.SKU, want)
		}
	}
	// between pages: items appear before and after the cursor, and some are deleted
	for i := 1; i <= 5; i++ {
		a.create(fmt.Sprintf("A-%03d", i), 1)
	}
	a.create("Z-001", 1)
	a.want(a.do("DELETE", "/v1/items/"+ids["M-003"], ""), 204, "DELETE M-003 (already seen)")
	a.want(a.do("DELETE", "/v1/items/"+ids["M-012"], ""), 204, "DELETE M-012 (not seen yet)")

	seen := map[string]int{}
	for _, it := range p1.Items {
		seen[it.SKU]++
	}
	cur := *p1.NextCursor
	for pages := 1; ; pages++ {
		if pages > 10 {
			t.Fatalf("more than 10 pages for about 30 items; the cursor isn't advancing")
		}
		p := a.page(url.Values{"limit": {"10"}, "cursor": {cur}})
		for _, it := range p.Items {
			seen[it.SKU]++
		}
		if p.NextCursor == nil || *p.NextCursor == "" {
			break
		}
		cur = *p.NextCursor
	}
	for i := range 25 {
		sku := fmt.Sprintf("M-%03d", i)
		want := 1
		if sku == "M-012" {
			want = 0
		}
		if seen[sku] != want {
			t.Fatalf("walking the pages while items were added and deleted: %s seen %d times, want %d (seen: %v). Offset paging shifts when rows are inserted before the current position; a cursor must not", sku, seen[sku], want, seen)
		}
	}
	for sku, n := range seen {
		if strings.HasPrefix(sku, "A-") {
			t.Fatalf("%s, created before the cursor's position, appeared on a later page", sku)
		}
		if n > 1 {
			t.Fatalf("%s appeared %d times", sku, n)
		}
	}
	if seen["Z-001"] != 1 {
		t.Fatalf("Z-001, created after the cursor's position, never appeared")
	}

	// exactly two full pages: the second must not offer a cursor to an empty third
	b := zzStart(t, inventory.Config{})
	for i := range 20 {
		b.create(fmt.Sprintf("P-%03d", i), 1)
	}
	q1 := b.page(url.Values{"limit": {"10"}})
	if q1.NextCursor == nil {
		t.Fatalf("20 items, limit 10: page 1 has no next_cursor")
	}
	q2 := b.page(url.Values{"limit": {"10"}, "cursor": {*q1.NextCursor}})
	if len(q2.Items) != 10 || (q2.NextCursor != nil && *q2.NextCursor != "") {
		t.Fatalf("20 items, limit 10: page 2 has %d items and a next_cursor; want 10 and no cursor (nothing follows)", len(q2.Items))
	}
	if f := b.page(url.Values{"sku_prefix": {"P-01"}}); len(f.Items) != 10 {
		t.Fatalf("sku_prefix=P-01 returned %d items; want 10", len(f.Items))
	}
	if e := b.do("GET", "/v1/items?sku_prefix=NONE", ""); e.status != 200 || !strings.Contains(strings.ReplaceAll(string(e.body), " ", ""), `"items":[]`) {
		t.Fatalf("a filter that matches nothing: %s; want 200 with \"items\": [] (an empty array, not null)", e)
	}
}

func TestZZRateLimit(t *testing.T) {
	a := zzStart(t, inventory.Config{RateLimit: 5, RateWindow: time.Second})
	for i := range 5 {
		a.want(a.do("GET", "/v1/items", "", "X-Client-ID: client-a"), 200, fmt.Sprintf("request %d of 5 within the limit", i+1))
	}
	r := a.do("GET", "/v1/items", "", "X-Client-ID: client-a")
	a.problem(r, 429, "6th request in a window with RateLimit 5")
	ra, err := strconv.Atoi(r.h.Get("Retry-After"))
	if err != nil || ra < 1 || ra > 2 {
		t.Fatalf("429: Retry-After %q; want whole seconds, at least 1 (the window is 1s)", r.h.Get("Retry-After"))
	}
	a.want(a.do("GET", "/v1/items", "", "X-Client-ID: client-b"), 200, "another client while client-a is limited")
	a.problem(a.do("POST", "/v1/items", zzBody("RL-1", "x", 1), "X-Client-ID: client-a", "Idempotency-Key: rl-key"), 429, "POST over the limit")
	time.Sleep(time.Duration(ra)*time.Second + 50*time.Millisecond)
	a.want(a.do("GET", "/v1/items", "", "X-Client-ID: client-a"), 200, "client-a after waiting Retry-After")
	a.want(a.do("POST", "/v1/items", zzBody("RL-1", "x", 1), "X-Client-ID: client-a", "Idempotency-Key: rl-key"), 201, "the rate-limited POST, retried with its key (a 429 is not stored)")

	u := zzStart(t, inventory.Config{})
	for i := range 50 {
		u.want(u.do("GET", "/v1/items", ""), 200, fmt.Sprintf("request %d with RateLimit 0 (no limit)", i+1))
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the contract tests; about 5 seconds)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the API keeps its contract: status codes, problem+json, ETag preconditions, idempotent creates, stable cursors and the rate limiter."
