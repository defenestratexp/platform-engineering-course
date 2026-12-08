# l21 gRPC services: protobuf contracts, deadlines, status codes and load balancing

By the end you can design protobuf messages that evolve without breaking anyone, implement
unary and streaming gRPC methods in Go, pass deadlines and cancellation through every hop,
return status codes and error details callers can act on, put auth, logging and metrics in
interceptors, serve the standard health protocol, and explain why gRPC on Kubernetes needs
more than a `ClusterIP` Service to spread load.

## Why it matters on a platform team

Inside most large platforms, service-to-service traffic is gRPC: it's typed, fast, and the
`.proto` files are a contract every language can generate code from. The platform team
usually owns what surrounds it: the shared interceptors, the proto linting and
breaking-change checks in CI, the health probes, the mesh or load-balancing setup. The
incidents are predictable: a missing deadline that turns one slow dependency into a
cluster-wide pile-up, a renumbered field that silently corrupts data between two versions
mid-rollout, and a new deployment whose pods sit idle because every client is pinned to the
old ones.

## Concepts

### Protocol Buffers: the contract

A `.proto` file declares **messages** (the data) and **services** (the methods). `protoc`
and its plugins generate code from it: `protoc-gen-go` writes the message types
(`*.pb.go`), `protoc-gen-go-grpc` writes the client and server interfaces (`*_grpc.pb.go`).
`buf` is a popular wrapper that adds linting and breaking-change detection.

```proto
syntax = "proto3";
package shipping.v1;
option go_package = "example.com/shipping/gen/shipping/v1;shippingv1";

import "google/protobuf/timestamp.proto";

message Parcel {
  string id = 1;
  int64 weight_grams = 2;
  google.protobuf.Timestamp shipped_at = 3;
  repeated string tags = 4;
}
```

Each field has a **name**, a **type** and a **number**. On the wire there are no names,
only numbers: each field is a tag (the field number shifted left 3 bits, OR'd with a 3-bit
wire type) followed by the value. `id = 1` holding `"ab"` encodes as `0a 02 61 62`: tag
`0x0a` is field 1 with wire type 2 (length-delimited), then length 2, then the bytes.
Numbers 1 to 15 fit in a one-byte tag, so give them to the fields present in almost every
message.

That has one consequence that matters more than any other: **the field number is the
contract, not the name.** Renaming a field is safe on the wire (it breaks JSON mapping and
generated code, not old binaries); changing its number or type is not.

### Evolving a schema without breaking anyone

During a rolling update, old and new versions of a service run side by side, so every
message must be readable by both. The rules:

- **Add fields freely**, with new numbers. Old readers skip fields they don't know (and Go
  keeps them as unknown fields, so a proxy passing the message on doesn't lose them). New
  readers see the zero value when an old writer didn't set the field, so make sure zero
  means "not set" or use presence (below).
- **Never reuse or renumber.** When you delete a field, reserve its number and name so no
  one can reuse them with a different meaning:

  ```proto
  message Parcel {
    reserved 5, 8 to 10;
    reserved "insurance_code";
  }
  ```

- **Don't change a field's type**, except between a few wire-compatible pairs
  (`int32`/`int64`/`uint32`/`uint64`/`bool` share the varint encoding, with truncation
  risks). Changing `string` to `int64` makes old and new decode garbage.
- **Enums:** the first value must be zero and should mean "unspecified"
  (`STATUS_UNSPECIFIED = 0`), so a missing value isn't mistaken for a real one. Adding a
  value is wire-safe, but old code that switches on the enum must have a default branch.
- **`oneof`**: at most one of a set of fields is set. Adding a member is safe for new
  readers, but old readers see none of the members set. Moving an existing field into or
  out of a `oneof` can lose data. Don't.
- **No `required`.** proto3 removed it because a required field can never be removed.
  Validate in code.

