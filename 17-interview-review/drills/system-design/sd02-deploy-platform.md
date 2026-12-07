# sd02: Zero-downtime deploy platform for 40 services

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

Forty services across 6 teams run on EKS. Deploys are a mix of manual `kubectl apply`, a few Jenkins jobs and one engineer's laptop script. Deploys break production about twice a month, and rollbacks take an hour. Design the build-and-deploy platform every team uses from commit to production.

## Your answer must cover

- The path from commit to production, with the gates
- How a bad deploy is detected and rolled back automatically, and how fast
- How config and secrets reach each environment
- How 6 teams share it without one team blocking another
- How you'd roll it out to teams that are used to their own way

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd02.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it on GKE with Cloud Build or Cloud Deploy, Artifact Registry and Binary Authorization.
