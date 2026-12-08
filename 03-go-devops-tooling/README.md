# 03 Go for DevOps tooling

CLIs (flags, cobra, config, output formats), files and processes, HTTP clients, calling cloud
and Kubernetes APIs, packaging and releasing tools. *(Gerardi; Doak & Justice; Polat)*

The lessons turn the Go from [module 01](../01-go-core/) into tools a platform team ships:
code that touches the filesystem safely, reads and writes the data formats infrastructure runs
on, talks to remote APIs and databases without hurting them, and behaves like a CLI people and
pipelines can rely on. Every challenge is **build to a contract**, graded black-box by
`verify.sh` against generated trees, hidden fixtures or a local fake API.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Files and filesystems: `os` vs `io/fs`, walking trees, permissions, atomic writes, `embed`](l01-files-filesystem/) | build: a log cleanup tool with age and size policies that never escapes its root | Go 1.25+, Linux |
| l02 | [Data formats: streaming JSON, YAML (go-yaml vs `sigs.k8s.io/yaml`), CSV, strict decoding](l02-data-formats/) | build: a linter and JSON converter for multi-document Kubernetes YAML | Go 1.25+ (YAML library vendored) |
| l03 | [Remote data: REST clients done right, `database/sql`, gRPC basics](l03-remote-data/) | build: an inventory sync that pages, retries safely and honours `Retry-After` | Go 1.25+ |
| l04 | [CLI tools: flags, subcommands, config precedence, exit codes, `-o json`, signals](l04-cli-tools/) | build: a kubectl-style CLI with `--dry-run` and an interruptible `drain` | Go 1.25+, Linux |
| l05 | [Automating command-line tasks: `os/exec`, SSH and safe fan-out](l05-automating-commands/) | see the lesson | see the lesson |
| l06 | [Calling cloud APIs from Go](l06-cloud-apis/) | see the lesson | see the lesson |
| l07 | [Designing tools for failure: rate limits, retries, circuit breakers, idempotency](l07-designing-for-failure/) | see the lesson | see the lesson |
| l08 | [Instrumenting Go tools with OpenTelemetry](l08-opentelemetry/) | see the lesson | see the lesson |
| l09 | [CLI performance: benchmarks, `benchstat`, pprof, allocations, buffered I/O, worker pools, tracing](l09-cli-performance/) | build: make a log aggregator 5x faster with no per-line allocations and byte-identical output | Go 1.25+, Linux, ~500 MB free disk |
| l10 | [Distributing tools: version stamping, build info, cross-compiling, build tags, reproducible releases, containers](l10-distributing-tools/) | build: a reproducible four-platform release script with checksums, plus a per-OS build bug to fix | Go 1.25+, Linux, git, `file` |

Order: l01 to l04 are best done in order (l03 and l04 reuse l01's atomic write). l09 and l10
build on l04's `run(args, ..., stdout, stderr) int` shape.

## Prerequisites

- [01 Go core](../01-go-core/), especially l06 (interfaces), l08 (errors), l11 (the standard
  library for ops) and l12 (testing).
- Contexts and goroutines from module 02 help in l03 and l04; the tutorials explain what they
  use.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

Timed scripting exercises in the style of a live coding screen. `gen.py` builds hidden test inputs, `verify.sh` compares the sha256 of your program's output (never the output itself). Write `solve.py`, or `solve.sh` (which wins when it exists and can just `exec` a Go binary you built). A stub `solve.*` makes `verify.sh` exit 2 until you replace it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [s1](drills/s1-log-5xx-top-clients/) `s1-log-5xx-top-clients` | Scripting: which clients are eating the 5xx budget | ~20m | Python 3 |
| [s2](drills/s2-pod-health-report/) `s2-pod-health-report` | Scripting: which pods are sick, cluster-wide | ~20m | Python 3 |
| [s3](drills/s3-cert-expiry-inventory/) `s3-cert-expiry-inventory` | Scripting: what expires before the change freeze | ~25m | Python 3 |
| [s4](drills/s4-inventory-drift/) `s4-inventory-drift` | Scripting: what's running that nobody asked for | ~30m | Python 3 |
| [s5](drills/s5-retry-decorators/) `s5-retry-decorators` | Scripting: decorators for the deploy tooling | ~35m | Python 3 |
| [s6](drills/s6-error-burst-alerts/) `s6-error-burst-alerts` | Scripting: page on error bursts, not on every error | ~30m | Python 3 |
| [s7](drills/s7-latency-percentiles/) `s7-latency-percentiles` | Scripting: which endpoint is actually slow | ~20m | Python 3 |
| [s8](drills/s8-rate-limiter/) `s8-rate-limiter` | Scripting: one noisy client takes the gateway down | ~20m | Python 3 |
| [s9](drills/s9-config-diff/) `s9-config-diff` | Scripting: what actually changed in the config | ~25m | Python 3 |
| [s10](drills/s10-deploy-waves/) `s10-deploy-waves` | Scripting: in what order do we bring the platform back | ~25m | Python 3 |
| [s11](drills/s11-fs-usage-check/) `s11-fs-usage-check` | Bash: the disk check that pages at 3 a.m. for nothing | ~20m | Python 3 |
| [s12](drills/s12-old-big-files/) `s12-old-big-files` | Bash: the disk is full and nobody knows what's on it | ~20m | Python 3 |
| [s13](drills/s13-backup-retention/) `s13-backup-retention` | Bash: the backup volume fills up every Sunday | ~25m | Python 3 |
