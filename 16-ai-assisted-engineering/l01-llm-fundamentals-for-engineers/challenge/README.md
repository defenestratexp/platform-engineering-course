# l01 challenge: a model client that survives a bad day

**Type:** build to a contract. **Time:** 3-4 hours. **Needs:** Go 1.25+ (gcc for the race
detector). Offline: no API key, no real model.

The platform team is building a shared Go client for the hosted LLM API that every
internal tool will use: the code-review bot, the incident summariser, the triage agent
you build in l02. The first prototype called the API with `http.Post` and
`json.Unmarshal`. In its first week it retried a 429 instantly in a loop until the
account was throttled for an hour, hung a CI job for 40 minutes on a request that never
answered, printed half a reply as if it were the whole thing, and handed a downstream
tool `{"severity": "high"}` when the only legal values are `sev1` to `sev4`.

Write the client properly.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # the one starter test fails until New and Generate work
```

`work/` is a module, `example.com/llmclient`. `llmclient.go` declares the API you must
implement; keep every exported name and signature exactly as declared. Standard library
only. `work/internal/fakellm` is a copy of the fake model API the grader uses
(`../../lib-fakellm/`): script replies with `fakellm.StartSteps(...)`, point the client at
`srv.URL`, and check `srv.Requests()` to see what your client sent. Read its source: it
is short, and it is the whole API you are talking to.

## The API

`POST {BaseURL}/v1/generate` with a JSON `Request`. A 200 response is a JSON `Reply`.
Every other status carries `{"error": {"type": "...", "message": "..."}}`, and a 429 may
carry `Retry-After`. The types in the starter match the wire format exactly.

## Contract

### `New(cfg Config) (*Client, error)`

Returns an error unless `BaseURL` starts with `http://` or `https://`,
`MaxAttempts >= 1`, `BaseDelay > 0`, `MaxDelay >= BaseDelay`, `MaxRetryAfter > 0` and
`AttemptTimeout > 0`. A nil `HTTPClient` means a client of your choice **without** an
overall `Timeout` (deadlines come from contexts). A `Client` is safe for concurrent use.

### `Generate(ctx, req)`

Sends `req` with `stream` false. If `req.Model` is empty, `Config.Model` is used. Every
other field is sent unchanged. One call makes one or more **attempts**.

**What an attempt's result means:**

| Result | The attempt... | Error to return if it is the last attempt |
|---|---|---|
| 200 with a JSON reply | succeeded | (see finish reasons below) |
| 200 whose body has a top-level `error` object | failed, retryable | `*APIError` with `Status` 502 and the body's `type` and `message` |
| 200 whose body is not a JSON reply | failed, retryable | wraps `ErrBadResponse` |
| 408, 429, any 5xx | failed, retryable | `*APIError` (`Status`, `Type`, `Message`, `RetryAfter`) |
| any other 4xx | failed, **not** retryable: return at once | `*APIError` |
| connection error | failed, retryable | the transport error |
| took longer than `AttemptTimeout` | abandoned, retryable | wraps `ErrAttemptTimeout` |

`APIError.Retryable()` is true for 408, 429 and 5xx. Errors carrying a type are found
with `errors.As`; sentinels with `errors.Is`.

**Retries.** A retryable failure is retried while fewer than `MaxAttempts` attempts have
been made. Before attempt *n*+1, wait a random duration between *d*/2 and *d*, where
*d* = min(`MaxDelay`, `BaseDelay` × 2^(*n*-1)). If the failed response had a
`Retry-After` header (whole seconds, or an HTTP date), wait at least that long instead,
and less than `Retry-After` + *d*. If `Retry-After` is longer than `MaxRetryAfter`, stop
retrying at once and return that response's `*APIError` (with `RetryAfter` set): the
caller decides whether to wait an hour, not the client.

**Context.** Each attempt gets its own deadline of `AttemptTimeout`, derived from `ctx`.
The caller's `ctx` is final: if it ends during an attempt or a wait, return promptly
with an error wrapping `ctx.Err()`, and never start another attempt. An attempt that hit
its own timeout must be distinguishable from the caller's deadline (`ErrAttemptTimeout`
versus `context.DeadlineExceeded`).

**Finish reasons.** A successful attempt returns the `*Reply`. If its `finish_reason`
is `length`, return the reply **and** `ErrTruncated`; if it is `refusal` or
`content_filter`, return the reply **and** `ErrRefused`. Neither is retried: the same
request would get the same answer, and you would pay for it again.

### `Stream(ctx, req, onText)`

Sends `req` with `"stream": true`. A non-200 response is classified and retried exactly
as in `Generate` (`AttemptTimeout` does not apply to streams; `ctx` does). A 200 is a
server-sent-events stream, and once it has started it is **never retried**.

Parsing the stream:

- The body is lines ending in `\n` (a `\r` before it is dropped). An **event** is the
  lines up to a blank line.
