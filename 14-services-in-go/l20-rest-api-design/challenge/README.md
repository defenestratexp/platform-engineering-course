# l20 challenge: the inventory API, to its contract

**Type:** build to a contract. **Time:** about 3 hours. **Needs:** Go 1.25+ (gcc for `-race`), curl.

The warehouse team wrote the contract for a small inventory API, `openapi.yaml`, and three
client teams are already coding against it. Two of their requirements came from incidents
on the old system: a stock count that went backwards because two people saved at once, and
an import job that created every item twice after a network blip. Implement the server so
that any client written to the spec works.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
less openapi.yaml # the contract: read all of it, including the descriptions
go run ./cmd/inventory -rate-limit 20 -rate-window 1s
```

`work/` is a module, `example.com/inventory`. `inventory.go` declares the API verify.sh
builds against: `Config` and `New(cfg Config) http.Handler`. `New` currently answers 501
to everything. Keep those two names and signatures; add whatever files, types and packages
you like. **Standard library only.** `cmd/inventory` runs the handler on a port for curl.

## The contract

`openapi.yaml` is the whole contract: paths, methods, status codes, headers, body schemas,
and in the `description` fields the behaviour a schema can't say. In summary:

- `GET/POST /v1/items`, `GET/PUT/DELETE /v1/items/{id}`, in memory, ids assigned by the
  server, SKUs unique.
- Every error is RFC 9457 `application/problem+json` whose `status` member matches the
  HTTP status; validation failures (422) list every broken rule with a JSON Pointer.
- 400 vs 415 vs 413 vs 422, exactly as the spec's `ItemInput` description says.
- Strong `ETag`s; `If-None-Match` on GET gives 304; `PUT` requires `If-Match` (428 without,
  412 on mismatch), and concurrent writers with the same tag can't both win.
- `Idempotency-Key` on `POST`: replay, mismatch (422) and in-progress (409) rules.
- Cursor pagination in SKU order that stays correct while items are created and deleted
  between pages; no cursor on the last page.
- Per-client rate limiting (`X-Client-ID`, else the IP) with 429 and `Retry-After`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 5 seconds)
```

`verify.sh` builds your module offline, checks gofmt and go vet, then adds its own contract
tests as an external test package and runs everything (with `-race` when cgo is available).
The tests start `inventory.New(...)` behind a real HTTP server and act as clients: each
status code and problem body, conditional GETs and PUTs, 20 concurrent writers holding the
same ETag, 20 concurrent creates with the same Idempotency-Key, a cursor walk with inserts
and deletes between pages, and a client that hits the rate limit, waits `Retry-After` and
retries. Any implementation that keeps the contract passes.

And you can explain, without notes, why the cursor walk would fail with offset paging, and
what has to be atomic for `If-Match` to prevent lost updates.

## Rules

- No AI assistance. RFC 9110 and RFC 9457, `go doc net/http`, `go doc encoding/json` and
  the tutorial are your references.
- Write your own tests first with `net/http/httptest`; the starter has none. Note in
  `MY-NOTES.md` one bug your tests found and one only `verify.sh` found.
- Don't edit `verify.sh`, `starter/` or the contract. If you think the spec is wrong, write
  down why in `MY-NOTES.md`; that's the review comment you'd send the warehouse team.
