# l01 Platform as a product: users, team shapes, golden paths and a roadmap from evidence

By the end you can explain what an internal developer platform is and what it is not,
place a platform team in Team Topologies terms, tell a golden path from a guardrail from a
gate, scope a thinnest viable platform, and build a platform roadmap whose priorities come
from data (tickets, incidents, surveys, the service catalog) rather than from whoever
shouts loudest.

## Why it matters on a platform team

A platform team serving a few hundred microservices gets more requests than it can ever
build. Every quarter somebody decides which ones get done, and the decision is either made
deliberately, from evidence, or by accident, from the last meeting. A Staff engineer is
expected to make that call, defend it to a director and to the teams who didn't get what
they asked for, and say what the platform will *stop* doing. This lesson is that skill.

## Concepts

### What an internal developer platform is

An **internal developer platform** (IDP) is a set of self-service capabilities (create a
service, get a database, deploy, see your logs, rotate a secret) that product teams use
without waiting on another team. The capabilities sit behind **interfaces**: an API first,
then whatever sits on top of it (a CLI, a portal, a file in Git that a controller acts on).
Underneath, the platform team integrates things owned by specialists: the cloud, the
network, the clusters, the database service, the security tooling.

Three distinctions keep conversations straight:

- **Platform vs portal.** The platform is what *does* things (provisions, deploys,
  enforces). A **developer portal** such as Backstage is a front end where you *find*
  things: the service catalog, docs, templates. A portal with nothing behind it is a
  catalogue of ticket forms. Many teams buy or build the portal first and wonder why
  nothing got faster.
- **Platform engineering vs DevOps.** DevOps is a culture (you build it, you run it; short
  feedback loops; shared ownership). It is not a team. Organisations that turned it into a
  "DevOps team" often recreated a central queue that every pipeline change waits on.
  Platform engineering keeps the culture and changes the delivery model: infrastructure
  and tooling are shipped *as products* that teams consume on their own.
- **Platform engineering vs SRE.** SRE is a practice for running services reliably:
  SLOs, error budgets, toil limits, incident response. A platform team uses SRE practices
  on its own platform, and often packages them for everyone else (SLO templates, alerting
  pipelines, see [12/l02](../../12-observability/l02-alerting-and-slos/)). An SRE group that
  owns its own large codebase and takes tickets is drifting into being a platform team
  without the product discipline.

### The platform as a product

"Platform as a product" means the platform has **users** (developers), a **product
owner** who decides what to build and what not to, a **roadmap**, **releases** that are
versioned and announced, **deprecations** with notice, and **measures** that say whether
it is working. The alternative is the *project* model: a budget, a deadline, a launch, and
then slow decay while the things it depends on (Kubernetes versions, cloud APIs, open
source tools) keep moving. A platform never ships its last release.

Product thinking changes daily behaviour in concrete ways:

- **Intake is a feature-request board, not a ticket queue.** Requests can be declined. The
  board says so in its name.
- **Users are not stakeholders.** Users run their work through the platform: developers,
  mostly. Stakeholders influence it: security, finance, compliance, the infrastructure
  teams underneath. Stakeholders' *outcomes* are legitimate ("every production change is
  approved and traceable"); their preferred *implementation* ("every change goes through
  the weekly change board") is negotiable. The healthiest stakeholder relationship is one
  where the stakeholder either offers an API (a scanner anyone can call) or a testable
  standard (findings above high are fixed within 30 days), and nobody waits on a meeting.
- **Discovery before delivery.** Before building, find out what users do today and what it
  costs them: shadow a team through onboarding, read the ticket history, measure the waits.
  What people *say* they want in a survey and what they *do* with a feature routinely
  differ.
- **Deprecation is part of the product.** Everything you ship becomes something you
  maintain. A deprecation has an announcement, a replacement, a removal date far enough
  out for teams to plan (a quarter is a common floor), and usage data that tells you who is
  still on the old thing.

### Team Topologies in one page

*Team Topologies* (Skelton and Pais) gives a vocabulary that most platform organisations now
use. Four team types:

