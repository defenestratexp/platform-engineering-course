# Platform SDK: who actually uses the platform?

**Budget:** ~50m  ·  **Needs:** Python 3
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f06](../../../00-fundamentals/f06-data-formats/)

## The ask

From the head of engineering:

> You've shipped toolenv. Before I fund another quarter of platform work: which teams use
> it, which are on versions you've stopped supporting, and which have never touched it? I
> want it monthly, from data, not from Slack.

Write `solve.py`. It reads the audit lines p4's `toolenv` writes, collected from several
hosts.

## Input

`python3 solve.py <audit-dir> <teams.json> <as-of YYYY-MM-DD> <min-supported-version>`

- **`audit-dir`**: read every `*.jsonl` file in it (ignore other files). One JSON object per
  line, in the p4 format: `time user tool args image cwd env result exit toolenv_version`.
  - Ignore blank or whitespace-only lines.
  - A line is **malformed**, counted and skipped, if any of these hold:
    - it isn't a JSON object;
    - a field is missing or has the wrong JSON type (strings, `args` a list, `exit` an
      integer);
    - `time` isn't an ISO 8601 timestamp with a zone offset (`Z`, `+05:00`, ...);
    - `toolenv_version` isn't semver (an optional leading `v` is allowed).
  - Count malformed lines across all files and all dates.
  - Logs get shipped twice. Two lines that are the **same JSON object** (same fields, same
    values) are one event.
- **`teams.json`**: `{"teams": [...every team...], "users": {"<user>": "<team>", ...}}`. A user
  missing from `users` belongs to team `unknown`.
- **The window** is the 28 days ending on `as-of`, inclusive, by **UTC date**: `as-of - 27
  days` through `as-of`.
- **Versions** compare by semver precedence (semver.org §11): `1.10.0 > 1.9.3`,
  `1.10.0-rc.2 < 1.10.0-rc.10 < 1.10.0`, and `v1.3.0` equals `1.3.0`.

## Output

```
window <start> <end>
events <events in the window, after removing duplicates>
malformed <count>
team <team> users=<distinct users> runs=<events> blocked=<result=="blocked"> latest=<highest version, no v, or -> status=<status>
tool <tool> runs=<events> teams=<distinct teams>
adoption <adopted>/<number of teams in teams.json>
```

- One `team` line for every team in `teams.json`, plus `unknown` only if it has events in the
  window. Sorted by name.
- `status`: `none` if the team has no events in the window; `stale` if any of its events in
  the window used a version below `min-supported-version`; otherwise `adopted`.
- `tool` lines: one per tool seen in the window, by `runs` descending, then name in byte order
  (`Helm` before `aws`).
- `adoption` counts teams from `teams.json` with status `adopted` or `stale` (`unknown`
  doesn't count).

## Worked example

`./setup.sh` writes `work/sample/` (as-of `2026-11-27`, minimum `1.2.0`):

```
window 2026-10-31 2026-11-27
events 3
malformed 1
team data users=0 runs=0 blocked=0 latest=- status=none
team mobile users=0 runs=0 blocked=0 latest=- status=none
team payments users=1 runs=2 blocked=0 latest=1.2.0 status=stale
team search users=1 runs=1 blocked=1 latest=1.2.0 status=adopted
team sre users=0 runs=0 blocked=0 latest=- status=none
tool terraform runs=2 teams=2
tool kubectl runs=1 teams=1
adoption 2/5
```

## Grading

```bash
./verify.sh
```

Seven hidden data sets; stdout must match exactly. Inputs and your output are kept in
`.verify-last/<case>/`. Don't read `gen.py` before you're done.

## Read first

- CNCF Platform Engineering Maturity Model: the **Adoption** aspect (erratic, extrinsic push,
  intrinsic pull, participatory) and **Measurement**.
- dora.dev/guides/dora-metrics and the DX Core 4 article (getdx.com): what to measure besides
  usage.
- platformengineering.org, "Five key recommendations for platform teams in 2026" ("mandates
  create compliance; value creates pull") and Octopus, "The Future of Platform Engineering"
  (2026), which found mandated platforms met their goals more often. Know both sides.
- semver.org §11 (precedence).

## Rules

- **No AI assistance.** Say out loud what each number would and wouldn't tell a director.

## Done when

`verify.sh` prints PASS **and** you can answer: "mobile has never used it. What do you do?"
Start by asking why, from their setup, before you think about a mandate: talk to them, check
whether the golden path even fits their stack, offer office hours or pairing, and accept that
a thin escape hatch (they keep their own tools but feed the same audit log) may be the right
answer.

## Cleanup

```bash
./teardown.sh
```
