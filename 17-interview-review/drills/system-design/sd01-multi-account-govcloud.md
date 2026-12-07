# sd01: Multi-account AWS with a GovCloud enclave

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A 40-person startup sells manufacturing software to aerospace and defense customers. Today everything runs in one commercial AWS account that the CTO set up. A new defense customer requires that its technical data stay in AWS GovCloud, be reachable only by US persons, and leave an audit trail. Design the account structure, network and access model for commercial plus GovCloud, and how you get there from the single account.

## Your answer must cover

- Account and OU structure, and how GovCloud accounts relate to commercial ones
- Identity: how engineers get into each account, and how US-person-only access is enforced
- Network boundaries between environments and between commercial and GovCloud
- Guardrails (SCPs or equivalents) and audit logging that a customer's security review would accept
- The migration path from one account without stopping the business

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd01.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it on GCP with Assured Workloads: organization, folders, projects, VPC Service Controls.
