# l20 REST API design: resources, HTTP semantics and a contract you can test

By the end you can model an API as resources, pick methods and status codes that mean what
clients think they mean, stop lost updates with `ETag` and `If-Match`, page through a
changing collection with a cursor, return errors as RFC 9457 problem details, make `POST`
safe to retry with an idempotency key, tell clients when to back off, and treat an OpenAPI
document as the contract both sides are tested against.

## Why it matters on a platform team

A platform team publishes APIs that dozens of teams build on: a deploy API, a quota API, a
service catalogue. Every ambiguity in them turns into tickets, workarounds and outages
elsewhere: a client that retried a create and got two databases, a dashboard that skipped
half the services because the page shifted under it, a script that treated a 404 as
"retry". The rules in this lesson are the ones API reviewers check, and most of them come
straight from RFC 9110, so they are not a matter of taste.

## Concepts

### Resources, not procedures

REST models an API as **resources** (nouns with identities) and uses a small, fixed set of
**methods** on them. A resource has a URL; a **representation** is what you get back (JSON
here). Two shapes cover most APIs:

- a **collection**: `/v1/items`. `GET` lists, `POST` creates a member.
- a **member**: `/v1/items/{id}`. `GET` reads, `PUT` replaces, `PATCH` modifies, `DELETE`
  removes.

The server assigns the id on create (`POST`) and returns it in the body and in a `Location`
header, with status `201 Created`. Ids are opaque strings: clients must not parse them or
compute them, so the server is free to change how they are made.

Some operations aren't CRUD: "cancel this deployment", "rotate this key". There are two
honest ways to model them. Make the outcome a resource (`POST /v1/deployments/42/cancellations`)
or accept an **action sub-resource** (`POST /v1/deployments/42:cancel` or `/cancel`). Either
is fine if the API is consistent. What isn't fine is `GET /v1/deployments/42/cancel`: a `GET`
must never change anything, because caches, crawlers, link previews and retry logic all
assume it doesn't.

Nest URLs only for real ownership (`/v1/teams/7/members`). Deep nesting
(`/teams/7/services/3/deploys/9/logs`) makes every client build long paths and makes moving a
resource a breaking change; a flat `/v1/deploys/9` with filters usually ages better.

### Methods: safe and idempotent

RFC 9110 defines two properties every client and proxy relies on:

| Method | Safe (no side effects) | Idempotent (twice = once) | Typical success |
|---|---|---|---|
| `GET`, `HEAD` | yes | yes | 200 (304 if conditional) |
| `PUT` | no | yes | 200 or 204 (201 if it created) |
| `DELETE` | no | yes | 204 (404 the second time is fine: the *state* is the same) |
| `POST` | no | **no** | 201 with `Location`, or 200/202 |
| `PATCH` | no | not guaranteed | 200 or 204 |

**Idempotent** is about the effect on the server, not the response. A second `DELETE`
returning 404 is still idempotent. This property is what lets a client, a load balancer or a
service mesh retry a timed-out request safely: an idempotent request can be sent again; a
`POST` can't, unless you add an idempotency key (below).

`PUT` replaces the whole representation: fields the client leaves out are reset, which is
why partial updates use `PATCH`. For `PATCH`, say which format you accept:
`application/merge-patch+json` (RFC 7396: send the fields to change, `null` deletes) is the
simple choice.

### Status codes clients can act on

A status code is for the *client program*, so pick the one that tells it what to do next:

| Code | Means | Client should |
|---|---|---|
| 200, 201, 204 | worked | carry on |
| 304 | your cached copy is still current | use it |
| 400 | the request is malformed (bad JSON, bad query parameter) | fix the code |
| 401 / 403 | not authenticated / authenticated but not allowed | get credentials / give up |
| 404 | no such resource | stop, don't retry |
| 405 | method not allowed here (`Allow` lists what is) | fix the code |
| 409 | conflicts with current state (duplicate key, wrong state) | look, then decide |
| 412 | your precondition (`If-Match`) failed: someone changed it | re-read, re-apply, retry |
| 413 / 415 | body too large / wrong media type | fix the request |
| 422 | well-formed but invalid (a field breaks a rule) | show the user the field errors |
| 428 | this request must be conditional | send `If-Match` |
| 429 | slow down (`Retry-After` says how long) | wait, then retry |
| 500 / 502 / 503 / 504 | the server or something behind it failed | maybe retry, with backoff |

