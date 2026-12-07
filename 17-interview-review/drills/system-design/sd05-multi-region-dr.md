# sd05: Multi-region DR for a Postgres SaaS

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A B2B SaaS runs in one AWS region on Postgres (2 TB, 3,000 writes per second at peak). A major customer's contract now requires a recovery time of 15 minutes and at most 1 minute of data loss if the region fails. Design the disaster-recovery setup and how you'll prove it works.

## Your answer must cover

- Active-passive or active-active, and why
- How data replicates and what the real data loss is
- How failover is triggered, by whom, and how DNS and clients follow
- Failing back afterwards
- How often you test it, and what that costs

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd05.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud SQL or AlloyDB cross-region replicas, or Spanner, and global load balancing.
