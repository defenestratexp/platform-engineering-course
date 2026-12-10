# System design: Staff-level track

**Module:** [17 Interview and review](../../README.md)  ·  **Needs:** paper or a whiteboard, a partner for mocks

Staff interviews judge how you *design*: you take a vague problem, pin down the
requirements, put numbers on it, make trade-offs out loud, and plan for failure,
security, cost and operations. This track drills that. It's AWS first, then
the same designs on GCP.

There is no `verify.sh` here: a design has no single right answer. The grade is
the **rubric** below, applied to your write-up and to mock rounds.

## The daily block (2–3 hours)

| Time | What | Notes |
| --- | --- | --- |
| 40 min | **Read** the assigned chapter or doc | Sources below. Notes in your own words. |
| 60 min | **Timed design**: 45 min out loud + 15 min write-up | Paper or Excalidraw. Talk as if an interviewer is there. |
| 20 min | **Review** against the rubric | Score yourself first, then ask a peer for a critique. |
| 20 min | **Recall** | Flash cards or self-quiz on the reading. |

**Mock days (Tue and Fri):** a 50-minute mock replaces the timed design. See
"Mock rounds" below.

## The 45-minute clock

| Minute | Step | What a Staff answer does |
| --- | --- | --- |
| 0–5 | **Requirements** | Asks who the users are, scale, read/write mix, latency, durability, compliance. Writes down what's in and out of scope. |
| 5–10 | **Numbers** | Back-of-envelope: requests per second, storage per year, bandwidth, cost order of magnitude. Rounds hard, says so. |
| 10–15 | **Interfaces and data** | APIs or events, data model, access patterns, and how those pick the datastore. |
| 15–25 | **High-level design** | Boxes and arrows on real services (ALB, EKS, SQS, Aurora...). Walks one request end to end. |
| 25–38 | **Deep dive** (interviewer picks, or you pick the riskiest part) | Trade-offs named with the option *not* taken and why. |
| 38–43 | **Failure, security, operations** | What breaks first, blast radius, how it's detected (SLOs, alerts), how it's rolled back, IAM boundaries, cost levers. |
| 43–45 | **Wrap** | What you'd do with more time; what you'd measure first in production. |

## Rubric (score each 1–4)

| Dimension | 1 | 4 |
| --- | --- | --- |
| Requirements | Jumps to boxes | Clarifies scope and NFRs, states assumptions, confirms with interviewer |
| Estimation | None | Quick numbers that actually change a decision |
| Design | Generic boxes | Real services, one request traced end to end |
| Trade-offs | One option, no why | Names alternatives, picks one, says what would change the choice |
| Reliability | Ignored | Failure modes, blast radius, SLOs, detection, rollback |
| Security | "Add IAM" | Least privilege, network boundaries, secrets, audit, data classification |
| Cost and operations | Ignored | Cost drivers named; on-call, deploys and runbooks considered |
| Communication | Rambles, gets lost | Structured, checks in, drives the clock, recovers from pushback |

Staff bar: **3 or better on every row, and a 4 on trade-offs.** Track scores
in `mock-log.md` so the trend is visible.

## Mock rounds

1. Find a partner to play the interviewer, and give them the prompt file and the
   rubric. A mock is an interview, not help: the interviewer gives no hints.
2. The interviewer answers clarifying questions only when you ask them, calls
   time at 15/25/38 minutes, pushes back on your choices, and throws one
   curveball around minute 30 (a region outage, a 10x traffic spike, a new
   compliance rule).
3. Talk your answer and sketch on paper or Excalidraw, where the interviewer
   can see it.
4. Debrief: a rubric score per row, the two biggest gaps, and one thing to
   redo. Log the score in `mock-log.md`.

## Four-week plan

| Week | Prompts | Reading focus |
| --- | --- | --- |
| 1 | sd01, sd02, sd03 | The design framework; AWS Well-Architected (reliability, security pillars) |
| 2 | sd04, sd05, sd06 + first two mocks | Data: replication, partitioning, consistency (DDIA) |
| 3 | sd07, sd08, sd09 + two mocks | Architecture trade-offs; the Amazon Builders' Library |
| 4 | sd10–sd13, then **redo sd01, sd02, sd05 on GCP** + two mocks | Google Cloud Architecture Framework; PCA case studies |

After week 4, loop back: redo the weakest-scoring prompts, alternate AWS and GCP.

## Prompts

| # | Prompt | Why it's here |
| --- | --- | --- |
| sd01 | [Multi-account AWS with a GovCloud enclave](sd01-multi-account-govcloud.md) | Regulated work, account boundaries |
| sd02 | [Zero-downtime deploy platform for 40 services](sd02-deploy-platform.md) | Core Staff DevOps question |
| sd03 | [Alerting for 300 services that people trust](sd03-alerting-at-scale.md) | On-call and alert quality |
| sd04 | [Rate limiter for a public API](sd04-rate-limiter.md) | Classic; tests data structures + distribution |
| sd05 | [Multi-region DR for a Postgres SaaS](sd05-multi-region-dr.md) | RTO/RPO trade-offs |
| sd06 | [Secure intake for export-controlled files](sd06-controlled-file-intake.md) | Security-first design |
| sd07 | [CI build farm: 500 builds an hour](sd07-ci-build-farm.md) | Scale, caching, cost |
| sd08 | [Secrets and rotation across 13 accounts](sd08-secrets-at-scale.md) | IAM and blast radius |
| sd09 | [Log pipeline at 2 TB a day](sd09-log-pipeline.md) | Ingest, retention, cost tiers |
| sd10 | [GPU training cluster for a small ML team](sd10-gpu-cluster-access.md) | Shared, scarce, expensive compute |
| sd11 | [Internal developer platform on Kubernetes](sd11-internal-platform.md) | Multi-tenancy, paved roads |
| sd12 | [Cut a $400K/month AWS bill by 30%](sd12-cost-reduction.md) | Cost as architecture |
| sd13 | [Webhook delivery service](sd13-webhook-delivery.md) | Classic; retries, ordering, idempotency |

## Sources

Free, authoritative:

- AWS Well-Architected Framework and its lenses (docs.aws.amazon.com/wellarchitected)
- The Amazon Builders' Library (aws.amazon.com/builders-library)
- AWS Architecture Center reference architectures (aws.amazon.com/architecture)
- Google SRE books, free online: *SRE*, *The SRE Workbook*, *Building Secure and Reliable Systems* (sre.google/books)
- Google Cloud Architecture Framework and Architecture Center (cloud.google.com/architecture)
- GCP Professional Cloud Architect exam guide and its case studies (cloud.google.com/learn/certification/cloud-architect)

Books:

- *System Design on AWS*: Kumar and Singh (2025)
- *Acing the System Design Interview*: Zhiyong Tan (Manning, 2024)
- *Designing Data-Intensive Applications*, 2nd ed.: Kleppmann and Riccomini
- *Fundamentals of Software Architecture*, 2nd ed., and *Software Architecture: The Hard Parts*: Richards, Ford et al.
- *The Staff Engineer's Path*: Tanya Reilly

Book content is study material, not experience: nothing read here goes on a résumé or into
an interview story until you have built it.
