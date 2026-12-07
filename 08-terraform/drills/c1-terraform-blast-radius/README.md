# Terraform: plan wants to destroy and recreate everything

**Budget:** ~30m  ·  **Needs:** terraform, Python 3
**Module:** [08 Terraform](../../README.md)  ·  **Lesson:** [f08](../../../00-fundamentals/f08-terraform-mental-model/)

## Symptom

Comment on PR #388, "Retire the billing service":

> This should be a one-line change - billing is gone, so I took it out of
> `services`. But the plan wants to destroy **and recreate** the signing keys for
> catalog and search, plus their config files. Those keys are cached by every
> client; if they change, catalog and search are down until every client is
> redeployed. I've blocked the merge. Can someone figure out why removing one
> service touches two others, and make this PR do only what it says?

The PR is already in the working tree: `main.tf` is the post-PR config. State
holds the four live services from before it.

**Requirements:** billing is retired; auth, catalog and search keep the exact
signing keys they have now; nothing else changes.

## Setup

```bash
./setup.sh
```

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