| Type | Purpose | Example |
|---|---|---|
| **Stream-aligned** | owns a flow of change for a business domain, end to end | the payments team |
| **Platform** | provides internal services that reduce the load on stream-aligned teams | the team that runs clusters, pipelines, databases-as-a-service |
| **Enabling** | coaches other teams for a bounded time until they can do something themselves | an SRE group that helps three teams adopt SLOs, then moves on |
| **Complicated subsystem** | owns a part that needs deep specialist knowledge | a team that owns the cryptography library or the video codec |

And three **interaction modes**, which matter as much as the types:

- **X-as-a-service:** one team consumes what another provides through a clear interface,
  with little coordination. The target state for most platform capabilities.
- **Collaboration:** two teams work closely for a limited time to discover something (a
  new capability, a hard migration). High bandwidth, high cost; it should end.
- **Facilitation:** one team helps another learn, without doing the work for it.

A platform capability usually moves through the modes: collaboration with one pilot team
while you discover what the API should be, facilitation while early adopters learn it,
then X-as-a-service. If a capability is still "collaboration" after a year, it is a
consulting service, not a product.

**Cognitive load** is the organising idea behind all of this: the amount of mental effort
a team spends on things other than its own domain. It comes in three kinds. *Intrinsic*
load is the difficulty of the task itself (understanding how a Deployment rolls out). It
can't be removed, only taught in smaller steps. *Extraneous* load is effort caused by how
work is presented (an unreadable error, a five-page wiki procedure, a ticket form with
fourteen fields). It is pure waste and the platform's main target. *Germane* load is the
effort of learning things that make the team better at its domain; you want to leave room
for it. A good platform removes extraneous load without hiding the system so thoroughly
that teams can no longer reason about what their code does in production. Engineers need
enough **mechanical sympathy** to debug at 4 a.m.

### The thinnest viable platform

The **thinnest viable platform** (TVP) is the smallest set of capabilities that makes
teams faster. Sometimes it is a wiki page listing the approved way to do five things.
Sometimes it is a namespace, a pipeline template and a dashboard. Starting thin matters
because each capability you add is something to run, upgrade, document and support for
years. Grow by evidence: ship to one pilot team, measure, then widen.

Picking the pilot is a real decision. You want a team that *needs* the capability (so the
improvement is visible and meaningful) and *wants* to try it (so you get honest feedback
instead of compliance). A team that is already fast proves little; a team that is slow
but unwilling will fight you and teach you nothing about the product.

### Golden paths, guardrails and gates

Three ways a platform shapes behaviour, from softest to hardest:

- **Golden path** (also "paved road"): the supported, documented, fastest way to do
  something common, end to end. Create a service from a template, get a pipeline, a
  catalog entry, dashboards and a deploy to dev, all wired. A golden path is *opt-in*: it
  wins by being easier than the alternative. Teams with unusual needs can leave it, and
  the **escape hatch** (what they must still do if they leave) is part of the design.
- **Guardrail:** a control that keeps everyone, on or off the path, inside safe limits
  without stopping work. *Preventive* guardrails make the bad thing impossible or refuse
  it at the point of change (an admission policy that rejects unpinned images, an
  organisation policy that forbids public buckets). *Detective* guardrails let the action
  happen and flag it (a nightly report of services with no owner). A common pattern is to
  run a new preventive rule in report-only mode first, see what it would have blocked, then
  turn on enforcement.
- **Gate:** a hard stop that waits for a decision or evidence before work continues (a
  required approval, a vulnerability threshold that blocks promotion). Gates cost lead
  time every time they run. Keep them for things a requirement actually demands, make the
  evidence automatic, and make the gate check the evidence instead of a human checking it.

Under FedRAMP (the US government's cloud security authorisation programme, built on the
NIST SP 800-53 control catalogue), some gates are not optional. Configuration change
control (CM-3) wants every production change reviewed and approved with a retrievable
record; vulnerability scanning (RA-5) wants scans and remediation within agreed times. The
platform's job is to satisfy the control at the lowest possible cost to the developer: a
merged, reviewed pull request *is* the approval record if the platform keeps it; a scan in
the pipeline plus an admission check *is* the RA-5 evidence. Gates that exist because "we
always had a change board" are the ones to challenge.

