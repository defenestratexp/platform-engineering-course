# l02 challenge: guardrails that do what they say

**Type:** break/fix, graded offline. **Time:** 1-2 hours. **Needs:** Python 3.

## The ticket

From the security team:

> We wrote the org policies for example.com in a hurry before the audit. Since then: nobody
> can grant our own staff anything on prod, the EU data project happily took a bucket in Iowa,
> the edge proxies can't get their public IPs, shop-dev can still mint service account keys,
> and the GKE private-nodes rule blocks private clusters and lets public ones through. Please
> make the policy set match the rules below. The dev and sandbox teams asked to see the GKE
> rule in dry run before it bites them.

## Setup

```bash
./setup.sh
python3 tools/orgpolicy.py validate
python3 tools/orgpolicy.py effective NODE CONSTRAINT [--dry-run]
python3 tools/orgpolicy.py check spec/cases.json [--only ID]
```

| File | What it is |
|---|---|
| `model/hierarchy.json` | the org, four folders, eight projects; which Cloud Identity customer owns each domain |
| `model/constraints.json` | the built-in constraints this model implements, and the location value groups |
| `spec/cases.json` | 22 proposed operations and the decision the rules require for each |
| `spec/heldout.dat` | 18 more cases on the same rules, used by `verify.sh` only |
| `work/policies.json` | **yours**: the org policies, one object per node and constraint (v2 shape) |
| `work/custom-constraints.json` | **yours**: the custom constraint definition |
| `tools/orgpolicy.py` | the Organization Policy model (its docstring states the evaluation rules it uses) |

The cases are operations a team tried: create a bucket, an instance or a cluster, grant
members on a project, create a service account key. Each says where (the project) and with
what settings.

## The rules

Folder IDs: `platform` 210000000001, `prod` 210000000002, `nonprod` 210000000003,
`sandbox` 210000000004.

- **G1 Domain-restricted sharing.** IAM members anywhere must belong to example.com's Cloud
  Identity account. One exception: `data-eu-prod` also accepts members of the partner's
  account (example.net), *in addition to* example.com's.
- **G2 Locations.** Resources are created in US locations only, except: `data-eu-prod` and
  `data-eu-dev` are EU only (no US); the sandbox folder has no location restriction at all.
- **G3 External IPs.** No VM may have an external IP, except two named edge proxies in
  `platform-net`: `edge-proxy-1` in `us-central1-a` and `edge-proxy-2` in `us-east4-a`.
- **G4 Uniform bucket-level access** is required everywhere except the sandbox folder.
- **G5 Service account keys** can't be created anywhere. No exceptions.
- **G6 GKE private nodes** (`custom.gkePrivateNodes`): a cluster create or update must have
  `privateClusterConfig.enablePrivateNodes` true. Enforced everywhere except the `nonprod`
  and `sandbox` folders, which see it in **dry run** only (violations reported, not enforced).
  Keep the constraint's name.

Put each rule and exception at the node that expresses it, so a project added to a folder next
month gets the right policy without anyone touching it. The held-out cases include projects
the visible cases don't.

## Done when

`./verify.sh` prints PASS. For every case, the decision (ALLOWED or DENIED), the constraints
violated and the dry-run violations must all match.

## Rules

- No AI assistance. The lesson, the model's docstring and the Organization Policy docs are
  your references.
- For each failing case, run `effective` on its project and write in `MY-NOTES.md` which node's
  policy caused it and which evaluation rule (replace, merge, reset, closest boolean) was in
  play, *before* you change anything.
- Don't edit `verify.sh`, `tools/`, `model/` or `spec/`.

## Clean up

```bash
./teardown.sh        # removes work/
```
