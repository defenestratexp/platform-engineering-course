# l03 challenge: the compliance report that missed 20 instances

**Type:** break/fix to a contract. **Time:** 90-120 minutes. **Needs:** Python 3.12+,
network access the first time (`setup.sh` installs the pinned `httpx` and `PyYAML` from
`requirements.txt` into `.venv/`). The fake API listens on `127.0.0.1:18320` (set
`M20_L03_PORT` before `setup.sh` to change it).

## The ticket

> **SEC-418** · Priority: high
>
> The weekly labelling-and-placement report said 27 instances last week. The console shows
> 47. On two Mondays the report job never finished and had to be killed. On the Monday the
> inventory API had a blip, the job "succeeded" with a report of zero instances and zero
> violations. The job's log contains the inventory API token in plain text (rotated since).
> And the security review flagged that the policy file is loaded with a YAML loader that can
> run code.
>
> Fix `invreport.py`. The contract below is what the auditors were promised.

## Setup

```bash
./setup.sh                          # .venv/, the fake API (background), work/
export INVENTORY_TOKEN=$(cat .run/token)
.venv/bin/python work/invreport.py --api http://127.0.0.1:18320 \
    --policy work/policy.yaml --out /tmp/report.json
./teardown.sh                       # when you're done: stops the fake API
```

The fake API is `fakeapi.py`; its docstring documents the endpoints. It injects faults by
**scenario**: `default` (what you get after `setup.sh`) has a `503` and a `429`; switch with
`curl -X POST http://127.0.0.1:18320/_admin/scenario/NAME` (`clean`, `flaky`, `slow`,
`down`, `client-error`) and see what your tool sent with
`curl -s http://127.0.0.1:18320/_admin/log | python3 -m json.tool`.

## The contract

```
invreport.py --api URL --policy FILE --out FILE [--page-size N]
```

`--page-size` is `1`-`50`, default `10`. The token comes from `$INVENTORY_TOKEN` and is sent
as `Authorization: Bearer TOKEN`. It never appears in the tool's output or logs.

**Policy.** A YAML mapping with two optional keys: `required_labels` and `allowed_zones`,
each a list of strings. An empty file or `{}` is a valid policy that requires nothing. The file
must be loaded so that no YAML tag can run code or build Python objects. A policy that isn't
valid YAML, isn't a mapping, has another key, has a value of the wrong type, or uses such a tag
is invalid.

**Fetching.** `GET /v1/instances?page_size=N`, then the same with `page_token` set to the
previous answer's `next_page_token`, until an answer has no `next_page_token` (missing or
`null`). Nothing else ends the list. For each request:

- a request that gets no complete answer within **2 seconds** has failed;
- **retryable** failures are `429`, `500`, `502`, `503`, `504`, timeouts and connection
  errors. Make **at most 5 attempts** per request. Before retry *n* (1-4) wait at least
  `0.25 × 2^(n-1)` seconds (0.25, 0.5, 1, 2; adding jitter on top is fine). After a `429`,
  wait at least its `Retry-After` seconds if that is longer;
- any other status (`400`, `401`, `403`, `404`, ...) fails at once, without a retry.

**Report.** When every page was fetched, write `--out` (atomically: no partial file, no temp
files left) as:

```json
{"total": 47, "violations": [
  {"id": "i-0007", "name": "vm-web-07", "problems": ["missing label: owner"]}
]}
```

`total` is the number of instances. `violations` lists only instances with a problem, sorted
by `id`. `problems` is, in order: `missing label: L` for each required label the instance
lacks (in the policy's order), then `zone not allowed: Z` if `allowed_zones` is given and the
instance's zone isn't in it. When the fetch fails, `--out` is not created or changed.

Logs go to stderr. What goes to stdout is up to you.

**Exit codes.**

| Code | When |
|---|---|
| `0` | the report was written |
| `1` | the API failed: a non-retryable status, or 5 failed attempts; stderr says which status |
| `2` | usage: bad arguments, or `$INVENTORY_TOKEN` unset or empty (no request is made) |
| `3` | the policy is missing or invalid (checked **before** any request is made) |

## Done when

```bash
./verify.sh       # exit 0 = PASS (about 15 seconds)
```

`verify.sh` needs the fake API running (`./setup.sh` starts it again if it stopped). For each
scenario it runs your tool and then reads the API's request log: how many times each page was
asked for, how far apart the attempts were, and whether the token was right. It also checks
the report against the data the API serves, and feeds your tool six bad policy files.

## Rules

- No AI assistance. `.venv/bin/python -m pydoc httpx.Client`, `pydoc yaml`, the
  [l03 tutorial](../README.md) and the httpx and PyYAML docs are your references.
- Use the pinned packages in `.venv/` and the standard library; no other dependencies.
- Before you fix anything, run the starter against the `clean` scenario and work out from the
  request log why the report stops at 27 instances. Write it in `MY-NOTES.md`.
- Don't edit `verify.sh`, `fakeapi.py` or `starter/`.
- Run `./teardown.sh` when you're done; `ss -tlnp | grep 18320` should print nothing.
