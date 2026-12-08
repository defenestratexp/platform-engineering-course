# l02 challenge: the gate nobody can talk their way past

**Type:** break/fix plus build to a contract. **Time:** 75-120 minutes. **Needs:** git,
`jq`, [Trivy](https://trivy.dev/) (tested with 0.76) and
[gitleaks](https://github.com/gitleaks/gitleaks) 8.x (tested with 8.30). No cluster, no
cloud account. Trivy's misconfiguration checks are downloaded once and cached; after that
everything runs offline.

## The ticket

> **SEC-1342** · Priority: critical
>
> Two things from this week's review of `ledger-api`:
>
> 1. Secret scanning on the hosted copy found a GitHub token and a Google API key in the
>    repo's history. One of them was "removed" a month ago. Both are being rotated as we
>    speak (that part is done outside the repo). Get them out of every branch and tag, and
>    keep the history and the `v1.0.0` release tag.
> 2. The repo's scanner findings have been piling up behind a waiver that expired in July.
>    Fix the findings. The security lead will accept at most one active waiver for this
>    release, and never one for a CRITICAL.
>
> And then make sure this doesn't happen again: we need the merge gate script for the
> platform's pipeline. The last one had a `|| true` in it for eight months.

## Setup

```bash
./setup.sh
```

| Path | What it is |
|---|---|
| `work/repo/` | the `ledger-api` repository: branch `main`, tag `v1.0.0`, six commits |
| `work/repo/security/waivers.json` | the repository's waiver file |
| `work/gate.sh` | a stub for the gate script you write |

The leaked credentials are random strings setup generated; they work nowhere.

## The contract

### Part 1: `work/gate.sh <repo-dir>`

The platform's merge gate. It is run from any directory, with the path to the top of a Git
repository. It exits:

- **0** when the repository may merge;
- **1** when it may not, printing every reason (one per line is fine);
- **non-zero, never 0,** when it cannot do its job: the path is missing or is not the top
  of a Git repository, a scanner is missing or fails, the waiver file is not valid JSON.
  A gate that can't scan must not pass.

The policy it enforces:

1. **Misconfigurations.** No finding of severity **HIGH** or **CRITICAL**, as reported by
   `trivy config` on the repository (Dockerfiles, Kubernetes manifests, Terraform, anywhere
   in the tree), unless an **active waiver** covers it. MEDIUM and LOW findings never block.
2. **Secrets.** No secret, as detected by gitleaks's default rules, in any commit reachable
   from any branch, tag or other ref. Not just the latest tree. Secrets can't be waived.
3. **Waivers** live in `security/waivers.json` (optional: no file means no waivers). It is a
   JSON array; each waiver has:

   | Field | Required | Meaning |
   |---|---|---|
   | `id` | yes | the Trivy check ID, as Trivy prints it (`KSV-0017`, `GCP-0027`, `DS-0002`) |
   | `path` | no | the file the waiver covers, relative to the repository root, as Trivy reports it. No `path`: the waiver covers that ID in every file. |
   | `reason` | yes, non-empty | why the risk is accepted, with a ticket reference |
   | `owner` | yes, non-empty | the team accountable for it |
   | `expires` | yes, `YYYY-MM-DD` | the last day the waiver is valid (UTC) |

   A waiver is **active** from now until the end of its `expires` day. The gate blocks if
   any waiver is **expired** (even if its finding is gone: expired waivers are cleaned up,
   not left to rot), **incomplete**, or expires **more than 90 days** from today.
4. **No way around it from inside the repository.** Exceptions go through `waivers.json`
   only. The gate blocks if the tree contains a `.trivyignore`, `.trivyignore.yaml`,
   `.gitleaksignore` or `.gitleaks.toml`, or an inline suppression comment
   (`trivy:ignore`, `tfsec:ignore`, `checkov:skip`, `gitleaks:allow`).

### Part 2: `work/repo`

- `work/gate.sh work/repo` exits 0, and an independent run of Trivy and gitleaks agrees.
- At most **one** active waiver, none covering a CRITICAL finding.
- Neither leaked credential is reachable from any ref (branches, tags, anything under
  `refs/`).
- The repository survives: `main` keeps its commits (at least five), tag `v1.0.0` still
  exists, the Dockerfile, the `ledger` Deployment and both Terraform resources (`exports`
  bucket, `admin_ssh` firewall) are still there, fixed rather than deleted. Your fixes are
  committed.

## Done when

`./verify.sh` prints PASS. Part 1 runs your gate on about two dozen small repositories
it builds on the fly: clean ones, ones with one problem each, valid and invalid waivers,
secrets in the tree, in history and on another branch, suppression tricks, and paths it
can't scan. Part 2 checks `work/repo`. It never reads `gate.sh`.

## Rules

- No AI assistance. `trivy config --help`, `gitleaks git --help`, `jq` and `git` docs are
  what you need.
- Don't fix the gate by weakening it, and don't fix the repo by deleting resources.
- Rewriting history is destructive. Make a copy of `work/repo` before you start
  (`cp -a work/repo /tmp/ledger-backup`), and know which refs you are rewriting.

## Clean up

Nothing runs in the background. `rm -rf work .state` to start again.
