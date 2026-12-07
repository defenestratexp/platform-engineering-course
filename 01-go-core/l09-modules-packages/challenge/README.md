# l09 challenge: the deployer that only builds on one laptop

**Type:** break/fix. **Time:** 60-90 minutes.

## The ticket

> **PLAT-817** deployer: CI red since the retry v2 upgrade; staging box panics
>
> After the retry library moved to v2, `services/deployer` fails in CI. The author says it
> builds fine on their laptop. CI builds each module on its own, offline, with
> `GOWORK=off GOPROXY=off GOFLAGS=-mod=readonly`. First lines of the CI log:
>
> ```
> main.go:11:2: example.com/platform/libs/retry/v2@v2.1.0 (replaced by ../libs/retry): reading ../libs/retry/go.mod: open .../services/libs/retry/go.mod: no such file or directory
> package example.com/platform/services/deployer
> 	imports example.com/platform/services/deployer/config from main.go
> 	imports example.com/platform/services/deployer/plan from config.go
> 	imports example.com/platform/services/deployer/config from plan.go: import cycle not allowed
> ```
>
> Separately: someone ran an old build on the staging box and it died immediately with
> `panic: config: DEPLOYER_REGION is not set`. The deployer is supposed to default to the
> `local` region.

## Setup

```bash
./setup.sh                          # copies starter/ to work/ (git-ignored)
cd work
cat go.work
cd services/deployer
go build ./...                      # what the author sees (workspace mode)
GOWORK=off go build ./...           # closer to what CI sees
```

`work/` is a small monorepo with three modules and a workspace file:

```
work/
  go.work                           workspace: all three modules, for local development
  libs/retry/                       module example.com/platform/libs/retry, now at v2
    backoff/
  libs/health/                      module example.com/platform/libs/health
    internal/probe/
  services/deployer/                module example.com/platform/services/deployer
    config/  plan/  main.go
```

The CI log shows the first errors, not all of them. Expect each fix to uncover the next.

## Contract

- Each of the three modules builds, vets and passes `go test -race ./...` **on its own**,
  with `GOWORK=off GOPROXY=off GOFLAGS=-mod=readonly`, and its `go.mod` is tidy
  (`go mod tidy -diff` reports nothing).
- The deployer also still builds **in the workspace** (keep `go.work`).
- `libs/retry` is at major version 2 (its API broke in v2.0.0), so everything imports it by
  its v2 path, `example.com/platform/libs/retry/v2`. `verify.sh` adds a test to `libs/retry`
  that imports it that way. No package path without `/v2` may remain in the deployer's
  dependencies.
- `libs/health/internal/probe` stays internal (don't move it or make it public). The
  deployer's `-check` uses the `health` package's public API.
- The deployer runs with **no environment variables at all** and behaves like this:

  ```
  $ deployer -targets web,api,worker
  region: local
  strategy: rolling
  backoff: 200ms 400ms 800ms
  step 1: web
  step 2: api
  step 3: worker
  ```

  - Region: `-region` if given, else `$DEPLOYER_REGION` if set, else `local`.
  - `-strategy canary` marks the first step `(canary)`; `all-at-once` puts every target in
    one step. An unknown strategy exits 2 with its name in the message on stderr.
  - `-check host:port` prints `check host:port: up` or `check host:port: down` after the
    plan, and exits 3 when down.
- Don't change the module paths of `libs/health` or `services/deployer`, and don't vendor or
  copy library code into the deployer.

## Done when

```bash
cd ../../..       # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` works on a temporary copy, in CI conditions, and runs the deployer binary with an
empty environment. Without `python3` it skips the one check that needs a listening port.

## Rules

- No AI assistance. `go help modules`, `go help mod`, `go help work`, `go help gopath`
  (the section on internal directories) and the [Go Modules Reference](https://go.dev/ref/mod)
  are your references.
- Fix one error at a time and write each one in `MY-NOTES.md`: the message, what it meant,
  your fix.
- Don't edit `verify.sh` or `starter/`.
