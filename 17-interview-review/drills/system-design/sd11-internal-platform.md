# sd11: Internal developer platform on Kubernetes

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

Fifteen product teams each run their own EKS clusters, built differently. Upgrades lag a year behind, and every team re-solves ingress, certificates, logging and secrets. Design a shared internal platform the teams will actually adopt.

## Your answer must cover

- Shared versus per-team clusters, and tenancy boundaries
- The paved road: what a team gets by default
- Upgrades and how they stop lagging
- Guardrails versus freedom: what teams can change
- How you measure adoption and success

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd11.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with GKE fleets, Config Sync and Policy Controller.
