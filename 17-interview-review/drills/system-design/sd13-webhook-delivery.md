# sd13: Webhook delivery service

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A payments platform must notify 20,000 merchant endpoints of events, about 3,000 events per second at peak. Merchants' endpoints are slow, flaky or down for hours. Events must not be lost, and each merchant expects events in order per account. Design the delivery service.

## Your answer must cover

- Queueing and fan-out
- Retries, backoff, and what happens to an endpoint that's down for a day
- Ordering and idempotency guarantees, and what you promise merchants
- Isolating one slow merchant from everyone else
- Observability for you and for merchants

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd13.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Pub/Sub, Cloud Tasks and Cloud Run.
