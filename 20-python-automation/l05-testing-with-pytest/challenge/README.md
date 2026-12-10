# l05 challenge: tests that would have caught it

**Type:** write tests to a contract, then fix the code. **Time:** 2-3 hours. **Needs:**
Python 3.12+, network access the first time (`setup.sh` installs the pinned `pytest` and
`pytest-cov` from `requirements.txt` into `.venv/`).

## The ticket

> **DBA-1207** · Priority: high
>
> `retention.py` prunes the nightly database dumps in our backup bucket. Last week it deleted
> the only weekly backups of `billing` for two weeks running, then it deleted dumps from a
> *different* path in the bucket, and when `gcloud` failed the CronJob still went green. A
> dump stamped a few hours in the future (a replica with a skewed clock) was deleted the
> moment it landed. It has two tests.
>
> Before anyone touches the code again: write the tests that would have caught all of this,
> and anything like it. Then fix it.

## Setup

```bash
./setup.sh        # .venv/ with pytest, and work/ from starter/
cd work
../.venv/bin/python -m pytest -v
```

`work/` holds `retention.py`, a `tests/` directory with two tests, and a `pyproject.toml`
whose `[tool.pytest.ini_options]` lets the tests `import retention`.

## The contract

Your tests may use **only** this public API: `parse_name`, `plan`, `Policy`, `Backup` (its
fields `url`, `db`, `taken`) and `main`. Everything else in `retention.py` is an internal
detail that a correct implementation may name differently.

**`parse_name(url) -> Backup | None`.** The object's base name (after the last `/`) must be
exactly `DB-YYYYMMDDTHHMMSSZ.dump`, where `DB` is lower-case letters, digits and hyphens,
starting with a letter or digit, and the timestamp is a real UTC date and time. Then it returns
`Backup(url=url, db=DB, taken=<timezone-aware datetime in UTC>)`. Anything else (another
suffix, text after `.dump`, no `Z`, upper case, an impossible date) returns `None`.

**`plan(backups, now, policy) -> (keep, delete)`.** `policy` is `Policy(daily, weekly,
monthly)`, each `>= 0` (a negative value raises `ValueError`). The policy applies to each
database separately. For each database:

1. its newest backup is always kept;
2. every backup dated after `now` is kept;
3. of the backups at or before `now`: the newest backup of each of the `daily` most recent
   UTC calendar days **that have a backup** is kept; likewise for the `weekly` most recent
   **ISO weeks** (Monday to Sunday) and the `monthly` most recent calendar months;
4. a backup kept by any rule is kept; every other backup is deleted.

`keep` and `delete` together are exactly the input; each is sorted newest first.

**`main(argv) -> int`**, the command line:

```
retention.py --bucket B [--prefix P] [--keep-daily N] [--keep-weekly N] [--keep-monthly N]
             [--dry-run] [--now ISO8601]
```

Defaults: no prefix, 7 daily, 4 weekly, 6 monthly, `--now` is the current time (it must
include a timezone, e.g. `2026-12-10T03:00:00Z`). Negative counts are usage errors
(`SystemExit` with code `2`, from `argparse`).

1. It lists the bucket by running `gcloud storage ls gs://B/P` (exactly those three arguments
   after `gcloud`). Each output line is an object URL; lines `parse_name` rejects are ignored.
2. It plans with the policy. Unless `--dry-run`, it deletes the `delete` list by running
   `gcloud storage rm URL...` with **the URLs exactly as listed** (one or more calls; nothing
   else is deleted). With `--dry-run`, `gcloud storage rm` is never run.
3. It prints one JSON object on stdout:
   `{"kept": [URL...], "deleted": [URL...], "dry_run": true|false}`, lists newest first,
   `deleted` meaning "would be deleted" on a dry run.
4. If `$RETENTION_WEBHOOK_URL` is set, it then POSTs
   `{"bucket": B, "kept": <count>, "deleted": <count>, "dry_run": ...}` to it with
   `Content-Type: application/json`. A webhook that fails or can't be reached is logged and
   ignored: the exit code is still `0`.
5. Exit codes: `0` success; `1` if `gcloud` fails (non-zero exit, timeout, not installed), and
   then nothing is printed on stdout; `2` usage.

## What your tests must do

- **Pass** on your fixed `retention.py`, and on any correct implementation of the contract.
- **Catch bugs.** `verify.sh` makes 20 copies of a correct `retention.py`, each with one small,
  plausible bug that breaks one rule above. Your tests must fail on every one. When one
  survives, `verify.sh` names the rule it broke.
- Cover at least **85%** of the lines of your `retention.py`.
- Never run the real `gcloud` or reach the network: `verify.sh` puts a decoy `gcloud` first on
  `PATH` that fails loudly if your tests call it. Fake it at the boundary: a stub executable on
  a monkeypatched `PATH`, or a patched `subprocess.run`. For the webhook, a local HTTP server
  in a fixture, or a patched `urllib.request.urlopen`.
- Use pytest and the standard library only (no extra plugins).

**Then fix `retention.py`** so it meets the contract. `verify.sh` also runs its own hidden
acceptance tests against your `retention.py`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 15 seconds)
```

## Rules

- No AI assistance. `.venv/bin/python -m pytest --help`, `pytest --fixtures`, the
  [l05 tutorial](../README.md), the pytest docs and *Python Testing with pytest* are your
  references.
- **Write the tests first.** Commit (or copy aside) your test suite before you change a line of
  `retention.py`, and run it against the unfixed code: it should fail, and the failures should
  point at the bugs in the ticket. Record which test caught which bug in `MY-NOTES.md`.
- Record your first `verify.sh` result (how many mutants survived) and what you added for
  each survivor.
- Don't edit `verify.sh`, `hidden.dat` or `starter/`. Don't decode `hidden.dat`: the point is
  to find the bugs from the contract.
- A test that only exists to fail on a mutant ("if this line says `%U`...") isn't the point
  and won't work: you can't see the mutated code from a test. Test behaviour.
