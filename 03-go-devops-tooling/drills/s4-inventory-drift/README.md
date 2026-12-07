# Scripting: what's running that nobody asked for

**Budget:** ~30m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the platform channel, 09:10:

> The nightly job dumps two things into one file: what the deploy repos say *should* run
> (one line per workload) and what `kubectl get pods` says *is* running (one line per pod),
> across every cluster. I need a diff I can trust: what's missing, what's running that
> nobody declared, and what's on the wrong image. Last time someone wrote this it took
> twenty minutes on the full fleet dump, so it has to be quick on 200k pods.

This is a timed coding exercise in the style of a HackerRank screen. Write it in
`solve.py` (Python 3, standard library only).

## Input

Run as `python3 solve.py` with the dump on **stdin**. No arguments.

```
[desired]
<cluster> <namespace> <deployment> <image>
...
[running]
<cluster> <namespace> <deployment> <image>
...
```

- The `[desired]` header comes first and `[running]` second, each exactly once.
- Blank lines and lines starting with `#` can appear anywhere; ignore them.
- Every other line has exactly four fields separated by whitespace.
- A **workload** is identified by its cluster, namespace *and* deployment together. The
  same deployment name in another namespace or cluster is a different workload.
- `[desired]` may list the same workload more than once (it is merged from several repos).
  The **last** line for a workload sets its desired image.
- `[running]` has one line per pod, so a workload usually appears many times, and its pods
  may be on different images mid-rollout.

## Output

Print, to stdout, in this order:

1. `missing <cluster>/<namespace>/<deployment>` for every desired workload with no
   running pods, in the order each workload **first** appears in `[desired]`.
2. `unexpected <cluster>/<namespace>/<deployment>` for every running workload that is not
   desired, in the order each **first** appears in `[running]`.
3. `drift <cluster>/<namespace>/<deployment> want=<image> have=<images>` for every
   workload in both sections whose running pods are not all on the desired image.
   `<images>` is the distinct images its pods run, sorted as strings, joined with `,`.
   Same order as the `missing` lines.
4. Always one final line: `desired <d> running <r> ok <o>`: the number of distinct desired
   workloads, distinct running workloads, and workloads in both with no drift.

Each workload appears at most once per kind of line. Nothing else on stdout. Exit 0.

## Worked example

Input:

```
[desired]
prod shop api reg/api:2.0
prod shop web reg/web:3.0
prod shop api reg/api:2.1
prod pay  api reg/api:2.1
[running]
prod shop api reg/api:2.1
prod shop api reg/api:2.0
prod shop web reg/web:3.0
prod shop cron reg/cron:1
prod shop api reg/api:2.1
```

Output:

```
missing prod/pay/api
unexpected prod/shop/cron
drift prod/shop/api want=reg/api:2.1 have=reg/api:2.0,reg/api:2.1
desired 3 running 3 ok 1
```

`prod/shop/api` is desired twice; the second line wins, so it wants `2.1`. One of its pods
is still on `2.0`, so it drifts. `prod/pay/api` is a different workload from
`prod/shop/api` and has no pods.

## Setup

```bash
./setup.sh      # writes a practice dump to sample/inventory.txt
python3 solve.py < sample/inventory.txt
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden cases (empty sections, duplicates, a fleet-sized dump with
a 10-second limit) and compares the output exactly. Each case's input and your output are
left in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`: which data structure you used for each job and why. Be ready
to say it out loud.

## Rules

- **No AI assistance.**
- Talk through your approach before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