### A roadmap from evidence

A platform roadmap answers three questions: what are we doing now, what's next, and what
are we not doing. Good roadmaps share some properties:

- **Each item names the problem it solves and the evidence for it.** Not "build a
  database operator" but "teams wait a median of six days for a database; 31 requests last
  quarter cost 600 engineer-hours".
- **Priorities follow cost, not volume.** The most *frequent* ticket is often cheap (a
  two-minute group change). The most *expensive* one may be rare but block a team for a
  week. Count hours, not rows.
- **Each item has a success measure with a baseline**, taken before the work starts, so
  you can tell afterwards whether it worked.
- **Sentiment and cost are different signals.** A capability developers hate but that
  costs little may still deserve a place on the roadmap, because sentiment predicts
  adoption and attrition. It may not deserve the *first* place.
- **"Now" is short.** Three things at once is a lot for one team.

Common prioritisation frameworks are **RICE** (reach × impact × confidence ÷ effort) and
**ICE** (impact × confidence × ease). They are useful for forcing a conversation about
each factor; they are not a substitute for measuring the factors.

### Maturity models

The **CNCF Platform Engineering Maturity Model** describes five aspects (investment,
adoption, interfaces, operations, measurement) at four levels, from *provisional* (ad hoc,
voluntary, built by whoever had time) through *operational* and *scalable* to *optimizing*
(the platform is a funded product, adoption is pulled by value, interfaces are
self-service and composable, and measurement drives decisions). Use it as a mirror, not a
target: placing your organisation honestly on each aspect tells you which conversation to
have next. Teams that try to "reach level 4" across the board usually build interfaces
nobody asked for.

## Try it

The challenge's scenario pack is a quarter of data from a fictional organisation with
400 services. Before writing anything, look at it from the shell.

```bash
cd challenge/scenario
head -3 tickets.csv incidents.csv survey.csv
python3 -c 'import json; print(json.dumps(json.load(open("pain-areas.json")), indent=1))' | head -20
```

Count tickets by category. This is the view most teams stop at:

```bash
tail -n +2 tickets.csv | python3 -c '
import csv, sys, collections
c = collections.Counter(r[4] for r in csv.reader(sys.stdin))
for k, v in c.most_common(): print(f"{v:5d}  {k}")'
```

Expect `access-request` at the top by a wide margin. Now sum the platform team's own
hands-on minutes by category instead (column 6, `toil_minutes`):

```bash
tail -n +2 tickets.csv | python3 -c '
import csv, sys, collections
c = collections.Counter()
for r in csv.reader(sys.stdin): c[r[4]] += int(r[5])
for k, v in c.most_common(): print(f"{v/60:7.1f} h  {k}")'
```

The order changes completely. Neither view is the answer yet: the output still includes
rows from the previous quarter and a double export, it ignores how long requesters waited,
and it leaves out incidents. The challenge asks you to do it properly.

Look at what the survey says against what the tickets say:

```bash
python3 -c '
import csv, statistics
rows = list(csv.DictReader(open("survey.csv")))
for q in [k for k in rows[0] if k.startswith("q_")]:
    print(f"{statistics.mean(int(r[q]) for r in rows):.2f}  {q}")' | sort -n
```

Note which area developers rate worst, and whether it is also where the hours go.

## Common mistakes

- **Prioritising by ticket count.** It rewards the noisiest category. The challenge data
  is built so that the most common ticket is one of the cheapest.
- **Counting the same ticket twice.** Exports from ticket systems routinely contain
  duplicates. Deduplicate by ID before you sum anything.
- **Ignoring work in progress.** A ticket still open at the end of the quarter has been
  costing someone time the whole while; dropping it understates the worst problems.
- **A roadmap item with no baseline.** Without one, "we cut database waits" is an opinion
  next quarter.
