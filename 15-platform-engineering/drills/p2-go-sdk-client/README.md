# Platform SDK: a Go client library for the deploy API

**Budget:** ~3h  ·  **Needs:** Go 1.26+
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f05](../../../00-fundamentals/f05-go-toolchain/)

## The ask

From the platform lead:

> Every team calls the Shipit API with its own hand-rolled HTTP code. Half of them retry a
> POST and create two deployments; none send a User-Agent, so when one team hammers us we
> can't tell who it is. Ship a Go SDK. Generate the wire code from the OpenAPI spec so it
> can't drift, and put the behaviour every caller needs (auth, retries, idempotency, typed
> errors) in a small hand-written layer on top.

## What you build

A Go module in **your own repo**: `~/src/shipit-go` by default
(`export SHIPIT_SDK_DIR=...` to change it). Make it a git repo; p3 releases it.

- `module go.example.com/shipit` (a vanity path: nothing has to serve it yet; p3 does).
- The contract is [`shipit-openapi.json`](shipit-openapi.json) here. Copy it into your repo.
- Generate the client and models with **oapi-codegen v2**, pinned with a **`tool`
  directive in go.mod** (Go 1.24+), and run from a `//go:generate` line. Generated code is
  committed and lives in an `internal/` package, so it isn't part of your public API.
- The public API, in package `shipit` at the module root, is exactly what callers get:

```go
const Version = "1.0.0"                   // semver, no leading v; sent in the User-Agent

func New(baseURL string, opts ...Option) (*Client, error)
type Option                               // functional options:
func WithToken(token string) Option       //   else $SHIPIT_TOKEN; neither = New returns an error
func WithHTTPClient(*http.Client) Option  //   use this client for every request
func WithMaxRetries(n int) Option         //   retries after the first try; default 3
func WithUserAgent(suffix string) Option  //   appended: "shipit-go/<Version> <suffix>"

func (c *Client) GetDeployment(ctx context.Context, id string) (*Deployment, error)
func (c *Client) CreateDeployment(ctx context.Context, r DeploymentRequest) (*Deployment, error)

type DeploymentRequest struct{ Service, Version, Environment, Strategy string }
type Deployment struct {
    ID, Service, Version, Environment, Status string
    CreatedAt time.Time
}
type APIError struct{ StatusCode int; Code, Message, RequestID string }  // implements error
var ErrNotFound error                     // errors.Is(err, ErrNotFound) for any 404
```

## The behaviour

| Rule | Detail |
| --- | --- |
| Auth | `Authorization: Bearer <token>` on every request |
| Identify the caller | `User-Agent: shipit-go/<Version>[ <suffix>]` |
| Forward compatible | unknown JSON fields, and status values the SDK doesn't know, are not errors (p1: a new response enum value is a WARNING for exactly this reason) |
| Typed errors | any non-2xx becomes `*APIError`: `Code`/`Message` from the body `{"error":{"code","message"}}`, `RequestID` from `X-Request-Id`; 404 also matches `ErrNotFound` |
| Retries | retry 429, 502, 503, 504 and network errors, up to `MaxRetries`; never retry other 4xx. Wait `Retry-After` seconds when the server sends it, otherwise exponential backoff with jitter, capped |
| Idempotency | `CreateDeployment` sends an `Idempotency-Key`: one fresh key per call, the **same** key on each retry of that call |
| Context | a cancelled or expired context stops the wait between retries at once; the error wraps `ctx.Err()` |
| Empty optional fields | left out of the request JSON, not sent as `""` |

## Read first

- oapi-codegen README (github.com/oapi-codegen/oapi-codegen): the `go get -tool` install,
  the config file, `client: true`, `ClientWithResponses`, `WithHTTPClient` and
  `WithRequestEditorFn`. Hint: the generated client takes any `HttpRequestDoer`.
- go.dev/doc/modules/managing-dependencies (the tools section).
- *Learning Go* 2e, ch 10 (modules and packages) and the errors chapter (`errors.Is/As`,
  wrapping).
- Azure SDK general guidelines (azure.github.io/azure-sdk/general_introduction.html):
  idiomatic, consistent, approachable, diagnosable, dependable.

## Grading

```bash
./verify.sh
```

On a scratch copy of your repo it checks: the module path; oapi-codegen pinned as a tool;
a `//go:generate` line; `gofmt` and `go vet` clean; **`go generate ./...` changes nothing**
(generated code matches the spec); your own tests pass; then it drops
`acceptance_test.go` in as `zz_acceptance_test.go` and runs it. The acceptance test is
readable: it's the contract. Don't copy it into your repo; write your own tests.

## Rules

- **No AI assistance.** Sketch the layering (generated client → your retrying
  `HttpRequestDoer` → public facade) on paper before you type.

## Done when

`verify.sh` prints PASS **and** you can say in two minutes why the generated code is
internal, why a POST needs an idempotency key before it can be retried, and what would
change if a second team wanted the same SDK in Python (answer: generate again from the
same spec, write the same thin layer, keep the behaviour table identical).