Presence: in proto3 a scalar left at zero is indistinguishable from one never set. If zero
is a legal value (a price of 0, a quota of 0), use `optional int64 quota = 6;` (Go gets a
pointer and the `GetQuota()`/`Quota != nil` check), or a message type, which always has
presence (nil vs empty).

**Well-known types** (`google/protobuf/*.proto`) cover common shapes: `Timestamp` and
`Duration` (never a bare `int64` of "seconds since something"), `FieldMask` for partial
updates, `Struct`/`Value` for genuinely free-form JSON, `Empty`. In Go they live in
`google.golang.org/protobuf/types/known/...` (`timestamppb.New(t)`, `ts.AsTime()`).

Conventions that save trouble later: a version in the package (`shipping.v1`), one request
and one response message per RPC even if they hold one field (so you can add fields
without changing the method), and `buf breaking` (or an equivalent) in CI against the main
branch.

### gRPC: four kinds of method

gRPC runs on HTTP/2: every call is a `POST` to `/<package>.<Service>/<Method>`, messages
travel as length-prefixed protobuf frames, and the result arrives as a **status** in HTTP/2
trailers. Where the keyword `stream` appears decides the shape:

```proto
service Shipping {
  rpc GetParcel(GetParcelRequest) returns (GetParcelResponse);               // unary
  rpc TrackParcel(TrackParcelRequest) returns (stream TrackParcelResponse);  // server streaming
  rpc UploadScans(stream UploadScansRequest) returns (UploadScansResponse);  // client streaming
  rpc Chat(stream ChatRequest) returns (stream ChatResponse);                // bidirectional
}
```

The generated server interface has one method per RPC. Embed the generated
`Unimplemented...Server` struct in your implementation so that methods added to the proto
later compile and answer `UNIMPLEMENTED` instead of breaking the build:

```go
type shippingServer struct {
	shippingv1.UnimplementedShippingServer
	store Store
}

func (s *shippingServer) GetParcel(ctx context.Context, req *shippingv1.GetParcelRequest) (*shippingv1.GetParcelResponse, error) {
	p, err := s.store.Parcel(ctx, req.GetId())
	// ...
}

// server streaming: send as many messages as you like, return to end with a status
func (s *shippingServer) TrackParcel(req *shippingv1.TrackParcelRequest, stream grpc.ServerStreamingServer[shippingv1.TrackParcelResponse]) error {
	for ev := range s.store.Events(stream.Context(), req.GetId()) {
		if err := stream.Send(&shippingv1.TrackParcelResponse{Event: ev}); err != nil {
			return err // the client went away
		}
	}
	return nil
}
```

Use the `Get...()` accessors: they are nil-safe, so `req.GetParcel().GetId()` doesn't panic
when `Parcel` is unset. Use streams where the data is genuinely a sequence (large results,
progress, events). A stream holds an HTTP/2 stream and a goroutine on both sides for its
lifetime, and it can't be load-balanced message by message.

Clients: `grpc.NewClient(target, opts...)` creates a `*grpc.ClientConn`, which is lazy (it
connects on first use), long-lived, safe for concurrent use and multiplexes all calls over
its connections. Create one per target at startup and share it; never one per request.

### Deadlines and cancellation

A gRPC call has a **deadline**, not just a timeout: the client sets it with
`context.WithTimeout`, and gRPC sends the remaining time in the `grpc-timeout` header. The
server sees it as its handler's `ctx.Deadline()`. When it passes, both sides get
`DEADLINE_EXCEEDED` and the server's `ctx` is cancelled. If the client cancels (`cancel()`,
or the user closed the page), the server's `ctx` is cancelled too.

That only protects the *next* hop if the handler **passes its own `ctx` into downstream
calls**:

```go
func (s *server) GetQuote(ctx context.Context, req *quotev1.GetQuoteRequest) (*quotev1.GetQuoteResponse, error) {
	// the earlier of the caller's deadline and our own budget for this dependency
	ctx, cancel := context.WithTimeout(ctx, 800*time.Millisecond)
	defer cancel()
	rate, err := s.rates.GetRate(ctx, &ratesv1.GetRateRequest{Currency: req.GetCurrency()})
	// ...
}
```

