# l01 challenge: `sweep`, a log cleanup tool that can't escape its directory

**Type:** build to a contract. **Time:** 60-90 minutes.

Nodes keep filling up with rotated application logs. The old cleanup script ran
`find /var/log/apps -mtime +3 -delete` from cron, until someone created a symlink in that
directory pointing at a shared volume, and a size-based "fix" added later deleted the newest
logs instead of the oldest. Write the replacement in Go, to the contract below.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o sweep . && ./sweep -max-age 72h -dry-run /var/log
```

`work/` is a module, `example.com/sweep`, with a stub `main.go` at its root. Standard library
only. Tests of your own are encouraged (`t.TempDir`, `os.Chtimes`, `os.Symlink`); verify runs
them with `-race`.

## Contract

### Usage

```
sweep [-max-age DURATION] [-max-total BYTES] [-pattern GLOB] [-dry-run] [-state FILE] ROOT
```

| Flag | Meaning | Default |
|---|---|---|
| `-max-age` | `time.ParseDuration` string. `0` disables the age policy. | `0` |
| `-max-total` | integer number of bytes. `0` disables the size policy. | `0` |
| `-pattern` | glob matched against each file's **base name** with `path/filepath.Match` | `*.log*` |
| `-dry-run` | report what would be deleted; change nothing on disk | off |
| `-state` | path of a JSON state file to update after a run (see below) | none |

Flags come before `ROOT`. Exactly one `ROOT` argument, which must be an existing directory.

### Candidates

Walk `ROOT` recursively. A **candidate** is a **regular file** under `ROOT` whose base name
matches `-pattern`. Symlinks (to files or to directories) are never candidates, never
followed, never deleted, and never counted. Nothing outside `ROOT` may be read for age or
size, or removed. Directories are never removed. If a subdirectory can't be read, print a
warning to stderr, skip it, carry on, and finish with exit code `1`.

### Policies

1. **Age.** If `-max-age` is set, every candidate whose modification time is more than
   `-max-age` before now is deleted, with reason `age`.
2. **Size.** If `-max-total` is set, take the candidates that were **not** deleted by the age
   policy. While their total size is greater than `-max-total`, delete the **oldest** one
   (smallest modification time; ties broken by relative path, ascending), with reason `size`.

At least one policy must be set.

### Output

One JSON object per deleted file on **stdout**, one per line, in deletion order: all `age`
deletions first (ordered by relative path, ascending), then `size` deletions in the order the
size policy chose them.

```json
{"path":"api/app.log.3","reason":"age","bytes":52311}
{"path":"web/access.log.1","reason":"size","bytes":1048576}
```

`path` is relative to `ROOT`, with `/` separators. `bytes` is the file's size. With `-dry-run`
the lines are identical, but nothing is deleted and no state file is written. Nothing else
goes to stdout; anything for humans goes to stderr.

### State file

When `-state FILE` is given and this is not a dry run, then after the policies have run,
`FILE` holds:

```json
{"runs":3,"last_run":"2026-01-02T03:04:05Z","deleted_files":2,"deleted_bytes":1100887}
```

- `runs` is the previous file's `runs` plus one (a missing file counts as `0`).
- `last_run` is the run's time in UTC, RFC 3339.
- `deleted_files` and `deleted_bytes` are totals for **this** run.
- The file is replaced **atomically** (a reader never sees a partial file), has mode `0600`,
  and no temporary files are left next to it.
- If the existing state file isn't valid JSON, exit `2` before deleting anything, and leave
  that file untouched.

### Exit codes

`0` success; `1` the run finished but something failed (an unreadable directory, a file that
couldn't be removed); `2` usage problem: bad flags, no policy set, `ROOT` missing or not a
directory, wrong number of arguments, a bad `-pattern`, or an unreadable state file.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 20 seconds)
```

`verify.sh` builds `sweep` and runs it against generated trees: files of many ages and sizes,
files that don't match the pattern, symlinks to files and directories outside the root with
very old timestamps, an unreadable directory, and state files that are missing, valid and
corrupt. It checks every output line, what is left on disk inside and outside the root,
exit codes, and how the state file was replaced.

## Rules

- No AI assistance. `go doc path/filepath.WalkDir`, `go doc io/fs.DirEntry`,
  `go doc os.CreateTemp`, `go doc os.Rename` and the tutorial are your references.
- Before running `verify.sh`, build a tree with a symlink to a directory outside it and
  run your tool on it in `-dry-run`. Write what you checked in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
