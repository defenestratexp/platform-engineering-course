# sd12: Cut a $400K/month AWS bill by 30%

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

Finance says AWS costs $400K a month and must drop 30% within two quarters, without hurting reliability. Nobody knows which team spends what. Design the program: the tooling, the changes and how you'd sequence them.

## Your answer must cover

- How you find where the money goes first
- Quick wins versus architectural changes, in order
- Commitments (Savings Plans, Reserved Instances) and their risk
- Keeping reliability while cutting
- Making it stick: ownership, budgets, alerts

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd12.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with GCP billing export to BigQuery, committed use discounts and recommenders.
