# 14 Services in Go

Building and shipping HTTP services in Go. The first part of this module is one long build:
**notebin**, a small site where people share plain-text notes that expire. You start from an
empty directory and finish with a hardened, tested service running on Kubernetes, adding one
production concern per lesson: routing, templates, configuration and logging, a MySQL
database, middleware, forms, sessions, HTTPS, accounts, request context, a single binary,
a real test suite, a container image, a CI pipeline, a deployment, and probes with graceful
shutdown.

The service is deliberately ordinary. Platform teams spend much of their time reviewing,
running and debugging services exactly like it, and the questions that come up in an
incident ("why did every pod restart when the database blipped?", "why does this pod keep
running for 30 seconds after the deploy?", "who can read that session cookie?") are answered
by the details these lessons build.

The second part (l20-l23) is about the space *between* services, and each lesson builds a
small service or tool of its own, independent of notebin: a REST API held to an OpenAPI
contract, a gRPC service that passes deadlines and cancellation downstream, an order flow
that survives duplicate, reordered and lost messages, and a consumer-driven contract
verifier.

The third part (l24-l26) goes from events to serverless: an event-sourced ledger with a
CQRS read model, upcasters and an orchestrated saga; a Pub/Sub push handler built for
Cloud Run (CloudEvents, acknowledgement and dead-lettering, cold starts, graceful
shutdown) with a cost model; and the Terraform that deploys it with least-privilege
identities, reviewed and checked offline. Google Cloud leads, with the AWS equivalents
alongside.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [A module, a server and a router](l01-routing/) | build: the route table, with exact matches, validated ids, 405 + `Allow` | Go 1.25+ |
| l02 | [Project layout, templates and static files](l02-templates-static/) | build: an HTML layout with a partial, a static file server that can't be walked out of | Go 1.25+ |
| l03 | [Configuration, structured logging and central error handling](l03-config-logging/) | build: flags, `log/slog`, an application struct, errors logged but never leaked | Go 1.25+ |
| l04 | [A database and a least-privilege account](l04-mysql-setup/) | build: the schema and a `web` user that can read and write rows and nothing else | Docker |
| l05 | [`database/sql`: the pool and a model](l05-database-model/) | build: a pool checked at start-up, a notes model, 404 for missing and expired notes | Go 1.25+, Docker |
| l06 | [Dynamic templates, a template cache and safe rendering](l06-dynamic-templates/) | build: real data in HTML, escaped, buffered, parsed once at start-up | Go 1.25+, Docker |
| l07 | [Middleware](l07-middleware/) | build: security headers on every response, request logs, panic recovery | Go 1.25+, Docker |
| l08 | [Forms and validation](l08-forms-validation/) | build: server-side validation, 400 vs 422, Post/Redirect/Get | Go 1.25+, Docker |
| l09 | [Sessions in the database and flash messages](l09-sessions/) | build: sessions that survive a restart, a one-time flash | Go 1.25+, Docker |
| l10 | [A configured `http.Server`: TLS and timeouts](l10-https-server/) | build: HTTPS only, TLS 1.3, server errors in your log, slow clients dropped | Go 1.25+, Docker, openssl, git |
| l11 | [Accounts: signup, login, logout, authorization, CSRF](l11-authentication/) | build: bcrypt, session renewal, protected routes, CSRF tokens | Go 1.25+, Docker |
| l12 | [Request context for authentication](l12-request-context/) | build: a deleted account stops working on the next request | Go 1.25+, Docker |
| l13 | [One binary: embedded files](l13-embed-single-binary/) | build: templates and static files inside the binary, keys outside it | Go 1.25+, Docker |
| l14 | [Testing a web service](l14-testing/) | build: unit, handler, end-to-end, fake-backed and integration tests | Go 1.25+, gcc, Docker |
| l15 | [Account features and a JSON endpoint](l15-account-and-api/) | build: debug mode, a JSON API, an account page, return-after-login, change password | Go 1.25+, Docker, Python 3 |
| l16 | [A small, non-root container image](l16-container-image/) | build: a multi-stage, shell-free image under 40 MB | Docker |
| l17 | [A CI pipeline for the service](l17-ci-pipeline/) | build: a GitHub Actions workflow, reviewed offline | Go 1.25+, Python 3 + PyYAML |
| l18 | [Deploying to Kubernetes](l18-deploy-k3d/) | build: a hardened Deployment and Service on k3d, secrets from Secrets | k3d `practice`, kubectl, Docker |
| l19 | [Health endpoints, probes and graceful shutdown](l19-probes-shutdown/) | build: liveness vs readiness, explicit probe timeouts, a clean SIGTERM | k3d `practice`, kubectl, Docker |
| l20 | [REST API design](l20-rest-api-design/) | build: an inventory API to an OpenAPI contract: problem+json, ETag/If-Match, idempotency keys, stable cursors, 429 | Go 1.25+ |
| l21 | [gRPC services](l21-grpc-services/) | build: a catalog service with auth interceptors, status details, deadline propagation, streaming and health | Go 1.25+ (vendored gRPC, no protoc) |
| l22 | [Microservice communication](l22-microservice-communication/) | build: outbox, relay and idempotent consumer under chaos, plus a client with a retry budget and circuit breaker | Go 1.25+ |
| l23 | [Testing APIs between services](l23-api-and-service-testing/) | build: a consumer-driven contract verifier with matchers and provider states | Go 1.25+ |
| l24 | [Event-driven architecture](l24-event-driven-architecture/) | build: an event store with optimistic concurrency, an upcaster, a projection that matches its replay, a saga that compensates | Go 1.25+ |
| l25 | [Serverless with Go](l25-serverless-with-go/) | fix: a Pub/Sub push / CloudEvents handler that acks only what it did, dead-letters poison, starts fast and drains; plus a cost model | Go 1.25+, Python 3 |
| l26 | [Serverless IaC and operations](l26-serverless-iac-and-ops/) (optional) | fix: Cloud Run + Pub/Sub + DLQ + IAM in Terraform, graded on an offline plan (☁ real deploy optional, validate-only) | Terraform 1.9+, Python 3 |

Order: l01 to l19. Each lesson builds on the one before, but each challenge starts on its own
(see below), so you can jump in anywhere. The tutorials are the place to read in order.
l20-l23 can follow l15 (they need HTTP handlers and tests, not containers or Kubernetes);
read them in order, since each refers back to the one before. l24-l26 follow l22 (l24
builds on its outbox and idempotent consumer; l25 on l19's probes and shutdown; l26 on 08
Terraform). Their challenges don't use notebin or the lab database: each `setup.sh` copies
a starter to `work/`, and each `verify.sh` grades a copy offline (l20-l24 add their own Go
tests; l25 drives your built binary against a fake downstream; l26 checks a Terraform plan
made without cloud credentials).

## Prerequisites

- [01 Go core](../01-go-core/): especially interfaces ([l06](../01-go-core/l06-methods-interfaces/)),
  errors ([l08](../01-go-core/l08-errors/)), modules ([l09](../01-go-core/l09-modules-packages/))
  and tests ([l12](../01-go-core/l12-testing/)).
- [02 Go concurrency](../02-go-concurrency/): goroutines and `context`, for l12 and l19.
- [04 Containers](../04-containers/) before l16, and
  [05 Kubernetes core](../05-kubernetes-core/) before l18-l19.
- [10/l01 Pipeline design](../10-cicd-gitops/l01-pipeline-design/) before l17: l17 applies
  it to this service rather than repeating it.
- Basic SQL (`CREATE TABLE`, `SELECT ... WHERE`, `INSERT`).
- [03/l07 Designing for failure](../03-go-devops-tooling/l07-designing-for-failure/) before
  l22 (backoff, idempotency keys and breakers from the client side), and
  [02/l06](../02-go-concurrency/l06-concurrency-at-scale/) (rate limiting) before l20.

## How the challenges work

```bash
cd l05-database-model/challenge
cat README.md     # the contract
./setup.sh        # copies starter/ to work/ (git-ignored), rebuilds the lab database
cd work
go run ./cmd/web -dsn "$(../../../lib-notebin/db dsn)"
#  ... build to the contract, keep MY-NOTES.md ...
cd .. && ./verify.sh   # 0 = PASS, 1 = FAIL, 2 = not runnable (environment, not you)
./teardown.sh          # removes the database container (and namespaces/images in l16-l19)
```

**The starter is the previous lesson's finished app.** Each challenge's `starter/` holds
notebin exactly as it stands at the end of the lesson before, written by the course.
`setup.sh` copies it to `work/`, so every lesson starts from a known-good state even if your
own earlier version differs. Your `work/` is never overwritten: delete it to start a lesson
over. Compare your previous lesson's code with the next starter; it's a useful review.

**Every `verify.sh` checks behaviour from the outside.** It builds `work/cmd/web`, starts it
on a spare port (4471 by default, `NB_PORT` to change it; l01 and l02 use 4000), and talks to
it over HTTP(S) and SQL: status codes, headers, rows. Any design that behaves correctly
passes. Each one grades its own lesson only: later lessons change some answers on purpose
(the database makes unknown ids `404`, logins turn `/note/create` into a redirect).

**Third-party modules are vendored.** The app uses three outside modules, each introduced by
the lesson that needs it: the MySQL driver (l05), the `scs` session manager and its MySQL
store (l09), and `golang.org/x/crypto` for bcrypt (l11). The starter of that lesson already
has them in `work/vendor/` and in `go.mod`, so everything builds offline; `go build` uses
`vendor/` automatically. Don't run `go mod tidy` without network access: it would drop a
module the starter declared but you haven't imported yet, and `go mod vendor` would then
remove it from `vendor/`.

### The lab database

From l04 on, `setup.sh` runs MySQL in a container called `course-m14-mysql`, published on
`127.0.0.1:33061` only (`M14_DB_PORT` to change it), and builds the schema up to the state
that lesson starts from. Passwords are generated per container. The helper
[`lib-notebin/db`](lib-notebin/db) does everything else:

```bash
../../lib-notebin/db dsn             # the DSN for your app: web:...@tcp(127.0.0.1:33061)/notebin?parseTime=true
../../lib-notebin/db password web    # just the password
../../lib-notebin/db root < x.sql    # run SQL as the administrator (migrations: the app user can't)
../../lib-notebin/db web -e 'SELECT id, title FROM notes'
../../lib-notebin/db test-dsn        # l14: the separate test database
```

The database is throwaway. Every `setup.sh` recreates it and every `teardown.sh` removes it,
so anything you want to keep belongs in a SQL file in `work/db/`. A real service would get
its credentials from a secret store; here they live in the container's own environment,
which is fine for a lab on localhost and wrong anywhere else.

l18 and l19 also attach the container to the k3d `practice` cluster's Docker network and
create a Service `mysql` in the lesson's namespace that points at it, so pods reach the same
database as `mysql:3306`.

### Docker and Kubernetes objects

Everything the challenges create is named `course-m14-*` (containers, images) or `m14-*`
(Kubernetes namespaces), and `teardown.sh` removes it. Images you import into k3d are
removed from the cluster's nodes too.

## Further reading

- *Let's Go* (Alex Edwards). Notebin follows a similar arc to the book's application, with
  its own code and its own design choices; each lesson cites the chapters it draws on.
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 13 (the standard library), ch. 14 (context),
  ch. 15 (tests).
- l20-l23: *Modern REST API Development in Go* (Jesús Espino), *gRPC Microservices in Go*
  (Hüseyin Babal), *Microservices with Go*, 2nd ed. (Alexander Shuiskov); each lesson cites
  the chapters it draws on.
- l24-l26: *Event-Driven Architecture in Golang* (Michael Stack) and *Hands-On Serverless
  Applications with Go* (Mohamed Labouardy); each lesson cites the chapters it draws on.
- [net/http](https://pkg.go.dev/net/http), [database/sql](https://pkg.go.dev/database/sql),
  [html/template](https://pkg.go.dev/html/template), [log/slog](https://pkg.go.dev/log/slog),
  [embed](https://pkg.go.dev/embed).
- [OWASP Cheat Sheet Series](https://cheatsheetseries.owasp.org/): session management,
  password storage, CSRF, HTTP headers.
