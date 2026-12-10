# l01 challenge: the backup that said it worked

**Type:** break/fix to a contract. **Time:** 60-90 minutes. **Needs:** Python 3.12+,
standard library only.

## The ticket

> **OPS-2291** · Priority: high
>
> Tuesday's restore drill failed: `orders.dump` on the backup host was 0 bytes. The cron
> job's log for Monday night says `ok orders` and the summary has `"failed": []`. The job
> has exited 0 every night for a year.
>
> While looking at it we also found: the database password is visible in `ps` while a dump
> runs; one night the job never finished and the next night's run didn't start; a database
> someone named `customer accounts` has never been backed up; and when the job runs from
> cron the dumps land in the backup user's home directory instead of the configured
> `backups/` directory.
>
> Make `dbbackup.py` trustworthy. The contract below is what the restore runbook assumes.

## Setup

```bash
./setup.sh        # copies starter/ to work/. Work only in work/.
cd work
PATH=$PWD/bin:$PATH DBBACKUP_PASSWORD=s3cret python3 dbbackup.py
```

`work/bin/dumpdb` is a stand-in for the real dump tool so you can try the script.
`DUMPDB_FAIL=orders` makes it fail for `orders`, `DUMPDB_SLOW=billing` makes it hang. Read
its docstring.

## The contract

**Configuration.** The config file is `$DBBACKUP_CONFIG` if that is set, otherwise
`dbbackup.toml` in the current directory. It is TOML:

| Key | Meaning |
|---|---|
| `output_dir` | string; where dumps go. Created if missing. A relative path is relative to the **config file's directory**. Default `"backups"`. |
| `timeout_seconds` | positive number; the most one dump may take. Default `300`. |
| `dump_command` | string; the program to run, looked up on `PATH`. Default `"dumpdb"`. |
| `databases` | required: a list of database names (strings). |

A database name must be non-empty, must not contain `/` and must not start with `.`. Any
other character, including spaces, quotes and `;`, is a legal name.

The password comes from the environment variable `DBBACKUP_PASSWORD`, which must be set and
non-empty.

**Dumping.** For each database, in the order listed, run the dump command with exactly two
arguments, `--format=custom` and the database name, and with the password in the
command's environment as `DUMPDB_PASSWORD` (and nowhere on its command line). A dump
**succeeds** when the command exits `0` within `timeout_seconds`. Then:

- on success, `OUTPUT_DIR/NAME.dump` holds exactly what the command wrote to stdout;
- on failure (non-zero exit, killed, or timed out) the previous `NAME.dump` is left exactly
  as it was, or doesn't exist if there was none. A command that times out is stopped, not
  left running. The run carries on with the next database.
- no temporary or partial files are left in `output_dir` either way.

**Output.** stdout gets exactly one line: a JSON object
`{"ok": [names...], "failed": [names...]}`, each list in config order. Logs go to
**stderr** with the level set by `DBBACKUP_LOG_LEVEL` (default `INFO`): at `INFO` there is
at least one line naming each database, and a failure's log line names the database and
includes the last line the dump command wrote to stderr (or says it timed out). At
`WARNING`, a run where every dump succeeds writes nothing to stderr. The password never
appears in any output.

**Exit codes.**

| Code | When |
|---|---|
| `0` | every database was dumped |
| `1` | at least one dump failed (the others were still attempted) |
| `2` | configuration error: the config file is missing or not valid TOML, a key has the wrong type or value, a database name is illegal, the dump command is not on `PATH`, or `DBBACKUP_PASSWORD` is unset. Nothing is dumped and nothing is written to stdout; stderr says what's wrong. |

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (a few seconds)
```

`verify.sh` runs your script against its own fake dump command on temporary directories:
awkward names, a run from a different working directory, a failing dump and a hanging one
over existing good dumps, log levels, and every configuration error in the table.

## Rules

- No AI assistance. `python3 -m pydoc subprocess.run`, `pydoc tempfile`, `pydoc tomllib`,
  the [l01 tutorial](../README.md) and the Python docs are your references.
- Standard library only.
- Before you change anything, reproduce the empty `orders.dump`: run the starter with
  `DUMPDB_FAIL=orders` over a good dump. Write down in `MY-NOTES.md` exactly why the file
  ends up empty.
- Don't edit `verify.sh` or `starter/`.
