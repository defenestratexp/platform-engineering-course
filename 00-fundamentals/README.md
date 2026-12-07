# 00 Fundamentals ★

The floor everything else in the course stands on. Ten short lessons, each a tutorial plus a
small graded challenge, covering the mechanisms that later modules use without stopping to
explain: processes and signals, networking and TLS, Git, containers, the Go toolchain, data
formats, the Kubernetes and Terraform mental models, cloud identity, and the troubleshooting
method.

Do this module first, even the parts that feel familiar. The lessons explain *how things
work*, not just which command to type, and the challenges are written so that habits from
years of "it usually works" get caught: a trap that doesn't exit, a certificate chain that
only browsers forgive, a container that ignores `SIGTERM`.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| f01 | [Shell and Linux essentials: processes, signals, exit codes, permissions, pipes](f01-shell-linux/) | build: a log-summary script with a strict output, exit-code and signal contract | Bash, coreutils, awk |
| f02 | [Networking essentials: IP and CIDR, ports, DNS, TCP, HTTP, TLS](f02-networking/) | break/fix: a TLS endpoint clients can't reach | Docker, curl, openssl |
| f03 | [Git for daily work: branches, rebase, bisect, recovering mistakes](f03-git/) | break/fix: bisect a regression, recover a deleted branch, fix without rewriting history | Git |
| f04 | [Containers: images, layers, namespaces, cgroups, what "running" means](f04-containers/) | build: a multi-stage, non-root, small Dockerfile that stops cleanly | Docker |
| f05 | [Go toolchain: modules, build, test, fmt, vet, reading `go doc`](f05-go-toolchain/) | build: a span parser that passes visible and extra tests | Go 1.25+ |
| f06 | [Data formats: YAML, JSON, jq and yq](f06-data-formats/) | see the lesson | |
| f07 | [Kubernetes mental model and `kubectl apply` end to end](f07-kubernetes-mental-model/) | see the lesson | |
| f08 | [Terraform mental model: state, plan, apply, secrets](f08-terraform-mental-model/) | see the lesson | |
| f09 | [Cloud identity: AWS and GCP side by side, workload identity](f09-cloud-identity/) | see the lesson | |
| f10 | [The troubleshooting method](f10-troubleshooting-method/) | see the lesson | |

Order: f01-f05 can be done in any order, but f04 is easier after f01 (signals, PID 1) and
f02 (ports). f07 assumes f04; f10 assumes all of them.

## Prerequisites

- A Linux machine (or a Linux VM) with Bash 5, coreutils, `awk`, `curl`, `openssl`, `dig`,
  `ss` and `lsof`. macOS works for most tutorials, but the challenges are tested on Linux.
- Docker 24+ with the Compose plugin (f02, f04).
- Go 1.25 or newer (f05).
- See the [repository README](../README.md#what-you-need) for the later lessons' tools.

## How to use this module

1. **Read the tutorial** (`fNN-*/README.md`) with a terminal open. Run every "Try it" step
   and say what you expect *before* you press Enter. When the output surprises you, stop and
   work out why; that's where the learning is.
2. **Answer "Check yourself"** without looking, then open the answers.
3. **Do the challenge** in `fNN-*/challenge/`:

   ```bash
   cd f02-networking/challenge
   cat README.md     # the contract or the ticket
   ./setup.sh        # when there is one
   #  ... work it; keep MY-NOTES.md as you go ...
   ./verify.sh       # 0 = PASS, 1 = FAIL, 2 = not runnable (environment problem, not you)
   ./teardown.sh     # when there is one
   ```

   Your own files go in `challenge/work/`, which is git-ignored, so the repository never
   contains a solution.
4. **Fill in `MY-NOTES.md`**: what you expected, what you saw, what fixed it, what you'd
   check first next time. `verify.sh` grades the result; the notes are where the
   understanding is kept.

Each tutorial takes 20 to 45 minutes, and each challenge 30 to 90.
