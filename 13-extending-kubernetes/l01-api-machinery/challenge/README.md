# l01 challenge: apitool, a client that follows the rules

**Type:** build to a contract. **Time:** 90-150 minutes. **Needs:** Go 1.25+, k3d cluster
`practice` (context `k3d-practice`), `kubectl`, `jq`. Everything lives in namespace
`m13-l01`.

## The ticket

> **PLAT-611** · Priority: high
>
> Three scripts in the release tooling are going to be rewritten as one Go binary, and each
> one has a bug report against it:
>
> 1. `bump-deploy-counter.sh` keeps a counter in a ConfigMap. With several pipelines
>    running it comes out low.
> 2. `push-platform-defaults.sh` writes our default keys into shared ConfigMaps with
>    `kubectl apply`. Last week it wiped a key the dashboard team had added by hand, and
>    when we removed a default from the file it stayed in the cluster forever.
> 3. `audit-tail.sh` follows ConfigMap changes for the audit log. Every time the VPN
>    drops, it either stops, or reconnects and logs everything again from scratch.
>
> Write `apitool` with `bump`, `apply` and `watch` subcommands that get this right. It
> must take any kind for `apply`, not just ConfigMaps: the next step is pushing Roles and
> our own custom resources the same way.

## Setup

```bash
./setup.sh      # namespace m13-l01, and starter/ copied to work/ (git-ignored)
cd work
go build ./... && go run . bump --help
```

`work/` is a Go module, `example.com/apitool`. `main.go` (done) parses flags, loads the
kubeconfig, and maps errors to exit codes. You write `bump.go`, `apply.go` and `watch.go`:
each has a stub and a doc comment that is the contract. `vendor/` holds client-go and its
dependencies, so everything builds offline; `deps.go` only keeps the packages you might
need in the vendored set.

## Contract

All three take `--namespace` and the kubeconfig flags (`--kubeconfig`, `--context`). The
doc comments in the stubs are authoritative; in short:

**`apitool bump --namespace NS --name CM [--key count]`**

- Adds exactly 1 to the integer in `data[key]`. N successful calls, however many run at
  once, add exactly N. A conflict with another writer is not an error.
- Exit 0 when stored; exit 1 on a real failure (no such ConfigMap, not an integer).
- Typed clientset.

**`apitool apply --namespace NS --manager NAME [--force] FILE`**

- Server-side applies every object in a multi-document YAML file into `NS`, as field
  manager `NAME`. Any namespaced kind the server knows; refuses cluster-scoped kinds
  (exit 1, nothing created).
- Fields other managers own and the file doesn't mention survive. A field this manager
  applied before and the file no longer has is removed.
- A field owned by another manager with a different value: without `--force`, exit **3**,
  nothing changed, stderr names the other manager. With `--force`, take it over.
- Dynamic client, with discovery and a RESTMapper to find each kind's resource.

**`apitool watch --namespace NS --selector SEL --since RV --count N`**

- Prints the first `N` changes to matching ConfigMaps **after** resourceVersion `RV`, one
  line each, `TYPE NAME V` (`ADDED w-a 1`, `MODIFIED w-a 2`, `DELETED w-b 1`; `V` is
  `data["v"]`, or `-`). Nothing else on stdout. Exit 0 after the `N`th line.
- When the connection drops, reconnect and carry on from where it was: no gap, no repeat,
  no relist. Keep retrying until interrupted.
- A resourceVersion too old to serve (410): nothing on stdout, exit **3**.

## Done when

`./verify.sh` prints PASS. It builds `work/` offline on a temporary copy (gofmt and
`go vet` clean), then:

1. runs 8 copies of `bump` at once, 5 calls each, and wants exactly 40, plus a clean failure
   for a missing ConfigMap;
2. applies a ConfigMap as `team-dashboard` with `kubectl`, then runs `apply` with a
   ConfigMap and a Role, then without one of its keys, then with a key that conflicts
   (without and with `--force`), then with a Namespace; it checks data, labels and
   `managedFields` after each;
3. runs `watch` through a `kubectl proxy`, makes changes, **kills the proxy**, makes more
   changes, restarts it, and compares the output line for line; then a resume from the
   middle of the history, then `--since 1`.

## Rules

- No AI assistance. `go doc k8s.io/client-go/dynamic`, `go doc
  k8s.io/client-go/restmapper`, `go doc k8s.io/client-go/util/retry`, `kubectl explain`,
  `kubectl ... -v=8` and the tutorial are your references.
- Prove each bug first: before writing `bump`, write the naive version (get, add, update,
  no retry) and run five copies at once; before writing `apply`, try it with a merge patch
  and look at `managedFields`. Note what you saw in `MY-NOTES.md`.
- Don't edit `verify.sh`, `main.go` or `deps.go`.

## Clean up

```bash
./teardown.sh   # deletes m13-l01; leaves work/ alone
```