400 vs 422 is the one teams argue about. A workable rule: 400 when the server can't
understand the request at all (not JSON, wrong JSON types, unparseable query), 422 when it
understood it and the values break a rule. Either way, write the rule down in the contract.

Go's `encoding/json` decodes a missing field as its zero value, so "quantity missing" and
"quantity 0" look the same. Decode into a pointer (`*int`) or a `json.RawMessage` when a
zero is a legal value and absence is not.

### Errors as problem details (RFC 9457)

RFC 9457 (which replaced RFC 7807) gives errors one shape, with media type
`application/problem+json`:

```json
{
  "type": "https://example.com/problems/validation",
  "title": "Validation failed",
  "status": 422,
  "detail": "2 fields are invalid",
  "instance": "/v1/items",
  "errors": [
    {"pointer": "/quantity", "detail": "must be 0 or more"},
    {"pointer": "/sku", "detail": "3-32 characters, A-Z, 0-9 and -"}
  ]
}
```

- `type` is a URI that identifies the *kind* of problem; clients branch on it, not on
  `title` or `detail` text, which are for humans and may change. `about:blank` is the default
  when the status code says it all.
- `status` repeats the HTTP status, so the body still makes sense when logged on its own.
- **Extension members** carry the specifics. RFC 9457 suggests an `errors` array with JSON
  Pointers (RFC 6901) for validation; report every broken rule at once, so a form can mark
  all the fields in one round trip.
- Never put stack traces, SQL or internal hostnames in a problem. Log them with a request id
  and put the id in the problem instead.

### Conditional requests: ETags

An **entity tag** (`ETag`) is a validator: an opaque string, in quotes, that changes
whenever the representation changes. A version counter (`"42"`) or a hash of the content
both work. A **strong** tag (`"42"`) promises byte-identical content; a **weak** tag
(`W/"42"`) only promises equivalent meaning. Conditional headers use them two ways.

**Saving bandwidth: `If-None-Match` on reads.** The client sends the tag it has; if it still
matches, the server answers `304 Not Modified` with the `ETag` and no body:

```
GET /v1/items/itm_7              ->  200, ETag: "itm_7-3", body
GET /v1/items/itm_7
If-None-Match: "itm_7-3"         ->  304, ETag: "itm_7-3", no body
```

`If-None-Match` may list several tags or be `*` (anything). Weak comparison applies here, so
`W/"x"` matches `"x"`.

**Stopping lost updates: `If-Match` on writes.** Two people read an item (ETag `"v3"`). A
saves a change; the item becomes `"v4"`. B saves *their* change, made from `"v3"`. Without a
check, B's write silently erases A's. With **optimistic concurrency**, B's `PUT` carries
`If-Match: "v3"`, the server sees the current tag is `"v4"`, and answers `412 Precondition
Failed`. B re-reads, re-applies, and tries again. No locks are held between requests, which
is why it scales. Two details matter:

- **The check and the write must be atomic.** "Compare tags, then write" as two steps under
  two locks lets two writers both pass the compare. In a database it's
  `UPDATE ... WHERE id = ? AND version = ?` and checking the affected row count; in memory,
  one mutex held across both.
- An API can make the precondition **mandatory**: `428 Precondition Required` (RFC 6585)
  for a write without `If-Match`, so no client can opt out of the check by accident.