With `context.Background()` instead, a caller that gave up after 1 s leaves the downstream
call running for as long as *it* likes; under load those orphaned calls pile up (goroutines,
connections, database queries) and turn a slow dependency into an outage everywhere. With
the incoming `ctx`, the whole chain stops at the original caller's deadline.

Two rules go with it: **every outgoing call has a deadline** (a client that sets none waits
forever), and **always `defer cancel()`** (otherwise the timer lives until it fires; `go vet`
reports the lost cancel).

### Status codes and error details

Every call ends with a **status**: a code from a fixed set of 17, a message, and optional
typed details. A handler that returns a plain Go error sends `UNKNOWN`, which tells the
caller nothing. Return `status.Error(codes.X, msg)` instead, chosen for what the caller
should do:

| Code | Use for | Retry? |
|---|---|---|
| `INVALID_ARGUMENT` | bad input, whatever the system state | no |
| `NOT_FOUND`, `ALREADY_EXISTS` | the resource doesn't / does exist | no |
| `FAILED_PRECONDITION` | the system isn't in the state the call needs | not until it is |
| `PERMISSION_DENIED` / `UNAUTHENTICATED` | not allowed / no valid credentials | no / with new credentials |
| `RESOURCE_EXHAUSTED` | quota or rate limit | yes, with backoff |
| `UNAVAILABLE` | transient: the service or a dependency is down | yes, with backoff |
| `DEADLINE_EXCEEDED`, `CANCELED` | the deadline passed / the caller cancelled | caller's choice |
| `INTERNAL` | a bug, an invariant broken | no |
| `UNIMPLEMENTED` | method not implemented | no |

Map a dependency's errors deliberately. If the pricing service says `NOT_FOUND`, passing
that through would tell your caller *its* product doesn't exist; if pricing is
`UNAVAILABLE`, your caller should see `UNAVAILABLE` (retryable), not `INTERNAL`. Clients
read codes with `status.Code(err)` or `status.Convert(err)`.

**Rich details** attach typed protobuf messages to a status. The standard ones are in
`google.golang.org/genproto/googleapis/rpc/errdetails`: `BadRequest` (field violations),
`ErrorInfo` (a machine-readable reason), `RetryInfo` (how long to wait),
`QuotaFailure`, `ResourceInfo` and others.

```go
st := status.New(codes.InvalidArgument, "weight_grams: must be positive")
st, err := st.WithDetails(&errdetails.BadRequest{
	FieldViolations: []*errdetails.BadRequest_FieldViolation{
		{Field: "weight_grams", Description: "must be positive"},
	},
})
if err != nil { /* fall back to the plain status */ }
return nil, st.Err()

// client side
for _, d := range status.Convert(err).Details() {
	if br, ok := d.(*errdetails.BadRequest); ok { /* br.GetFieldViolations() */ }
}
```

As with HTTP problem details, never put internals (SQL, hostnames, stack traces) in a
status message that leaves your service.

### Metadata

**Metadata** is gRPC's headers: string keys (lower-case; a `-bin` suffix means binary
values), each with a list of values. Clients attach it with
`metadata.AppendToOutgoingContext(ctx, "authorization", "Bearer ...")`; servers read it with
`metadata.FromIncomingContext(ctx)`. Servers can send **header** metadata (before the
first response message, `grpc.SetHeader`) and **trailer** metadata (with the status,
`grpc.SetTrailer`).

Incoming metadata is **not** forwarded to downstream calls. The incoming and outgoing
metadata live under different context keys, so a request id, a tenant id or a trace header
reaches the next hop only if your code copies it. (OpenTelemetry's gRPC instrumentation
does this for trace context; see [03/l08](../../03-go-devops-tooling/l08-opentelemetry/).)

### Interceptors

An **interceptor** is gRPC's middleware: a function that wraps every call, so auth,
logging, metrics, panic recovery and tracing are written once.

