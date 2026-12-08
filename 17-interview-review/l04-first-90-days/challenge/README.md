# l04 challenge: your first 90 days on Larkspur

**Type:** build to a contract (a ramp plan, graded offline). **Time:** 2-3 hours.
**Needs:** Python 3 with PyYAML (for `verify.sh`; your own analysis can use anything,
including a few lines of script).

## The ask

From your new manager, on day one:

> Welcome. `snapshot/` is a copy of the Larkspur platform repos: Terraform, the Argo CD
> applications and their values, the alert rules, the runbooks and the last two quarters
> of incident summaries. By the end of week two I'd like your ramp plan: what depends on
> what, where the on-call gaps are, and what you'll do in your first 30, 60 and 90 days.
> Show your working; I'll check the map against the repos.

## Setup

```bash
./setup.sh      # copies starter/ramp-plan.yaml to work/ramp-plan.yaml
```

`snapshot/` is read-only. Start with `snapshot/README.md`: it states the conventions.

## Contract: `work/ramp-plan.yaml`

**The map** (graded exactly):

- `dependency_map`: one key per application **Argo CD deploys** (`argocd/apps/`, not
  anything archived), each a list of the Terraform **module instance labels** (the `x` in
  `module "x"` in `terraform/envs/prod/main.tf`) the app depends on. An app depends on a
  module instance if the instance's `name` is the app's destination cluster or one of the
  `dependencies` in its values, **or** if a module it depends on refers to that instance
  (`module.<label>` in its arguments), and so on transitively.
- `unmanaged_references`: every `{app, name}` where a deployed app's destination or
  dependency is not created by any module instance.
- `orphan_modules`: every module instance no deployed app depends on.

**The on-call gaps** (graded exactly):

- `runbook_gaps`: the **three** alerts in `monitoring/alerts/` without a usable runbook
  that cost the most incident time, worst first. A runbook is usable if the alert's
  `annotations.runbook_url` names a file in the snapshot that has both a `## Diagnose` and a
  `## Mitigate` section. An alert's cost is the sum of `impact_minutes` over the incidents
  in `incidents/` that list it.

**The plan** (structure only):

- `plan.days_30`, `plan.days_60`, `plan.days_90`: each with `goals` (at least 2),
  `deliverables` (at least 1) and `measures` (at least 1: how you'll know it worked).
- `rfc`: `title`, `problem`, and `due` (`days_60` or `days_90`): the first RFC you'll write.
- `quick_wins`: at least 2, each `{summary, evidence}` where `evidence` is a path in the
  snapshot (relative to `snapshot/`, optionally `:line`) that shows why it's worth doing.
- `oncall_readiness`: at least 5 items you'll have done before your first primary shift.

## Done when

`./verify.sh` prints PASS. It recomputes the map and the gaps from the snapshot and
compares; it never tells you which app or alert is wrong. The plan's content isn't
graded: it's what you'd walk your manager through. Write the five-minute version in
`MY-NOTES.md`.

## Rules

- No AI assistance.
- Don't edit `verify.sh` or anything in `snapshot/`.
- If you script the map, keep the script in `work/` and note in `MY-NOTES.md` what you
  checked by hand to trust it.

## Clean up

Nothing to tear down. Delete `work/` to start over.
