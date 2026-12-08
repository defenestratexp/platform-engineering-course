# l21 challenge: a catalog service in gRPC

**Type:** build to a contract. **Time:** about 3 hours. **Needs:** Go 1.25+ (gcc for `-race`).
No `protoc` needed: the generated code is in `starter/gen/`.

The shop's catalog service answers product lookups for the web front end and for three
internal services. It calls the pricing service for every product it returns. Last
quarter's incident review had three findings: when pricing hung, catalog's handlers piled
up for minutes after their callers had given up; every failure reached callers as
`UNKNOWN`, so nobody's retry logic could tell a bad request from an outage; and the
Kubernetes gRPC probe failed on every pod after someone added authentication. Build the
service so none of that can happen.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build ./...    # builds offline from vendor/
```

`work/` is a module, `example.com/catalog`:

| Path | What it is |
|---|---|
| `proto/catalog/v1/catalog.proto`, `proto/pricing/v1/pricing.proto` | the service definitions (read them) |
| `gen/` | code generated from them by `gen.sh` (committed; don't edit) |
| `catalog.go` | `Config` and `NewServer`: **your work starts here** |
| `deps.go` | blank imports that keep the packages you need in `vendor/` |
| `vendor/` | `google.golang.org/grpc` v1.84.0, `google.golang.org/protobuf` v1.36.11, `genproto/googleapis/rpc` |
| `cmd/pricing` | a fake pricing service (`-slow 3s` makes it hang) |
| `cmd/catalog` | runs your server on `:9090` with a demo catalogue, token `dev-token` |
| `cmd/catalogctl` | a client: `get p-007`, `list tools`, `health`, `-timeout`, `-token ''`, `-request-id` |

Keep the exported names and signatures in `catalog.go`. Use only the vendored modules
(don't add modules: the grade runs offline).

## The contract

`NewServer(cfg)` returns a `*grpc.Server` with `catalog.v1.CatalogService` and the standard
health service `grpc.health.v1.Health` registered. It returns an error when `cfg.Pricing`
is nil.

**Authentication.** Every RPC except the health service's needs the metadata
`authorization: Bearer <token>` with a token from `cfg.Tokens`. Anything else (missing,
unknown token, another scheme) is `UNAUTHENTICATED`, for unary **and** streaming RPCs,
before the handler runs: an unauthenticated call never reaches pricing. Do it in
interceptors, not in each handler.

**Health.** `Check` with service `""` or `"catalog.v1.CatalogService"` answers `SERVING`,
with no token. Any other service name is `NOT_FOUND`.

**GetProduct(id).**

| Situation | Result |
|---|---|
| `id` isn't `p-` followed by 1 to 8 digits | `INVALID_ARGUMENT` with a `google.rpc.BadRequest` detail whose field violation names field `id` (and has a description); pricing not called |
| no product with that id | `NOT_FOUND`; pricing not called |
| pricing returns the price | the product with that price (any price in `cfg.Products` is ignored) |
| pricing answers `NOT_FOUND` | the product with **no** price (`Price` nil) |
| pricing fails any other way | `UNAVAILABLE` |
| the caller's deadline passes, or the caller cancels | the call ends with `DEADLINE_EXCEEDED` / `CANCELED`, and so does the pricing call |

**ListProducts(category)** streams every product in the category in ascending id order,
each priced by the same rules (no price on pricing's `NOT_FOUND`). An empty `category` is
`INVALID_ARGUMENT` (field `category`). An unknown category streams nothing and ends `OK`.
If pricing fails for a product, the products before it have been sent and the stream ends
`UNAVAILABLE`. A deadline that passes mid-stream ends it with `DEADLINE_EXCEEDED`.

**The pricing call.** Each call's context comes from the incoming request, so the caller's
deadline and cancellation reach pricing. Its deadline is the earlier of the caller's
deadline and now + `cfg.DownstreamTimeout` (0 means 2 s); a call whose caller set no
deadline still gets one.

**Request ids.** If the caller sends metadata `x-request-id`, the pricing call carries the
same value. If it doesn't, the server makes up a new, unique one per request and sends that.
Either way the id is returned to the caller in the response **header** metadata
`x-request-id`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 10 seconds)
```

`verify.sh` builds offline from `vendor/`, checks gofmt (outside `gen/` and `vendor/`) and
go vet, then adds its own tests as an external package and runs everything with `-race`.
The tests start your server on an in-memory `bufconn` listener with a fake pricing
service that records the deadline each call arrived with, when its context ended, and its
metadata; then they call your server as a client and check codes, error details, streams,
health and timings. Any implementation that keeps the contract passes.

And you can explain, without notes, what would have happened to pricing's handlers if you
had called it with `context.Background()`, and why a Kubernetes `ClusterIP` Service
doesn't spread one client's gRPC calls across pods.

## Rules

- No AI assistance. `go doc google.golang.org/grpc`, `go doc google.golang.org/grpc/status`,
  `go doc google.golang.org/grpc/metadata`, the generated code in `gen/`, grpc.io and the
  tutorial are your references. (`go doc` works offline: run it inside `work/`.)
- Write your own tests first with `bufconn`; the starter has none. Note in `MY-NOTES.md`
  one bug your tests found and one only `verify.sh` found.
- Don't edit `verify.sh`, `starter/`, `gen/` or the `.proto` files.
