# sd03: Alerting for 300 services that people trust

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A company runs 300 services. The on-call engineer gets about 4,000 pages a month, most of them noise, and real incidents are missed in the flood. Leadership wants on-call to be sustainable within a quarter. Design the monitoring and alerting system, and the process around it.

## Your answer must cover

- What gets measured, and what pages a human versus files a ticket
- How alert rules are owned, reviewed and retired
- Data pipeline: collection, storage, retention, cost
- How you prove the change worked
- How you handle a team that refuses to give up its alerts

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd03.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud Monitoring and Managed Service for Prometheus.
