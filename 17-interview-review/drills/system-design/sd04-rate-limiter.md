# sd04: Rate limiter for a public API

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A public REST API serves 20,000 requests per second at peak from about 50,000 customers on three pricing tiers. Abuse from a few customers is degrading everyone else. Design rate limiting that is fair per customer and works across many API servers in two regions.

## Your answer must cover

- Which algorithm, and why over the alternatives
- Where the limiter runs and where its state lives
- What happens when the limiter's datastore is slow or down
- How limits are configured and changed per tier without a deploy
- What the client sees when it's limited

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd04.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud Armor, API Gateway or Apigee, and Memorystore.