```go
func logUnary(log *slog.Logger) grpc.UnaryServerInterceptor {
	return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, next grpc.UnaryHandler) (any, error) {
		start := time.Now()
		resp, err := next(ctx, req)
		log.InfoContext(ctx, "rpc", "method", info.FullMethod,
			"code", status.Code(err).String(), "duration", time.Since(start))
		return resp, err
	}
}

srv := grpc.NewServer(
	grpc.ChainUnaryInterceptor(recoverUnary, logUnary(log), authUnary),
	grpc.ChainStreamInterceptor(recoverStream, logStream(log), authStream),
)
```

- **Unary and stream interceptors are separate.** Install only the unary one and every
  streaming method is unauthenticated. A stream interceptor gets a `grpc.ServerStream`; to
  hand the handler a new context (with the caller's identity in it), wrap the stream in a
  struct that embeds it and overrides `Context()`.
- **Order matters.** `ChainUnaryInterceptor(a, b, c)` runs `a` outermost. Recovery goes
  first (it must catch panics in everything else); logging before auth if you want rejected
  calls logged.
- `info.FullMethod` (`/catalog.v1.CatalogService/GetProduct`) lets an interceptor skip some
  methods, such as health checks, or apply per-method policy.
- Metrics: count calls by method and code and record a latency histogram. The
  `go-grpc-middleware` project (v2) has ready-made logging, auth, recovery, rate-limit and
  Prometheus interceptors; the OpenTelemetry gRPC instrumentation adds traces.
- Clients have interceptors too (`grpc.WithChainUnaryInterceptor`), the usual home for
  per-call deadlines, retries and adding credentials.

### Health checking, reflection and keepalive

**The health protocol** is a standard service, `grpc.health.v1.Health`, with `Check` and
`Watch`. Go ships it in `google.golang.org/grpc/health`:

```go
hs := health.NewServer()
hs.SetServingStatus("", healthpb.HealthCheckResponse_SERVING)                        // the whole server
hs.SetServingStatus("catalog.v1.CatalogService", healthpb.HealthCheckResponse_SERVING) // one service
healthpb.RegisterHealthServer(srv, hs)
// on shutdown: hs.Shutdown() sets everything NOT_SERVING before GracefulStop
```

Kubernetes probes speak it natively (`grpc: {port: 9090}` in a probe, GA since 1.27), as do
load balancers and `grpc-health-probe`. Probes don't carry credentials, so the auth
interceptor must let the health service through. What each probe should check is the same
question as for HTTP ([l19](../l19-probes-shutdown/)).

**Server reflection** (`reflection.Register(srv)`) lets tools such as `grpcurl` and
`grpcui` discover services and message shapes at run time, without the `.proto` files.
Handy in development; many teams turn it off in production because it publishes the whole
API surface.

**Keepalive** sends HTTP/2 pings on idle connections, so dead peers are noticed and idle
connections aren't silently dropped by NATs and load balancers. The server's
`keepalive.EnforcementPolicy` rejects clients that ping too often (they get
`GOAWAY ... too_many_pings`), so client and server settings must agree. The server's
`keepalive.ServerParameters{MaxConnectionAge: ...}` closes connections after a while,
gracefully, which matters for the next topic.

### Load balancing: why L4 isn't enough

A gRPC client opens **one HTTP/2 connection** per backend address and multiplexes every
call over it, for hours. A Kubernetes `ClusterIP` Service is load-balanced by kube-proxy at
**connection** time (L4): it picks a pod when the connection opens, and every call on that
connection goes to the same pod. Result: each client pins all its traffic to one pod, load
is as uneven as the clients are, and pods added by a scale-up or a rollout get nothing
until clients reconnect.

The fixes, from simplest:

- **Client-side load balancing.** Make the Service **headless** (`clusterIP: None`), so its
  DNS name returns every ready pod's IP. Dial it with the `dns` resolver and the
  `round_robin` policy; the client opens a connection to each pod and spreads calls:

  ```go
  conn, err := grpc.NewClient("dns:///pricing.shop.svc.cluster.local:9090",
  	grpc.WithTransportCredentials(creds),
  	grpc.WithDefaultServiceConfig(`{"loadBalancingConfig": [{"round_robin":{}}]}`))
  ```

  The catch: the client only learns about new pods when it re-resolves DNS, which happens
  when a connection breaks. Setting `MaxConnectionAge` on the servers forces periodic
  reconnects and so periodic re-resolution.
- **An L7 proxy** that understands HTTP/2 and balances per request: a service mesh sidecar
  (Envoy in Istio, or Linkerd's proxy), or an L7 gateway (Gateway API `GRPCRoute`).
- **xDS**: grpc-go can take its load-balancing config from an xDS control plane directly
  ("proxyless" mesh).

The same applies to cloud load balancers: an L4 (TCP/network) load balancer has the same
pinning problem; an L7 (application/HTTP2) one balances per request.

## Try it

From the challenge's `work/` directory (run `./setup.sh` first), in three terminals:

```bash
go run ./cmd/pricing -slow 2s                # terminal 1: a pricing service that takes 2s
go run ./cmd/catalog                         # terminal 2: your server (after the challenge)
go run ./cmd/catalogctl -timeout 500ms get p-007   # terminal 3
```

Before you've done the challenge, catalogctl reports `code=Unimplemented`: the server has no
services registered. After it, you should see `code=DeadlineExceeded` after about 500 ms,
and in the pricing log a call that arrived with about 500 ms left and a "caller gave up"
line at the same moment. Restart pricing without `-slow`, then:

```bash
go run ./cmd/catalogctl -token '' get p-007        # Unauthenticated
go run ./cmd/catalogctl get nope                   # InvalidArgument, field id
go run ./cmd/catalogctl -token '' health           # SERVING: probes need no token
go run ./cmd/catalogctl -request-id abc get p-001  # pricing logs x-request-id=[abc]
```

See the wire format for yourself:

```go
// work/cmd/wire/main.go; run it from work/ with: go run ./cmd/wire
package main

import (
	"fmt"

	"google.golang.org/protobuf/proto"

	pricingv1 "example.com/catalog/gen/pricing/v1"
)

func main() {
	b, _ := proto.Marshal(&pricingv1.Money{CurrencyCode: "EUR", Units: 300})
	fmt.Printf("% x\n", b) // 0a 03 45 55 52 10 ac 02
}
```

`0a` is field 1, length-delimited; `03` its length; `45 55 52` is "EUR". `10` is field 2,
varint; `ac 02` is 300 in 7-bit groups, low group first.

## Common mistakes

- **`context.Background()` for downstream calls** inside a handler. Deadlines and
  cancellation stop at your service; abandoned work piles up behind it.
- **No deadline on the client.** The default is none: a hung server holds the call forever.
- **Plain Go errors from handlers.** Callers get `UNKNOWN` and can't decide whether to retry.
- **Passing a dependency's code straight through.** Their `NOT_FOUND` isn't yours.
- **A unary auth interceptor and no stream interceptor.** Every streaming method is open.
- **Auth on the health service.** Every probe fails with `UNAUTHENTICATED`, every pod is
  restarted or marked unready.
- **Reusing or renumbering a field**, or changing its type. Old and new pods decode each
  other's messages wrongly during the rollout, without an error.
- **Treating zero as "not set"** where zero is a real value (a free product, an empty
  quota). Use a message or `optional`.
- **One `ClientConn` per request.** Slow (a new HTTP/2 connection and TLS handshake each
  time) and leaky. Share one per target.
- **Relying on a `ClusterIP` Service to balance gRPC.** It balances connections, not calls.
- **Ignoring `Send`'s error in a streaming handler.** The client is gone; stop working.
- **Keepalive pings more often than the server permits.** Connections are closed with
  `too_many_pings`.

## Check yourself

1. You delete field `string coupon = 7;` from a message. What do you add to the `.proto`,
   and what could happen without it?
2. Service A (deadline 1 s from its caller) calls B, which calls C. B passes its incoming
   `ctx` to C and C takes 3 s. What does each service see, and when?
3. Your service's dependency returns `NOT_FOUND` for a lookup that is optional for you. What
   code should your caller see, and why not `NOT_FOUND`?
4. Why does a stream interceptor need to wrap the `ServerStream` to add the caller's
   identity to the context, when a unary one just passes a new `ctx` on?
5. A deployment scales from 3 to 10 pods behind a `ClusterIP` Service. CPU on the 3 old pods
   stays high and the 7 new ones are idle. Why, and what are two fixes?
6. When is it right to make a price an `optional int64` or a message rather than a plain
   `int64`?

<details>
<summary>Answers</summary>

1. `reserved 7; reserved "coupon";`. Without it, someone can later add a new field 7 of a
   different type; old binaries still running (or old stored messages) would decode it as
   the old string field, silently wrong.
2. A's caller gives up at 1 s. A's ctx is cancelled at 1 s; B received the remaining
   deadline (a bit under 1 s) and its ctx is cancelled at about the same moment; C got
   B's ctx deadline the same way, so C's ctx is cancelled too and the call to C ends with
   `DEADLINE_EXCEEDED` (or `CANCELED`), instead of running for 3 s.
3. The result your API defines for "no price": usually success with the optional part
   missing. If the dependency is required, `UNAVAILABLE` or `INTERNAL` depending on
   whether it's transient. Passing `NOT_FOUND` through would tell the caller the thing *it*
   asked for doesn't exist.
4. A streaming handler doesn't get a `ctx` argument: it gets the stream and calls
   `stream.Context()`. The only way to change what that returns is to give the handler a
   stream whose `Context()` method returns the new context.
5. Each client holds one long-lived HTTP/2 connection, and kube-proxy picked a pod when it
   was opened, so all calls keep going to the old pods; new pods only get clients that
   connect later. Fixes: headless Service with client-side `round_robin` (plus
   `MaxConnectionAge` so clients re-resolve), or an L7 proxy/mesh that balances per call.
6. When zero is a legitimate value that must be distinguishable from "not set": a free item
   vs an item with no price yet. A plain proto3 scalar can't tell them apart.

</details>

## Further reading

- *gRPC Microservices in Go* (Hüseyin Babal): ch. 2 (gRPC and microservices, call types),
  ch. 3 (protocol buffers, the wire format, compatibility), ch. 5 (interservice
  communication, status codes and error details), ch. 6 (resilient communication: deadlines,
  interceptors, TLS), ch. 7 (testing with mocks and bufconn-style setups), ch. 8
  (deployment, Services, and the load-balancing problem).
- *Microservices with Go*, 2nd ed. (Alexander Shuiskov): ch. 4 (serialization and protocol
  buffers), ch. 5 (synchronous communication with gRPC).
- [grpc.io guides](https://grpc.io/docs/guides/): deadlines, cancellation, error handling,
  health checking, interceptors, keepalive, load balancing, metadata, reflection.
- [gRPC status codes](https://grpc.io/docs/guides/status-codes/) and the
  [Google API design guide: errors](https://cloud.google.com/apis/design/errors).
- [protobuf.dev](https://protobuf.dev/): the proto3 language guide, "Updating a message
  type", the encoding guide, and Proto Best Practices.
- [gRPC health checking protocol](https://github.com/grpc/grpc/blob/master/doc/health-checking.md)
  and Kubernetes [gRPC probes](https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/#define-a-grpc-liveness-probe).
- Package docs: [google.golang.org/grpc](https://pkg.go.dev/google.golang.org/grpc),
  [status](https://pkg.go.dev/google.golang.org/grpc/status),
  [metadata](https://pkg.go.dev/google.golang.org/grpc/metadata),
  [test/bufconn](https://pkg.go.dev/google.golang.org/grpc/test/bufconn).
