# Scripting: in what order do we bring the platform back

**Budget:** ~25m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the DR-exercise planning doc:

> When we restore a region from scratch, the runbook deploys services one at a time in an
> order someone typed by hand in 2023, and it's wrong. We have the dependency list. I want
> the deploy plan as **waves**: everything in a wave can go out in parallel, and a service
> only goes out once everything it needs is already up. If the list has a loop, the plan
> has to say so instead of deploying half the platform and hanging.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.py` (Python 3, standard library only).

## Input

Run as `python3 solve.py` with the dependency list on **stdin**. No arguments.

```
<service>: <dependency> <dependency> ...
```

- Blank lines and lines starting with `#` are ignored. Everything else contains a `:`.
- The service name is the text before the first `:`, stripped of whitespace. The
  dependencies are the whitespace-separated words after it; there may be none.
- A service may appear on several lines. Its dependencies are all of them combined, and
  listing a dependency twice changes nothing.
- Names never contain whitespace or `:`.

## Rules

- **Wave 1** is every service with no dependencies. **Wave k** is every service not yet
  placed whose dependencies are **all** in waves before k. Keep going until a wave is empty.
- Within a wave, services are sorted in ascending byte order (plain string comparison).
- If any dependency names a service that is never declared (never appears before a `:`),
  the list is broken: print no waves at all.
- A service that depends on itself, is part of a cycle, or depends (directly or not) on
  something in a cycle can never be placed.

## Output and exit codes

| Situation | stdout | exit |
| --- | --- | --- |
| Every service placed | each `wave <k>: <services>`, then `services <N> waves <W>` | `0` |
| Some can't be placed | each wave that could be built, then `blocked: <every unplaced service, sorted>` | `1` |
| Undeclared dependencies | only `unknown <service> -> <dependency>` lines, sorted by service then dependency | `2` |

An input with no services prints `services 0 waves 0` and exits 0. Nothing else on stdout.

## Worked example

Input (`sample/deps.txt`):

```
# service: the services it needs deployed first
postgres:
redis:
vault:
auth: postgres vault
catalog: postgres redis
cart: redis auth
checkout: cart catalog auth
gateway: auth

# frontend is declared twice; both lines count
frontend: gateway
frontend: checkout
```

Output, exit 0:

```
wave 1: postgres redis vault
wave 2: auth catalog
wave 3: cart gateway
wave 4: checkout
wave 5: frontend
services 9 waves 5
```

## Setup

```bash
./setup.sh      # writes sample/deps.txt
python3 solve.py < sample/deps.txt; echo "exit=$?"
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden cases (empty input, messy whitespace, cycles and
self-loops, undeclared dependencies, a 3,000-deep chain and a 30k-service graph with a
10-second limit) and compares stdout **and the exit code** exactly. Each case's input and
your output are left in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud what the running time of your
approach is, and why rescanning every unplaced service on every wave is too slow on a long
chain.

## How to work

- **No AI assistance.**
- Restate the problem and name your data structures before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
