# l01 challenge: the readiness review

**Type:** build to a contract (an assessment, graded from the files you produce).
**Time:** 60-90 minutes. **Needs:** Python 3 (for `verify.sh`), `jq` and a text editor.
Nothing runs on a cluster or in a cloud: this is desk work, as the first pass of a real
assessment is.

## The ticket

> **GRC-212** · Priority: high
>
> The 3PAO arrives in three weeks for Harbor's annual assessment. Before they do, we want
> our own read of where we stand on the sixteen controls the platform team owns. The
> evidence pull from 2026-11-15 is in `package/evidence/`. For each control: which
> artifacts prove it, and does the evidence actually show what our SSP says we do? Anything
> that falls short goes on the POA&M now, so the assessor finds it tracked rather than
> finds it.
>
> While you're in there, the threat model hasn't been touched since we added Argo CD and
> Binary Authorization. Redo it with STRIDE against the current components.

## Setup

```bash
./setup.sh
```

It copies three templates into `work/`. The assessment package is read-only, in
`package/`:

| File | What it is |
|---|---|
| `package/platform.md` | the system description: components, data flows, trust boundaries |
| `package/ssp-controls.yaml` | Harbor's SSP implementation statement for each of the sixteen controls |
| `package/evidence/EV-*.{json,yaml,csv}` | sixteen evidence artifacts, each tagged with its ID on its first line |

## The contract

### `work/matrix.csv`: control-to-evidence matrix

One row per control, all sixteen, header kept: `control,evidence,status,notes`.

- **evidence**: the evidence IDs that support the judgement, separated by `;`
  (for example `EV-03;EV-04`). Cite every artifact the assessor would need to see to reach
  your judgement, including the one that shows a shortfall. Don't cite artifacts that say
  nothing about the control: a matrix that lists everything for everything is useless to
  an assessor.
- **status**: `met` if the evidence shows the SSP statement is true today; `partial` or
  `gap` if not (`partial`: some of it is in place; `gap`: the core of it is not).
  Judge against the **SSP statement**, not against what you think the control should say.
- **notes**: for anything not `met`, one sentence on what exactly is missing.

### `work/poam.csv`: POA&M entries for what you found

Header kept: `control,weakness,evidence,owner,scheduled_completion,milestone`.

- One row (or more) for every control you marked `partial` or `gap`.
- `weakness` says specifically what is wrong. If the weakness is a scan finding, name it by
  its identifier.
- `owner` is a team from `platform.md`; `scheduled_completion` is a `YYYY-MM-DD` date after
  the evidence date; `milestone` is the next concrete step.

### `work/stride.csv`: the threat model

Header kept: `id,category,component,threat,mitigation,controls`.

- At least **8** threats, covering **all six** STRIDE categories, across at least **4**
  components.
- `category`: `S`, `T`, `R`, `I`, `D`, `E` or the full name.
- `component`: one of the component names in `platform.md`, exactly as written there.
- `threat`: who does what, through which path (a sentence).
- `mitigation`: what stops or detects it on this platform (a sentence).
- `controls`: one or more NIST SP 800-53 control IDs, `;`-separated (`AC-6;AU-9`).

## Done when

`./verify.sh` prints PASS. It checks every control's evidence list and status against the
expected answer (stored hashed), that every shortfall is on the POA&M, and that the STRIDE
table is complete and well formed. It can't judge the quality of your threat descriptions;
`MY-NOTES.md` is where that shows.

## Rules

- No AI assistance. NIST SP 800-53 Rev. 5 (the control catalogue), the FedRAMP documents
  linked in the lesson, and `jq` on the evidence files are what you need.
- Don't edit anything in `package/`. An assessor doesn't get to edit the evidence either.
- A FAIL names the control but not the answer. Re-read the SSP statement and the artifact;
  don't guess combinations.

## Clean up

Nothing to tear down. `rm -rf work` to start again.
