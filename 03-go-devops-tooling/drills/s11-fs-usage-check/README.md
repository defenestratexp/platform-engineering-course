# Bash: the disk check that pages at 3 a.m. for nothing

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the on-call retro, 11:05:

> The old disk check is a one-liner someone pasted into cron. It ignores inodes, falls over
> on the mount with a space in its name, and always exits 0, so the monitoring system can't
> tell OK from on fire. Rewrite it as a proper check script: thresholds as flags, inode mode,
> Nagios exit codes. Bash, `set -euo pipefail`, no Python on those hosts.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.sh` (Bash; `awk`, `sed`, `grep` and coreutils are fine; no Python).

## Usage

```
bash solve.sh [-w WARN] [-c CRIT] [-i] [FILE]
```

- `-w WARN`: warning threshold in percent, default `80`.
- `-c CRIT`: critical threshold in percent, default `90`.
- `-i`: the input is inode usage (`df -Pi`) instead of space (`df -P`). It only changes the
  word in the summary line; the columns are the same.
- `FILE`: read the `df` output from this file. With no `FILE`, or `FILE` is `-`, read stdin.
- Options come before `FILE`, in any order, and may repeat (the last one wins).

**Bad arguments**: an unknown option, an option missing its value, a threshold that isn't a
whole number from `0` to `100`, `WARN` greater than `CRIT`, or more than one `FILE`.
(`WARN` equal to `CRIT` is fine.)

## Input

`df -P` (or `df -Pi`) output: one header line, which you skip, then one line per filesystem:

```
Filesystem     1024-blocks      Used Available Capacity Mounted on
/dev/sdb1          1000000    910000     90000      91% /var/lib/docker
/dev/sdc1          1000000    840000    160000      84% /mnt/My Passport
```

- The use percentage is the **fifth** whitespace-separated field, written `<digits>%`. Use it
  as given; don't recompute it.
- The mount point is **everything after the fifth field**, with leading and trailing
  whitespace removed. It can contain spaces.
- Skip any line with fewer than six fields, or whose fifth field isn't `<digits>%` (a
  filesystem with no inode counts shows `-`, for example).

A filesystem is **CRITICAL** if its use is `>= CRIT`, otherwise **WARNING** if `>= WARN`,
otherwise OK.

## Output and exit codes

First line: `<STATE> - <c> critical, <w> warning, <o> ok (space)` (`(inodes)` with `-i`),
where `<STATE>` is the worst state found. Then one line per problem filesystem, every
critical one first and then every warning one, each group in input order:

```
  CRITICAL <pct>% <mount point>
  WARNING <pct>% <mount point>
```

(two leading spaces). Exit codes follow the Nagios plugin convention:

| Exit | When | stdout |
| --- | --- | --- |
| `0` | everything OK | the summary line only |
| `1` | at least one WARNING, no CRITICAL | as above |
| `2` | at least one CRITICAL | as above |
| `3` | bad arguments | exactly `UNKNOWN - bad arguments` |
| `3` | `FILE` doesn't exist or can't be read | exactly `UNKNOWN - cannot read <FILE>` |
| `3` | no filesystem lines left after skipping | exactly `UNKNOWN - no filesystems` |

Anything you print to stderr is ignored. Nothing else on stdout.

## Worked example

```
$ bash solve.sh < sample/df.txt; echo "exit=$?"
CRITICAL - 1 critical, 1 warning, 4 ok (space)
  CRITICAL 91% /var/lib/docker
  WARNING 84% /mnt/My Passport
exit=2
```

## Setup

```bash
./setup.sh      # writes sample/df.txt and sample/df-inodes.txt
bash solve.sh < sample/df.txt; echo "exit=$?"
df -P | bash solve.sh; echo "exit=$?"          # the real thing
```

## Grading

```bash
./verify.sh
```

Runs your script against hidden cases (exact-threshold boundaries, `-` percentages, mounts
with spaces, every kind of bad argument, a missing file, 3,000 filesystems) and compares
stdout **and the exit code** exactly. Each case's arguments, input and your output are left
in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud what each of `-e`, `-u` and
`-o pipefail` protects against, and one case where `set -e` does *not* stop the script.

## Rules

- **No AI assistance.**
- Restate the problem before you type. Write the happy path first, then the argument errors.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
