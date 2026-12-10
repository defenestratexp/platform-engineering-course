# l06 challenge: who changed this, and why is it denied?

**Type:** investigation, graded against a fixed answer key. **Time:** 1-1.5 hours.
**Needs:** Python 3 (and `jq` if you prefer it). No GCP account, no network.

## The ticket

From the orders on-call channel, 2026-12-09 (all times UTC):

> 1. Since about 14:00, orders-api in `exm-orders-prd` gets 403s reading objects from
>    `gs://exm-orders-prd-exports`. Nobody on the team changed anything. Who did?
> 2. The 02:00 nightly export in `exm-data-prd` failed with
>    `Request is prohibited by organization's policy. vpcServiceControlsUniqueIdentifier: Xq7LmA2tR9vB4kZp1sYd6cWe8nHj3fGu`.
>    What blocked it?
> 3. Someone from the deploy team says they "couldn't make a key for deploy-prod, so used
>    another SA". What stopped the first attempt?
> 4. Security saw reads of the exports bucket from an address outside our ranges
>    (corporate egress is `198.51.100.0/24`; GKE nodes and private pools are `10.0.0.0/8`).
>    Which credential, who made it, and how much did it read?

## The evidence

`logs/` holds the audit log entries for 2026-12-09 06:00-18:00 from four projects, exported
from the central log bucket (l06's aggregated sink) as `gcloud logging read --format=json`
would print them: one JSON array per project, newest first. The entries are synthetic but
shaped like real Cloud Audit Logs `LogEntry` objects with an `AuditLog` `protoPayload`; a few
fields are simplified, and where real entries carry more you'll see less, not different.

## The questions

Write the answers into `work/answers.json` (created by `./setup.sh`), keeping the field names
and types:

| Field | Answer |
|---|---|
| `q1_caller` | the `principalEmail` that made the call removing orders-api's access |
| `q1_human` | the person whose credentials started that call |
| `q1_time` | when it happened, `YYYY-MM-DDTHH:MM` (UTC) |
| `q2_reason` | the VPC Service Controls `violationReason` for *that* unique ID |
| `q2_direction` | `ingress` or `egress`: which kind of rule would have to allow it |
| `q2_target` | the resource the export tried to write to, as in `resourceName` |
| `q3_constraint` | the constraint that refused the key, as `constraints/...` |
| `q4_key` | the ID of the key used from outside (the last path segment of the key name) |
| `q4_creator` | who created that key |
| `q4_reads` | how many **objects were successfully read** with that key from outside (a number) |
| `q4_ip` | the address it came from |

## Done when

`./verify.sh` prints PASS. It tells you how many answers are right and names the wrong ones.

## Rules

- No AI assistance. The lesson, the Cloud Audit Logs docs and your own queries are your
  references.
- Answer from the logs: every answer is in them, and some entries are there to mislead.
- Keep the queries you used in `MY-NOTES.md`; for each question write the filter you'd use in
  the Logs Explorer or `gcloud logging read` to find the same thing on a real org.
- Don't edit `verify.sh`, `answers.dat` or `logs/`.

## Clean up

```bash
./teardown.sh
```