RFC 9110 §13.2.2 gives the order of evaluation, and §13.2.1 adds a rule that surprises
people: the server ignores preconditions when the request would fail anyway (a `PUT` to an
id that doesn't exist is 404, whatever `If-Match` says). Evaluate preconditions *before*
reading the body: a write that can't succeed shouldn't be validated first.

`Last-Modified` / `If-Modified-Since` / `If-Unmodified-Since` are the timestamp versions of
the same idea. They have one-second resolution, so two writes in the same second look
identical; prefer ETags for writes.

### Caching headers

`Cache-Control` on a response tells every cache (browser, CDN, corporate proxy) what it may
do:

- `max-age=60`: fresh for 60 s; may be reused without asking.
- `no-cache`: may be stored, but **must be revalidated** (with `If-None-Match`) before each
  use. The name misleads; it does not mean "don't cache".
- `no-store`: never store it. Use it for secrets and per-user sensitive data.
- `private`: only the end user's own cache may store it, never a shared one.

An API that serves per-tenant data through a CDN without `private` (or `no-store`) can serve
one tenant's response to another. When a response depends on a request header
(`Authorization`, `Accept-Language`), say so with `Vary`.

### Pagination: offset vs cursor

**Offset paging** (`?offset=40&limit=20`) asks for "rows 41 to 60". It's easy, and it allows
jumping to page 7, but it breaks on a collection that changes while you walk it: insert one
row before your position and the next page repeats an item; delete one and you skip an
item. It also gets slower with depth, because the database still reads and discards the
first 40 rows.

**Cursor paging** (also called keyset or seek paging) asks for "the 20 rows after *this
one*". The server sorts by a unique, stable key (here the SKU; often `(created_at, id)`),
and the cursor encodes the last key of the page. The next query is
`WHERE sku > :last ORDER BY sku LIMIT 20`. Inserts and deletes elsewhere don't shift it, and
an index makes every page equally cheap. The costs: no "jump to page 7", and the sort order
must be on unique keys (add the id as a tie-breaker).

Rules that make cursors work:

- The cursor is **opaque**: encode it (base64 of a small JSON or a string) so clients pass
  it back instead of building it. You can then change what's inside without breaking them.
  If filters are part of the query, put them in the cursor too, or reject a cursor used with
  different filters.
- Fetch `limit + 1` rows. If the extra row exists, there is a next page; otherwise, don't
  return a cursor. Otherwise a client walking exactly 40 items asks for an empty third page.
- Return an empty array (`"items": []`), never `null`, for an empty page.
- Cap `limit` (here 100) and reject values out of range. An unbounded page size is a cheap
  way to take a service down.

**Filtering** rides on query parameters (`?sku_prefix=BOLT-`, `?status=active`). Keep names
consistent across the API, allow-list the fields that can be filtered and sorted on (each
needs an index), and never pass a client's sort field into SQL unchecked.

### Idempotency keys for POST

A client creates an order, the connection drops, and it doesn't know whether the order
exists. Retrying a plain `POST` may create a second one. The fix is an **idempotency key**:
the client generates a unique key per *logical* operation (a UUID), sends it as
`Idempotency-Key` on the first attempt and every retry, and the server remembers what it
answered:

1. New key: process the request; store the key with a fingerprint of the request (a hash of
   the body) and the full response.
2. Known key, same fingerprint: don't process again; **replay** the stored response (same
   status, body and headers).
3. Known key, different body: a client bug. Refuse it (422 in the IETF draft
   `draft-ietf-httpapi-idempotency-key-header`).
4. Known key whose first request is still running: refuse with 409, so two concurrent
   retries can't both create.

Storing the key and creating the resource should happen together (one transaction, or
"reserve the key, then create, then record the response"), and keys expire after a stated
time (24 hours is common). Store the outcome of a request that was processed, including a
422, but not a 429 or a 503 the request never got past: the client should be free to retry
those. [03/l07](../../03-go-devops-tooling/l07-designing-for-failure/) built the client
half (sending the key and retrying); this is the server half.

### Telling clients to slow down

