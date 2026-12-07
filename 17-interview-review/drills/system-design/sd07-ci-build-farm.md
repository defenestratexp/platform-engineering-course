# sd07: CI build farm: 500 builds an hour

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

An engineering org of 300 runs 500 CI builds an hour at peak. Queues hit 40 minutes in the afternoon, the CI bill is $90K a month, and builds are flaky. Design the build infrastructure.

## Your answer must cover

- Runner model: ephemeral or long-lived, and how they scale
- Caching: dependencies, Docker layers, build outputs
- Isolation and security of untrusted pull-request builds
- Cost controls
- How you measure that developers are actually faster

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd07.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud Build private pools or GKE-hosted runners.
