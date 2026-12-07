# l07 challenge: a client that doesn't make the outage worse

**Type:** build to a contract. **Time:** 2-3 hours.

The inventory service had a bad afternoon: it slowed down, its clients retried
immediately and without limit, the extra load knocked it over completely, and when it came
back every client hit it at the same instant and knocked it over again. Two customers were
also charged twice, because a `POST` that timed out was retried. Write the client library
every internal tool will use to call it, so this can't happen again.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
```

`work/` is a module, `example.com/resilient`, with `client.go` declaring the API you must
implement (`Config`, `Response`, `Client`, `New`, `Get`, `Post`, `State`, `ErrCircuitOpen`)
and a `vendor/` directory holding `golang.org/x/time` so it builds offline. Use the
standard library plus `golang.org/x/time/rate` (or your own token bucket). Keep the
exported names and signatures exactly as declared.

## Contract

### `New(cfg Config) (*Client, error)`

Returns an error unless: `BaseURL` is an absolute URL (scheme and host), `RateLimit > 0`,
`Burst >= 1`, `MaxAttempts >= 1`, `BaseDelay > 0`, `MaxDelay >= BaseDelay`,
`FailureThreshold >= 1` and `Cooldown > 0`. A nil `HTTPClient` means a client with a 10 s
timeout. A `Client` must be safe for concurrent use.

### Calls

`Get(ctx, path)` sends `GET BaseURL+path`. `Post(ctx, path, body, idempotencyKey)` sends
`POST BaseURL+path` with `body`. Each **call** makes one or more **attempts**.

**What an attempt's result means:**

| Result | Counts as | The call... |
|---|---|---|
| 2xx, 3xx, or 4xx other than 429 | success | returns `&Response{Status, Body}` and a nil error (a 404 is an answer, not an error) |
| 429, any 5xx, or a transport error (connection refused, reset, timeout) | failure | retries if allowed (below), otherwise returns a nil `*Response` and an error |

**Retries.** A failed attempt is retried when **both** hold:

- the call is retryable: every `Get`; a `Post` only when `idempotencyKey` is not empty;
- fewer than `MaxAttempts` attempts have been made.

Before attempt *n*+1, wait a random duration between *d*/2 and *d*, where
*d* = min(`MaxDelay`, `BaseDelay` × 2^(*n*-1)). If the failed response had a
`Retry-After` header with a whole number of seconds, wait at least that long instead.

**Requests.** Every attempt sends the full body again. When `idempotencyKey` is not empty,
every attempt carries the header `Idempotency-Key: <key>` with the same value; when it is
empty, the header is absent.

**Rate limit.** All attempts by one `Client`, retries included and across all goroutines,
share one token bucket: `RateLimit` per second on average, at most `Burst` at once. An
attempt waits for a token before it is sent.

**Circuit breaker.** One breaker per `Client`, counting **attempts**:

- **closed**: attempts go through. Each failure adds one to a count of consecutive
  failures; each success resets it to 0. When the count reaches `FailureThreshold`, the
  breaker opens.
- **open**: attempts are not sent. The call returns an error wrapping `ErrCircuitOpen`
  (`errors.Is(err, ErrCircuitOpen)`), immediately. This includes the retries of a call
  that was already under way when the breaker opened. The breaker stays open for at least
  `Cooldown` and at most 1.25 × `Cooldown` (you may add jitter).
- **half-open**: after that, exactly **one** attempt (the trial) is let through; any other
  attempt while the trial is in flight is refused with `ErrCircuitOpen`. If the trial
  succeeds, the breaker closes (count reset); if it fails, the breaker opens again for
  another cooldown.

`State()` returns `"closed"`, `"open"` (open and the cooldown hasn't passed), or
`"half-open"` (the cooldown has passed, or a trial is in flight).

**Context.** Every call honours `ctx`. If it ends while the call waits (for a token, for a
backoff delay, or for a response), the call returns promptly with an error; when the wait
was a backoff delay or a response, the error wraps `ctx.Err()`. (`rate.Limiter.Wait`
returns its own error when a deadline is too close to wait for a token; that's fine.)

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 10 seconds)
```

`verify.sh` builds your package offline, checks gofmt and go vet, then adds its own tests
as an external package and runs everything with `-race`. The tests start local HTTP
servers that fail, throttle, send `Retry-After`, stall and recover on cue, and record
every request with its arrival time, method, headers and body. They check the number of
requests per call, the gaps between retries (including the spread between clients that
failed together), the request rate under load from many goroutines, what is sent with
`POST`s, every breaker transition, and how quickly cancelled calls return.

## Rules

- No AI assistance. `go doc golang.org/x/time/rate.Limiter`, `go doc net/http.Request`,
  `go doc math/rand/v2`, `go doc sync.Mutex` and the tutorial are your references.
- Write your own tests first with `net/http/httptest` (the starter has none). Write down
  in `MY-NOTES.md` one bug your tests found and one that only `verify.sh` found.
- Don't edit `verify.sh` or `starter/`.