A rate limiter protects the service from one noisy client. Per client (an API key, a token
subject, or the IP when there's nothing better), count requests in a window or a token
bucket; over the limit, answer `429 Too Many Requests` with `Retry-After`: whole seconds, or
an HTTP date. A well-behaved client (like the one in 03/l07) waits at least that long.
The IETF `RateLimit` and `RateLimit-Policy` header fields (an Internet-Draft) also let
clients see their remaining quota on every response, so they can slow down *before* they
hit the wall.

A limiter in each replica only limits per replica: ten pods each allowing 100 req/s allow
1,000. A global limit needs shared state (Redis, the gateway) or a gateway that does it for
you.

### Versioning and compatibility

Most changes don't need a new version if clients follow the **tolerant reader** rule
(ignore fields you don't know) and the server only makes **additive** changes:

- Safe: a new optional request field, a new response field, a new endpoint, a new optional
  query parameter.
- Breaking: removing or renaming a field, changing its type or meaning, making an optional
  request field required, tightening validation, adding a value to an enum that clients
  switch on, changing a status code clients branch on.

When a breaking change is unavoidable, run `/v2` beside `/v1` (a version in the path is the
most visible and easiest to route; a header or media-type version is the alternative),
announce the old one's end with the `Deprecation` and `Sunset` (RFC 8594) headers, watch
`/v1` traffic until it's gone, then remove it. [15/p1](../../15-platform-engineering/drills/p1-api-breaking-changes/)
builds a breaking-change detector for OpenAPI specs; this lesson stays on the server side.

### OpenAPI as the contract

An **OpenAPI** document (3.1 is current; it's aligned with JSON Schema 2020-12) describes
every path, method, parameter, header, body schema and response code. It's the contract
when it is the thing both sides are tested against:

- **Spec first**: write the spec, review it like code, then implement it (by hand or with a
  generator such as `oapi-codegen` or `ogen`) and run contract tests that send real requests
  and check the answers against it. This challenge works that way.
- **Code first**: generate the spec from annotations. Faster to start, but the spec is only
  as right as the comments.
- Either way, CI should fail when the code and the spec disagree, and when a spec change is
  breaking but the version didn't change.

Put the behaviour that schemas can't express in the `description`s: ordering, cursor
stability, idempotency rules, which preconditions apply. That prose is part of the contract.

### Routing in the standard library

Go 1.22's `ServeMux` handles methods and wildcards, so most JSON APIs need no router package:

```go
mux := http.NewServeMux()
mux.HandleFunc("GET /v1/items", s.list)
mux.HandleFunc("POST /v1/items", s.create)
mux.HandleFunc("GET /v1/items/{id}", s.get)      // r.PathValue("id")
mux.HandleFunc("PUT /v1/items/{id}", s.replace)
```

A request to `/v1/items` with another method gets `405` and an `Allow` header for free; an
unknown path gets `404`. Both have a plain-text body; wrap the mux if you want problem+json
there too.

## Try it

A small conditional-GET handler, to see 304s and lost-update protection without building
the whole API:

```go
// main.go: go run .
package main

import (
	"fmt"
	"io"
	"net/http"
	"sync"
)

func main() {
	var mu sync.Mutex
	version, value := 1, "hello"
	tag := func() string { return fmt.Sprintf(`"%d"`, version) }

	http.HandleFunc("GET /note", func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		w.Header().Set("ETag", tag())
		if r.Header.Get("If-None-Match") == tag() {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		fmt.Fprintln(w, value)
	})
	http.HandleFunc("PUT /note", func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<10))
		mu.Lock()
		defer mu.Unlock()
		if r.Header.Get("If-Match") != tag() {
			http.Error(w, "precondition failed", http.StatusPreconditionFailed)
			return
		}
		value, version = string(b), version+1
		w.Header().Set("ETag", tag())
	})
	http.ListenAndServe("127.0.0.1:8081", nil)
}
```

```bash
curl -si localhost:8081/note                                   # 200, ETag: "1"
curl -si localhost:8081/note -H 'If-None-Match: "1"'           # 304, no body
curl -si -X PUT localhost:8081/note -H 'If-Match: "1"' -d hi   # 200, ETag: "2"
curl -si -X PUT localhost:8081/note -H 'If-Match: "1"' -d yo   # 412: the lost update, caught
```

(The exact-string compare is a shortcut; a real server handles lists and `*`.)

Then see offset paging fail. With any list endpoint that takes `offset`, fetch page 1,
insert a row that sorts before it, fetch page 2: the last row of page 1 appears again.

## Common mistakes

- **Side effects on `GET`.** A link preview or crawler "clicks" it. Changes go in `POST`,
  `PUT`, `PATCH` or `DELETE`.
- **200 with an error in the body** (`{"ok": false}`). Monitoring, retries, caches and SLOs
  all read the status code; they see success.
- **500 for bad input.** It pages the on-call and burns the error budget for a client's
  mistake. Bad input is 4xx.
- **Errors in five shapes.** Each team invents one; every client writes five parsers. Use
  problem details everywhere, including from middleware.
- **Compare-then-write in two steps.** `412` works in a demo and loses updates under load.
  A test with 20 concurrent writers holding one ETag finds it.
- **Weak ETags with `If-Match`.** `If-Match` uses strong comparison, so a `W/` tag never
  matches and every write fails with 412.
- **A cursor that is a page number.** That's offset paging with extra steps; it repeats and
  skips rows the same way.
- **A next-page link on the last page**, because the server checked `len(page) == limit`
  instead of fetching one extra row.
- **Idempotency keys stored after the work** (two concurrent retries both pass the "seen
  it?" check), or a key that replays a 429 forever.
- **Rate limiting before authentication, keyed on IP only, behind a proxy**: every client
  has the proxy's IP and shares one bucket. Key on the authenticated identity when you have
  one; trust `X-Forwarded-For` only from your own proxies.
- **`Cache-Control: no-cache` on secrets.** It allows storing. Use `no-store`.
- **Breaking changes without a version**: renaming a field "because nobody uses it".

## Check yourself

1. A client times out on `DELETE /v1/items/7` and on `POST /v1/items`. Which can it retry
   blindly, and what does the other need?
2. Two clients read an item with ETag `"5"`. Both send `PUT` with `If-Match: "5"` at the
   same moment. What should each get, and what bug lets both succeed?
3. Why does offset paging repeat an item when a row is inserted before the current page,
   and why doesn't a keyset cursor?
4. What's the difference between `Cache-Control: no-cache` and `no-store`, and which one
   belongs on a response containing an API token?
5. A client sends `Idempotency-Key: abc` with body A, gets a 201, then sends the same key
   with body B. What should happen, and why is replaying the first response wrong?
6. Which of these is a breaking change for existing clients: adding an optional response
   field; making an optional request field required; adding a new value to an enum in a
   response; adding a new endpoint?

<details>
<summary>Answers</summary>

1. `DELETE` is idempotent: retry it (a 404 on the retry means the first one worked). The
   `POST` isn't: it needs an `Idempotency-Key` sent on both attempts, so the server can
   replay the first result instead of creating twice.
2. Exactly one gets 200 (and a new ETag); the other gets 412, because by the time it's
   checked the tag is no longer `"5"`. If the server compares and writes in two separate
   critical sections, both compares can pass before either write, and one update is lost.
3. Offset counts rows from the start, so a row inserted earlier shifts everything down by
   one and the next page starts one row too early. A cursor says "after key X"; rows
   inserted before X don't move X.
4. `no-cache` lets a cache store the response but makes it revalidate before each use;
   `no-store` forbids storing it at all. A token response needs `no-store`.
5. Refuse it (422): the key identifies one logical operation, and the client has sent a
   different one under it, which is a client bug. Replaying the first response would tell
   the client its *second* request succeeded when it was never processed.
6. Making an optional request field required breaks clients that don't send it. Adding an
   enum value breaks clients that switch on the enum without a default (it's often treated
   as breaking for that reason). Adding an optional response field and a new endpoint are
   safe for tolerant readers.

</details>

## Further reading

- *Modern REST API Development in Go* (Jesús Espino): ch. 2 (reading an OpenAPI spec), ch. 4
  (designing the API: methods, status codes, routing, versioning), ch. 7 (API security:
  validation, untrusted input), ch. 8 (API performance: Cache-Control, ETags and 304s),
  ch. 11 (documenting with OpenAPI: spec-first vs code-first).
- [RFC 9110, HTTP Semantics](https://www.rfc-editor.org/rfc/rfc9110): §9.2 (safe and
  idempotent methods), §13 (conditional requests, and §13.2.2 for their order), §15 (status
  codes), §8.8.3 (ETag).
- [RFC 9111, HTTP Caching](https://www.rfc-editor.org/rfc/rfc9111) (`Cache-Control`).
- [RFC 9457, Problem Details for HTTP APIs](https://www.rfc-editor.org/rfc/rfc9457) and
  [RFC 6901, JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901).
- [RFC 6585](https://www.rfc-editor.org/rfc/rfc6585) (428 and 429),
  [RFC 8594](https://www.rfc-editor.org/rfc/rfc8594) (`Sunset`),
  [RFC 7396](https://www.rfc-editor.org/rfc/rfc7396) (JSON Merge Patch).
- IETF HTTPAPI drafts: [The Idempotency-Key HTTP Header Field](https://datatracker.ietf.org/doc/draft-ietf-httpapi-idempotency-key-header/)
  and [RateLimit header fields for HTTP](https://datatracker.ietf.org/doc/draft-ietf-httpapi-ratelimit-headers/).
- [OpenAPI Specification 3.1](https://spec.openapis.org/oas/v3.1.0).
- [net/http ServeMux patterns](https://pkg.go.dev/net/http#hdr-Patterns).
