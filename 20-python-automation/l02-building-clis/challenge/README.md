# l02 challenge: finish `featctl`

**Type:** fix and finish to a contract. **Time:** 90-120 minutes. **Needs:** Python 3.12+,
standard library only (`argparse`).

The product teams keep their feature flags in a JSON file that the apps reload. People edit it
by hand and last month a typo turned `new-checkout` on for 100% of users. Someone started a
CLI, `featctl`, and moved teams with it half done: `list` and `get` mostly work, `set`
rewrites things it shouldn't, and `ramp` can't be stopped safely. The release pipeline wants
to call it too, so it has to behave for scripts as well as people.

## Setup

```bash
./setup.sh        # copies starter/ to work/. Work only in work/.
cd work
python3 featctl.py --file flags.example.json list
```

## The contract

### The flags file

```json
{"flags": [
  {"name": "new-checkout", "enabled": true, "rollout": 25, "owner": "payments", "ticket": "PAY-88"}
]}
```

Names are unique. `rollout` is a percentage, `0`-`100`. A flag may carry other keys (like
`ticket`): `featctl` keeps them, and everything else in the file, when it writes.

### Commands

```
featctl list [--owner TEAM]
featctl get NAME
featctl set NAME [--enabled | --disabled] [--rollout N] [--dry-run]
featctl ramp NAME --to N [--step S] [--interval SECONDS]
```

**Global options** `--file PATH` and `-o FORMAT`/`--output FORMAT` (`table` or `json`) are
accepted **before or after** the subcommand (`featctl -o json list` and
`featctl list -o json` are the same). `--file` comes from the option, else `$FEATCTL_FILE`,
else `flags.json` in the current directory. The output format comes from the option, else
`$FEATCTL_OUTPUT`, else `table`. An empty environment variable counts as unset.

### Output

**`list`**: flags sorted by name; `--owner` keeps only that team's flags.

- table: a header line `NAME ENABLED ROLLOUT OWNER`, then one line per flag, columns separated
  by whitespace, `enabled` as `true`/`false`.
- json: `{"flags": [...]}`, each flag an object with exactly `name`, `enabled`, `rollout` and
  `owner`.

**`get NAME`**: table is the header plus one line; json is the single flag object (same four
keys).

**`set NAME`** changes `enabled` and/or `rollout` (at least one of `--enabled`, `--disabled`,
`--rollout` must be given; `--enabled` and `--disabled` together is a usage error). It is
**idempotent**: if the flag already has those values, nothing is written (the file is not
touched at all) and the command still succeeds. With `--dry-run`, nothing is written either.
A real change replaces the file **atomically** (no partial file, no temp files left).

- table: one line, `flag/NAME updated` or `flag/NAME unchanged`, followed by a space and
  `(dry run)` for `--dry-run`. With `--dry-run`, "updated" means "would be updated".
- json: `{"flag": {...the four keys, as they are (or would be) after the command...},
  "changed": true|false, "dry_run": true|false}`.

**`ramp NAME --to N`** moves the flag's `rollout` towards `N` in steps of `--step` (default
`10`, `1`-`100`): repeatedly wait `--interval` seconds (default `1`, `>= 0`), move by one step
(the last step lands exactly on `N`; ramping down works the same way), write the file
atomically, and print `flag/NAME rollout=R` on stdout. A flag already at `N` exits `0` at once
with no output. `-o` doesn't change `ramp`'s output.

### Signals

During `ramp`, `SIGINT` or `SIGTERM` stops it **promptly** (the wait in progress is cut
short), no further step starts, the file holds the last completed step, no temp file is left,
and the exit code is `130` for `SIGINT` and `143` for `SIGTERM`.

### Streams

Data goes to stdout; errors and usage go to stderr. When the exit code isn't `0`, stdout is
empty (except the lines `ramp` printed before it was interrupted). When the reader of stdout
goes away early (`featctl list | head -n 1`), `featctl` exits without a traceback.

### Exit codes

| Code | When |
|---|---|
| `0` | success, including `set` with nothing to change |
| `1` | the named flag doesn't exist |
| `2` | usage: no or unknown subcommand, missing or extra arguments, unknown option, bad `-o` value (from the option or `$FEATCTL_OUTPUT`), `--rollout`/`--to` not an integer in `0`-`100`, bad `--step` or `--interval`, `set` with nothing to set, `--enabled` with `--disabled` |
| `3` | the flags file is missing, unreadable, not valid JSON, or has no `"flags"` list |
| `130` / `143` | `ramp` interrupted by `SIGINT` / `SIGTERM` |

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 10 seconds)
```

`verify.sh` runs `python3 work/featctl.py` black-box against generated flag files: every
command in both formats, options before and after the subcommand, the environment variables,
idempotent `set` (checking whether the file was touched), every usage and data error, a broken
pipe, and `ramp` run to completion and interrupted with `SIGINT` and `SIGTERM`, timing how
quickly it stops.

## Rules

- No AI assistance. `python3 -m pydoc argparse`, `pydoc signal`, the
  [l02 tutorial](../README.md) and the Python docs are your references.
- Standard library only. Keep it one file, `work/featctl.py`.
- Structure it so a test can call `main([...])` and get the exit code back. Writing a few
  pytest tests is encouraged ([l05](../../l05-testing-with-pytest/) covers pytest); they're not
  graded here.
- Before running `verify.sh`, start a `ramp` with `--interval 5`, press Ctrl-C, and note
  what's in the file and what the exit code was, with the starter and with your version. Write
  both in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
