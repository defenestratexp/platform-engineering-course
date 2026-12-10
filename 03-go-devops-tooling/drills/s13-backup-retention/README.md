# Bash: the backup volume fills up every Sunday

**Budget:** ~25m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the DBA channel, Monday 08:15:

> The nightly dump job writes one file per database per night and nothing ever cleans up,
> so the volume fills every week and someone deletes by hand. I want a retention script for
> cron: keep the newest N dumps of **each** database, delete the rest, and give me a dry-run
> flag so I can see what it would do first. Careful: `orders` and `orders-eu` are different
> databases, and after last month's restore every file has the same mtime, so the date in
> the file name is the only thing you can trust.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.sh` (Bash; `find`, `awk`, `sort` and coreutils are fine; no Python).

## Usage

```
bash solve.sh [-n] [-k KEEP] DIR
```

- `-n`: dry run. Report what would be deleted; delete nothing.
- `-k KEEP`: how many backups to keep per database, a whole number `>= 1`. Default `7`.
- `DIR`: the backup directory. Only files directly in it count; don't recurse.
- Options come before `DIR`, in any order.

## Rules

- A **backup** is a regular file (not a directory, not a symlink) directly in `DIR` whose
  whole name matches `<db>-<YYYYMMDD>-<HHMMSS>.sql.gz`: eight digits, a dash, six digits, then
  exactly `.sql.gz` (lower case). `<db>` is **everything before** that last
  `-<8 digits>-<6 digits>.sql.gz`, at least one character, and may itself contain dashes,
  spaces, digits, or start with `-` or `.`.
- Everything else in `DIR` is not a backup and is **never touched**: `orders-latest.sql.gz`,
  `*.partial`, `README.txt`, a directory with a backup-like name, and so on.
- Age comes **only** from the timestamp in the name; ignore file mtimes. A later
  `YYYYMMDD-HHMMSS` is newer.
- For each database, keep its `KEEP` newest backups and delete the rest. A database with
  `KEEP` or fewer backups loses nothing.

## Output and exit codes

One line per backup removed (or, with `-n`, that would be removed), sorted by file name in
ascending byte order (`LC_ALL=C`), then always a summary:

```
delete <file name>              (or, with -n:  would delete <file name>)
kept <number of backups kept> deleted <number deleted, or that would be>
```

Exit `0`. On bad usage (unknown option, `-k` missing its value or not a whole number
`>= 1`, no `DIR` or more than one, `DIR` not a directory): print a usage message to
**stderr**, nothing to stdout, delete nothing, exit `2`.

## Worked example

A directory holding `orders-20261122-020000.sql.gz`, `orders-20261123-020000.sql.gz`,
`orders-20261124-020000.sql.gz`, `orders-eu-20261123-020000.sql.gz`,
`orders-eu-20261124-020000.sql.gz` and `orders-latest.sql.gz`:

```
$ bash solve.sh -n -k 1 backups
would delete orders-20261122-020000.sql.gz
would delete orders-20261123-020000.sql.gz
would delete orders-eu-20261123-020000.sql.gz
kept 2 deleted 3
```

`orders-latest.sql.gz` isn't a backup by the rule above, so it's neither kept nor deleted.

## Setup

```bash
./setup.sh      # builds sample/backups; re-run it to restore what you delete
bash solve.sh -n sample/backups
```

## Grading

```bash
./verify.sh
```

Builds a fresh hidden directory per case, runs your script, then compares stdout, the exit
code **and what is left in the directory** exactly. A dry run that deletes anything fails.
Cases include names with spaces and leading dashes, hidden files, look-alike names, a
directory and a symlink named like backups, and every kind of bad usage. Each case's
arguments and your output are left in `.verify-last/<case>/`; the directories are in
`.verify-last/d-*`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud why `rm $f` without quotes or `--`
is dangerous here, and how you'd make this safe to run from two cron hosts at once.

## How to work

- **No AI assistance.**
- Restate the problem before you type. Get the dry run right before you let it delete.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
