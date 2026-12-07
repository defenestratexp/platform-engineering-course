# Terraform: apply fails, the resource already exists

**Budget:** ~25m  ·  **Needs:** Docker, terraform
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

Ticket PLAT-2291, from the payments team lead:

> We're finally bringing the payments network under Terraform, plus the new data volume.
> `terraform apply` fails with `network with name drill-c5-payments already exists`.
> Well, yes, it exists, that's the point. One of the juniors suggested
> `docker network rm` and re-running apply so Terraform can "own it properly". Before
> anyone does that: the ledger service is on that network right now. Can you get this
> applied without touching it?

**Requirements:** the existing `drill-c5-payments` network is the one Terraform ends up
managing: same network, ledger container still attached. Afterwards `terraform plan`
is clean.

## Setup

```bash
./setup.sh
```

Uses the local Docker daemon through the `kreuzwerker/docker` provider; no cloud account.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* —
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can state the cause in one sentence.

## Cleanup

```bash
./teardown.sh
```
