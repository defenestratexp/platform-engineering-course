# sd09: Log pipeline at 2 TB a day

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A platform produces 2 TB of logs a day from Kubernetes, load balancers and databases. The current Elasticsearch cluster keeps running out of disk, searches time out, and the bill is climbing. Security needs 1 year of retention for audit logs. Design the log pipeline.

## Your answer must cover

- Collection and transport, and back-pressure when the store is slow
- Hot, warm and cold tiers, and what each is for
- Retention by log type, and enforcing it
- Search for engineers during an incident versus audit lookups
- Cost per GB end to end

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd09.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud Logging, log sinks to BigQuery and Cloud Storage.
