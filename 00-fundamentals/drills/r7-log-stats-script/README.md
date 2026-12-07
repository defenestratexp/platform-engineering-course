# Git: a weekly churn report, in Python

**Budget:** ~35m  ·  **Needs:** git, Python 3
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f03](../../f03-git/)  ·  **Index:** [drills](../README.md)

## The ask

From the platform lead:

> Same question every week: who's committing, and which files churn. I want a script we
> can point at any repo, including the monorepo with a few million commits. Standard
> library only. Don't load the whole history into memory.

Write it in `solve.py` (Python 3, standard library only). It must call `git` and **stream**
its output (read it as it arrives, don't collect it into one string first).

## Input

`python3 solve.py <repo>`: a path to a git repository. Analyse every commit reachable from
`HEAD`.

- A **merge** is a commit with more than one parent. Merges are counted on their own and
  contribute nothing else (no author count, no file lines).
- An **author** is the author name after the repo's `.mailmap` is applied (if it has one).
- File lines come from git's own per-file added/deleted line counts. **Binary files are
  skipped.** A rename counts as deleting the old path and adding the new one: never
  print a `{old => new}` path.
- Names, subjects and paths can contain spaces, commas, `|`, tabs, `%` and non-ASCII
  characters. Print names and paths exactly as stored (UTF-8), never escaped or quoted.

## Output

```
commits <non-merge commits>
merges <merge commits>
authors <distinct authors among non-merge commits>
author <count> <name>                    one line per author
file <churn> <added> <deleted> <path>    the top 10 files, at most
```

- `author` lines: by count descending, then name in ascending byte order (`Al` before `al`).
- `file` lines: `churn = added + deleted`; by churn descending, then path in ascending byte
  order. Fewer than 10 files: print them all.

Nothing else on stdout. Exit 0.

## Worked example

A repo with three commits: Dana adds `a.py` (10 lines), Sam changes 2 lines of `a.py`
(2 added, 2 deleted) and adds a 1-line `b.md`, then Dana merges a branch.

```
commits 2
merges 1
authors 2
author 1 Dana Kim
author 1 Sam Ortiz
file 14 12 2 a.py
file 1 1 0 b.md
```

(The branch's own commits would be counted too; they're left out here to keep it short.)

## Setup

```bash
./setup.sh                    # builds a practice repo in work/sample
python3 solve.py work/sample
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden repos (one commit, delimiter-hostile names, non-ASCII
paths, a `.mailmap`, ties, many merges, and 20,000 commits with a 10-second limit) and
compares the output exactly. Each case's args and your output are kept in
`.verify-last/<case>/`.

## Rules

- **No AI assistance.**
- Restate the problem and name the git command and its flags before you type.

## Done when

`verify.sh` prints PASS **and** you can say why each flag in your git command is there.

## Cleanup

```bash
./teardown.sh
```
