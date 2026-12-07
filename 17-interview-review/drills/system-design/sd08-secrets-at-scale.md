# sd08: Secrets and rotation across 13 accounts

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A company has 13 AWS accounts and 17 Kubernetes clusters. Secrets live in a mix of environment variables, Kubernetes Secrets checked into a private repo, SSM parameters and a shared password manager. A contractor with old access just left. Design secrets management and rotation.

## Your answer must cover

- Source of truth and how workloads fetch secrets
- How humans get access, and how it's revoked
- Rotation: which secrets, how often, and with no downtime
- Blast radius if one cluster or one account is compromised
- Migrating off the current mess safely

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd08.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Secret Manager, Workload Identity and Workload Identity Federation.
