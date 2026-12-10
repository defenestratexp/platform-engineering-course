# l01 challenge: least privilege for example.com

**Type:** break/fix, graded offline. **Time:** 1.5-2.5 hours. **Needs:** Python 3.

## The ticket

From the security team, assigned to the platform team:

> Last week's IAM export for example.com failed review. Findings so far: basic roles on two
> folders, a bucket readable by "everyone", the CI service account able to become the
> database admin, an outside account with Owner on a dev project, and a break-glass grant
> someone tried to set before the freeze that never applied. The attached spec is what the
> teams signed off. Make the policies match it, least privilege, and make "nobody but org
> admins creates service account keys" hold even when somebody grants a key-admin role later.

## Setup

```bash
./setup.sh                                 # copies starter/policies.json to work/policies.json
python3 tools/iamsim.py validate           # would the IAM API accept work/policies.json?
python3 tools/iamsim.py check PRINCIPAL PERMISSION RESOURCE [--at TIME]
python3 tools/iamsim.py who-can PERMISSION RESOURCE
python3 tools/iamsim.py what-can PRINCIPAL [--resource NAME]
```

| File | What it is |
|---|---|
| `model/org.json` | the hierarchy (org, three folders, three projects) and the resources the spec mentions |
| `model/directory.json` | groups and their members; groups nest |
| `model/roles.json` | the roles you may use, trimmed to the permissions in this puzzle |
| `spec/requirements.json` | the signed-off access checks (R1-R10) and the guardrail checks |
| `work/policies.json` | **yours**: allow policies by node or resource, deny policies, custom roles |
| `tools/iamsim.py` | the IAM model: inheritance, nested groups, conditions, deny before allow |

`tools/iamsim.py --help` and its docstring say what it models and what it doesn't. It is a
model: role contents are trimmed, and in the API a deny policy's attachment point is part of
its name or a `gcloud` flag, where here it's the `attachmentPoint` field.

## The spec, in words

The puzzle's "now" is 2026-12-10T12:00:00Z.

- **R1 shop developers** (`shop-devs`): deploy to the dev cluster, read and write (and delete)
  objects in the dev scratch bucket, read dev secrets, pull images from the CI repository. In
  prod they see the cluster's workloads read-only, and nothing else: no prod data, no secrets.
  They don't attach or impersonate service accounts.
- **R2 break glass:** `shop-oncall` (members of nested groups included) can change workloads on
  the prod cluster until 2026-12-31T00:00:00Z and not after. It does not include secrets.
- **R3 CI** (`ci-builder`): pushes images to the CI repository and impersonates exactly the two
  deployer SAs, nothing else. It has no cluster access of its own.
- **R4 deployers:** each deploys to its own environment's cluster only. No secrets.
- **R5 orders API** (`orders-api`): reads `stripe-key` and `db-password` in prod, not
  `payments-signing-key`; writes and reads order objects but can't delete them; no access to
  exports.
- **R6 security auditors:** read IAM policies everywhere and read logs. No object data, no
  secret payloads.
- **R7 SA keys:** platform engineers rotate keys in the platform folder (list, delete) but
  nobody except `org-admins` can create a key, anywhere, now or after a later grant.
- **R8 platform team:** runs builds in `platform-ci`; no prod cluster changes.
- **R9 nothing public**, and nobody outside example.com.
- **R10 org admins** manage IAM on projects.

House rules (verify checks these on the policy itself):

- **H1** no basic roles; **H2** no `allUsers` or `allAuthenticatedUsers`; **H3** grant to groups
  and service accounts, never to individual users; **H4** only example.com identities and this
  org's service accounts; **H5** impersonation roles (`serviceAccountUser`,
  `serviceAccountTokenCreator`, `workloadIdentityUser`) only on a service account, never on
  a project, folder or org.

## Done when

`./verify.sh` prints PASS. It rejects a policy the IAM API would reject, then lists every house
rule broken and every access check whose answer differs from the spec. Then it adds two
bindings to a copy of your policies (a key-admin role for `shop-devs` on `shop-dev`, and for
`org-admins` on the org) and checks that R7 still holds.

## Rules

- No AI assistance. The lesson, the model's `--help` and the IAM docs are your references.
- Before each change, run `check` on the failing line and write in `MY-NOTES.md` which binding
  or rule produced the wrong answer. Fix causes, not symptoms.
- Smallest role at the lowest node that works. More than one correct answer exists; any that
  passes is correct.
- Don't edit `verify.sh`, `tools/`, `model/` or `spec/`.

## Clean up

```bash
./teardown.sh        # removes work/
```
