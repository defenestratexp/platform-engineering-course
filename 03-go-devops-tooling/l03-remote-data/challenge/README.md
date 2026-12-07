# l03 challenge: `invsync`, an inventory sync that survives a bad API day

**Type:** build to a contract. **Time:** 75-100 minutes.

The host inventory API is the source of truth for which machines exist. A nightly job pulls
it into a JSON file that the patching and monitoring jobs read. The current job is a shell
loop around `curl`. On bad nights it writes half an inventory (and patching skips half the
fleet), retries forever when it is rate-limited, and once filed the same sync report eleven
times. Rewrite it in Go, standard library only, to the contract below.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o invsync . && INVSYNC_TOKEN=dev ./invsync -api http://127.0.0.1:8080 -out inventory.json
```

`work/` is a module, `example.com/invsync`, with a stub `main.go` at its root. There is no
real API to point at: write a small fake one with `httptest` in a test (that is good practice
anyway), or wait for `verify.sh`, which brings its own.

## Contract

### Usage

```
INVSYNC_TOKEN=... invsync -api URL -out FILE [-timeout DURATION] [-attempts N]
```

| Flag | Meaning | Default |
|---|---|---|
| `-api` | base URL of the API. It may include a path prefix: with `-api http://h:8080/inventory`, hosts are at `http://h:8080/inventory/v1/hosts`. Required. | none |
| `-out` | where to write the inventory. Required. | none |
| `-timeout` | limit for **each attempt** of each request | `5s` |
| `-attempts` | maximum attempts per request, including the first; at least `1` | `4` |

The API token comes from the environment variable `INVSYNC_TOKEN` (required, non-empty). Send
it on **every** request as `Authorization: Bearer <token>`.

### Reading the inventory

`GET {api}/v1/hosts` returns:

```json
{"hosts": [{"id": "h-001", "name": "web-1", "region": "eu-west", "decommissioned": false}],
 "next_page_token": "opaque-string"}
```

If `next_page_token` is non-empty, request the next page with
`GET {api}/v1/hosts?page_token=<token>`. Tokens are opaque and may contain any characters; pass
them back exactly. Stop when `next_page_token` is empty or absent. If the API returns a token it
has already returned during this run, stop and fail (exit `1`): the API is looping.

### Retries

Every request (`GET` and the `POST` below) is retried, up to `-attempts` attempts in total, when:

- no response arrived (connection error, or the attempt hit `-timeout`), or
- the status is `429`, `500`, `502`, `503` or `504`.

Before the next attempt, wait. If the failed response had a `Retry-After` header in seconds,
wait that long; otherwise wait somewhere between 50 ms and 2 s (exponential backoff with
jitter is the usual choice). Any **other** non-2xx status is final: don't retry it, fail the
run. When a request has used all its attempts, fail the run.

### Writing the result

Only when every page has been read successfully, write `-out` as:

```json
{"hosts": [{"id": "h-001", "name": "web-1", "region": "eu-west"}]}
```

- Hosts with `"decommissioned": true` are left out. Every other host is included, with only
  these three fields, sorted by `id` ascending. `hosts` is `[]` if there are none.
- The file is replaced **atomically**. If the run fails at any point before the write, an
  existing `-out` file must be left exactly as it was, and no temporary files may be left
  next to it.

### Reporting the sync

After the file is written, `POST {api}/v1/sync-reports` with `Content-Type: application/json`
and the body `{"hosts": N}`, where `N` is the number of hosts written. Send an
`Idempotency-Key` header: a non-empty value generated once for this run and sent **unchanged on
every attempt** of this POST. The API uses it to ignore repeats. A `2xx` response completes the
run. The POST is retried under the same rules as the GETs.

### Output and exit codes

Nothing is required on stdout. Progress and errors go to stderr.

`0` the file was written and the report accepted; `1` the sync failed (a final error status,
attempts used up, a looping API, an unwritable `-out`); `2` usage problem: bad or missing
flags, `-attempts` below 1, or `INVSYNC_TOKEN` unset or empty.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 30 seconds)
```

`verify.sh` builds `invsync` and runs it against a local fake API in several scenarios: a bad
night (a `429` with `Retry-After`, a page that hangs, a `503`, a report POST that fails after
the server has already recorded it), a wrong token, a page that fails every time, a `404`, a
looping page token, and an API that isn't listening. It checks the output file, what was left
on disk after failures, how many requests of each kind arrived, the gap before a
`Retry-After` retry, the headers, the idempotency key, the exit codes and the run time.

## Rules

- No AI assistance. `go doc net/http.NewRequestWithContext`, `go doc net/url.URL.JoinPath`,
  `go doc net/url.Values` and the tutorial are your references.
- Before running `verify.sh`, write a test with `httptest.NewServer` that returns `503` twice
  and then `200`, and check how many requests your client made. Note it in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