- A line starting with `:` is a comment (a keep-alive): ignore it. Lines starting with
  `event:`, `id:` and `retry:` are ignored too.
- `data:` lines carry the payload; one optional space after the colon is not part of
  it. An event with several `data:` lines joins them with `\n`. An event with no `data:`
  line is ignored. Lines after the last blank line when the stream ends are discarded.
- A payload of `[DONE]` ends the stream. Every other payload is a JSON chunk:
  `{"delta": {"content": "...", "tool_calls": [...]}, "finish_reason": "...",
  "usage": {...}, "error": {...}}`, any field optional.

Assembling the reply:

- Content pieces are appended in order, and **each piece is passed to `onText` as it
  arrives** (when `onText` is not nil), in the calling goroutine.
- Tool call pieces are matched by `index`: the first piece of a call has its `id` and
  `name`, later ones add to `arguments`. The reply lists calls in index order.
- `finish_reason` and `usage` come in separate chunks; usage usually after the finish.
- An `error` chunk ends the call with an `*APIError` (`Status` 502, the chunk's type and
  message). A payload that is not JSON ends it with `ErrBadResponse`.
- If the stream ends (cleanly or not) **before** any `finish_reason`, return
  `ErrIncomplete`: never return half a reply as if it were whole. If it ends after the
  finish reason but before usage, the reply is complete; its usage is zero.
- The finish reason is then handled as in `Generate` (`ErrTruncated`, `ErrRefused`).

### `Validate(schema, doc)`

Checks a JSON document against a JSON Schema, supporting this subset: `type` (a string
or a list of strings; `integer` accepts `3` and `3.0`, `number` accepts integers),
`enum`, `minimum`, `maximum`, `minLength`, `maxLength`, `properties`, `required`,
`additionalProperties` (only the value `false` restricts anything), `items` (one schema
for every element), `minItems`, `maxItems`. Other keywords are ignored.

Returns `nil` if valid, or a `*SchemaError` listing **every** problem. Each `Problem` has
a `Path` (`$` is the document, `.name` a property, `[i]` an element:
`$.actions[1].name`) and a non-empty `Msg`. Where a problem is reported:

- a value of the wrong type: one problem at its path, and nothing below it;
- a missing required property: at the property's path (`$.severity`);
- a property not allowed by `additionalProperties: false`: at that property's path;
- a document that is not JSON (or has extra data after it): one problem at `$`.

`SchemaError.Error()` includes every path. If `schema` itself is not JSON, return an
ordinary error, not a `*SchemaError`.

### `GenerateJSON(ctx, req, schema, maxRepairs, out)`

Asks for structured output and returns only valid output:

1. If `schema` is not valid JSON, return an error before sending anything.
2. Send `req` (through `Generate`, so retries apply) with
   `response_format: {"type": "json_schema", "schema": <schema>}`.
3. Take the reply's content. If it contains a fenced code block (a line starting with
   three backticks, optionally followed by a language), use only the inside of the
   first one. Otherwise use the content, trimmed.
4. `Validate` it. If valid, decode it into `out` and return the reply.
5. If not, and fewer than `maxRepairs` repairs have been made: append the reply as an
   `assistant` message (its content, unchanged) and a `user` message that lists every
   problem, one per line, each starting with its path. Send again, and go to 3.
6. When repairs run out, return an error that wraps `ErrSchema` **and** the last
   `*SchemaError` (`errors.Is` and `errors.As` both work).

An error from `Generate` (including `ErrTruncated` and `ErrRefused`) ends the call
immediately, with no repair. Never modify the caller's `req.Messages` slice.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS, about 15 seconds
```

`verify.sh` builds a temporary copy of your module offline, puts back the starter's test
and the fake model, checks `gofmt` and `go vet`, adds its own tests (an external test
package using only the exported API), and runs everything with `-race`. The tests
script the fake model through 429s with and without `Retry-After`, a `Retry-After` of
30 seconds, 5xx storms, errors inside 200s, HTML and truncated bodies, attempts that
hang, a caller that cancels mid-request and mid-wait, ten clients failing at the same
moment (their retries must spread out), truncation, refusals, content filters, streams
with comments, multi-line events, CRLF, tool-call pieces, a dropped connection before
and after the finish, error events and garbage events, a stream that must be delivered
piece by piece, a table of schema cases, and repair loops that succeed, run out, or
meet a refusal.

## Rules

- No AI assistance. `go doc net/http`, `go doc context`, `go doc bufio.Scanner`,
  `go doc encoding/json.Decoder`, the tutorial, and the fake model's source are your
  references. The SSE format is in the WHATWG HTML standard, section "Server-sent
  events".
- Write your own tests with `internal/fakellm` before running `verify.sh`, at least one
  per row of the attempt table. Note in `MY-NOTES.md` one bug they found and one only
  `verify.sh` found.
- Don't edit `verify.sh`, `starter/` or `../../lib-fakellm/`.
