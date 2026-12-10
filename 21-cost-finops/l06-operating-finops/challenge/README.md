# l06 challenge: a cost guardrail and December's alerts

**Type:** build to a contract, two parts: an admission policy graded by its behaviour on
the cluster, and budget and anomaly alerts graded offline. **Time:** 2-3 hours.
**Needs:** k3d `practice` (Kubernetes 1.30 or newer, for ValidatingAdmissionPolicy),
kubectl, Python 3 (for `verify.sh`).

## The ask

From the head of the platform team, after the November review:

> Two things came out of the review. First: every month we clean up unlabelled workloads,
> pods without requests, and somebody's experiment on memory-optimised nodes. I want the
> cluster to refuse them, in the namespaces that have opted in, with messages that tell
> people how to fix their manifest. Teams with an approved need for big machines get a
> namespace label. Second: finance wants to know whether our budgets and anomaly alerts
> would have warned us in time this month. Work out exactly when each one fires on the
> December data so far, with the rules we agreed.

## Setup

```bash
./setup.sh      # copies starter/guardrail.yaml and starter/alerts.json to work/
```

## Part 1: the guardrail

Write a **ValidatingAdmissionPolicy** and a **ValidatingAdmissionPolicyBinding** in
`work/guardrail.yaml` and apply them to the cluster. Both objects carry the labels
`course=platform-engineering` and `course-lesson=m21-l06` (`teardown.sh` finds them by
those labels).

The guardrail applies **only** in namespaces labelled `finops.example.com/enforce=true`,
to **Pods and Deployments** (`apps/v1`) on create and update. For a Deployment, the rules
apply to its pod template. A violation is **denied** with a message saying what to fix.

1. **Labels.** The pod has a `team` label matching `^[a-z][a-z0-9-]{1,29}$` and a
   `cost-center` label matching `^cc-[0-9]{4}$`.
2. **Requests.** Every container and every init container requests both `cpu` and
   `memory`.
3. **Machine families.** A pod whose `nodeSelector` asks for a memory-optimised or
   accelerator family is denied unless its namespace is labelled
   `finops.example.com/large-machines=approved`. The families are `m1`, `m2`, `m3`, `a2`,
   `a3` and `x4`, selected either as `cloud.google.com/machine-family: <family>` or as
   `node.kubernetes.io/instance-type: <family>-...` (for example `a3-highgpu-8g`).
   The labels and requests rules still apply in approved namespaces.

Pods and Deployments in namespaces without the enforce label are not affected at all.

## Part 2: December's alerts

`data/daily_costs.csv` holds each project's net cost per day for 1-20 December 2026, and
`data/budgets.json` the budgets, thresholds and anomaly rule agreed with finance. Compute,
for days 1-20 only:

- **Budget alerts.** For each project and threshold, the first date it fires, or `null`.
  An `actual` threshold fires on the first day month-to-date spend is at or above
  `percent`% of the budget. A `forecasted` threshold fires on the first day, from day
  `forecast.first_day` on, that the run-rate forecast `month_to_date / day × days_in_month`
  is at or above `percent`% of the budget. Keys are `<basis>-<percent>`, e.g. `actual-50`.
- **Anomalies.** Every (project, date) where that day's cost is at least `ratio` times the
  mean of the previous `window_days` days **and** at least `min_increase_usd` above that
  mean. Days without a full window of previous days are never anomalies.

```json
{
  "budget_alerts": {"shop-checkout-prod": {"actual-50": "2026-12-DD", "actual-90": null, "forecasted-100": null}},
  "anomalies": [{"project": "shop-payments-prod", "date": "2026-12-DD"}]
}
```

(The anomaly list is a set; order doesn't matter.)

## Done when

`./verify.sh` prints PASS. It:

1. checks that your policy and binding exist with the labels above and that a binding uses
   `Deny`;
2. creates three throwaway namespaces (`m21-l06-enforced`, `m21-l06-approved`,
   `m21-l06-open`) and server-side dry-runs 20 Pods and Deployments against your policy,
   each expected to be admitted or rejected by the rules above; it lists the ones that
   behave wrongly, then deletes the namespaces;
3. compares `work/alerts.json` with the answer key, reporting how many dates are wrong
   and how many anomalies are right, extra or missing.

## Rules

- No AI assistance. The tutorial and the Kubernetes CEL and ValidatingAdmissionPolicy docs
  are your references.
- Test your policy yourself first: write your own probe manifests and
  `kubectl create --dry-run=server` them in a namespace you label. Record in `MY-NOTES.md`
  what you tested and what surprised you.
- Do part 2 by hand for one project before you write code for all four.
- Your policy must not affect anything outside opted-in namespaces. If it does, `verify.sh`
  says so, and so might the rest of your cluster: `./teardown.sh` removes it.
- Don't edit `verify.sh`, `answers.dat` or `data/`.

## Clean up

```bash
./teardown.sh   # deletes the policy and binding (by label) and any leftover test namespaces
```