- **Gates by habit.** A gate that no requirement demands is lead time spent for nothing.
  Ask which control it satisfies; if nobody can say, it should be a guardrail or nothing.
- **Picking the pilot by politics.** The loudest team is not necessarily the one that will
  show whether the capability works.
- **Building the portal first.** A portal is the last mile of a platform, not the first.

## Check yourself

1. What is the difference between an internal developer platform and a developer portal?
   Give an example of each.
2. A team has been in "collaboration" mode with the platform team on deployments for 14
   months. What does that tell you, and what would you change?
3. Classify each: an admission policy that rejects images without a digest; a nightly
   report of namespaces with no owner label; a required approval before a production
   deploy; a service template with a pipeline already wired.
4. The most frequent ticket category is access requests (40% of tickets). Why might it
   still not be the top roadmap item?
5. Why does a pilot team need to be both slow at the thing you're improving and willing to
   try it?
6. Your security lead insists every production deploy wait for the weekly change board.
   How do you meet the underlying requirement with less lead time?

<details>
<summary>Answers</summary>

1. The IDP is the set of self-service capabilities that do the work (provisioning,
   deployment, policy, observability wiring), for example a namespace API or a database
   operator. The portal is a front end for finding and using them, for example a Backstage
   catalog with a scaffolder template. A portal without a platform behind it just files
   tickets.
2. The capability never became a product: the platform team is doing the work for that
   team instead of giving it an interface. Decide what the X-as-a-service interface is,
   move to facilitation while the team learns it, and end the collaboration with a date.
3. Preventive guardrail; detective guardrail; gate; golden path.
4. Because each one is cheap. Prioritise by cost (hands-on hours plus the requester's
   blocked time, plus incident time), not by count. A rare request that blocks a team for a
   week can cost more in total.
5. Slow, so the improvement is large enough to see and matters to the business. Willing,
   so the team engages, tells you the truth, and becomes the reference for others.
6. Find the control behind it (under FedRAMP, CM-3 configuration change control): it wants
   reviewed, approved, retrievable change records. A required review on a merged pull
   request, kept with the deploy record and linked from the audit trail, satisfies it on
   every change without a weekly wait. Offer the evidence report to security as the thing
   they audit.

</details>

## Further reading

- *Effective Platform Engineering* (Oliver, Cheneweth, Chankramath, Alvarez): ch 1 (what
  platform engineering is, shared responsibility, compliance at the point of change), ch 2
  (product delivery model, the technical product owner, customers vs stakeholders), ch 3
  (Team Topologies, organisational readiness, cognitive load, platform KPIs), ch 10
  (vision, roadmap, MVP, feedback loops, IDP vs portal).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 1 (platform as a product,
  readiness), ch 2 (principles, the product triangle, stakeholder groups, thinnest viable
  platform, RICE and ICE), ch 6 (self-service, tenancy, land-expand-integrate), ch 10
  (golden paths, feedback channels, deprecation).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 2 (strategy, guardrails mapped onto
  the delivery lifecycle, service catalogs), ch 3 (governance, preventive vs detective
  controls, change management as GitOps).
- Matthew Skelton and Manuel Pais, *Team Topologies*, and the key concepts at
  [teamtopologies.com/key-concepts](https://teamtopologies.com/key-concepts).
- CNCF TAG App Delivery: [Platforms White Paper](https://tag-app-delivery.cncf.io/whitepapers/platforms/)
  and [Platform Engineering Maturity Model](https://tag-app-delivery.cncf.io/whitepapers/platform-eng-maturity-model/).
- Spotify Engineering, "How We Use Golden Paths to Solve Fragmentation in Our Software
  Ecosystem" (2020).
- Backstage docs: [software catalog](https://backstage.io/docs/features/software-catalog/)
  and [software templates](https://backstage.io/docs/features/software-templates/).
- FedRAMP: [fedramp.gov](https://www.fedramp.gov/) and NIST SP 800-53 Rev. 5 (controls
  CM-3, RA-5, AC-2).
