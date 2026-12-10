# Bash: the disk is full and nobody knows what's on it

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the on-call channel, 02:50:

> `/data` on the batch host is at 97%. Before I delete anything I want a list: files that
> haven't been touched in a week and are bigger than 10 MB, biggest first, with a total so I
> know whether cleaning them up is even worth it. Last time someone did this with
> `ls | awk` it choked on a filename with a space and deleted the wrong thing.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.sh` (Bash; `find`, `awk`, `sort` and coreutils are fine; no Python). **Report only.
Don't delete anything.**

## Usage

```
bash solve.sh DIR DAYS MINSIZE
```

- `DIR`: the directory to search, recursively.
- `DAYS`: a whole number `>= 0`. A file qualifies if it was last modified **more than
  `DAYS` × 24 hours ago**.
- `MINSIZE`: a whole number of bytes, optionally followed by one unit letter: `K` (1024),
  `M` (1024²) or `G` (1024³). `10M` is 10485760. A file qualifies if its size is **at least**
  `MINSIZE` bytes. Size means the file's length in bytes, what `ls -l` and `stat -c %s` show.

## Rules

- Only **regular files** count. Directories don't, and symbolic links are neither reported
  nor followed (a link to a big file is not that big file).
- Hidden files and directories are searched like any other.
- File names can contain spaces, tabs, leading dashes, `*`, `$(...)`, backslashes and
  non-ASCII characters. They never contain a newline.

## Output and exit codes

One line per qualifying file, `<size in bytes> <path relative to DIR>`, sorted by size
descending, then by path in ascending byte order (`LC_ALL=C`). Then always:

```
total <number of files> files <sum of their sizes> bytes
```

Exit `0`. If there aren't exactly three arguments, `DIR` isn't a directory, `DAYS` isn't a
whole number, or `MINSIZE` isn't a whole number with an optional `K`, `M` or `G`: print a
usage message to **stderr**, nothing to stdout, and exit `2`.

## Worked example

```
$ ./setup.sh
$ bash solve.sh sample/tree 7 10M
838860800 db/dumps/orders-2026-09-01.sql
125829120 app/logs/access log 2026-10.txt
15728640 home/dev/.cache/pip/wheel.whl
total 3 files 980418560 bytes
```

`tmp/core.12345` (1.5 GiB) is only six and a half days old, and the newest SQL dump is a
day old, so neither qualifies.

## Grading

```bash
./verify.sh
```

Builds hidden trees (awkward file names, symlinks to big files, a file exactly at the
minimum, one a day and a half old with `DAYS=1`, 4,000 files) and compares stdout **and the
exit code** exactly. Each case's arguments and your output are left in
`.verify-last/<case>/`; the trees are in `.verify-last/t-*`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud what `find -mtime +1` and
`find -size +10M` actually mean, and why piping `ls` into anything is a bad idea.

## How to work

- **No AI assistance.**
- Restate the problem before you type. Test on the sample tree before running verify.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
