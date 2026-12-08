# l04 The first 90 days: ramping on a large platform as a staff engineer

By the end you can read an unfamiliar platform from its artefacts (catalog, repos, alerts,
runbooks, incidents), build a dependency map you can defend, find the gaps that will hurt
the next on-call, pick small high-leverage wins, write a first RFC, and be ready for your
first primary on-call shift.

## Why it matters on a platform team

A staff engineer is hired to change how a platform works, but nobody trusts changes from
someone who doesn't understand the current system. The first three months decide which way
that goes. Engineers who spend them shipping a big idea usually ship the wrong one; engineers
who spend them only reading never earn the credit to change anything. The pattern that
works is in between: learn the system from its evidence, fix small things that matter to the
people on call, and bring one well-argued proposal at the end.

## Concepts

### Read the system, not the slides

Every platform has an official story (architecture diagrams, the onboarding deck) and the
truth, which is in its artefacts. Read the artefacts, in roughly this order:

1. **The service catalog**: what exists, who owns it, what tier it is. Note what's
   missing: services with no owner, no tier, no on-call channel.
2. **Dashboards and SLOs**: what the teams think matters. A tier-1 service with no SLO
   tells you something.
3. **Incident history**: the last two quarters of postmortems. This is the most valuable
   reading you will do. Look for repeats (the same component, the same class of failure),
   for "time to find the right dashboard" in timelines, and for action items that never
   closed.
4. **Alerts and runbooks**: which alerts page, which have runbooks, and whether those
   runbooks would actually help at 3 a.m. An alert without a runbook is a decision deferred
   to the least-rested person in the company.
5. **Infrastructure as code** (Terraform) and **deployment config** (Argo CD applications,
   Helm values): what actually runs, where, and what it depends on. Diff it against the
   catalog and the diagrams.
6. **Recent changes**: the last few months of merged pull requests in the platform repos.
   They show what the team is working on, what's hard, and who reviews what.

### Build a map

From those artefacts, build a dependency map: each application, the infrastructure it
needs (clusters, databases, caches, queues, buckets), and what *that* depends on (a
database on a network, a cluster in a VPC). Transitive dependencies matter: a change to a
shared network module is a change to every service behind it.

The map is valuable for what it shows *beyond* the edges:

- **Unmanaged dependencies**: things the apps need that no code creates. A hand-built
  search cluster or an SMTP relay somebody set up once is a single point of failure with no
  history, no review and probably no backups.
- **Orphans**: infrastructure no running application uses. It costs money, carries
  security risk (an unpatched database is still a database) and confuses the next person.
  Archived applications that still reference it are a classic way for orphans to look alive.
- **Concentration**: one database, cache or topic that many tier-1 services depend on. That's
  where the next big outage comes from, and where an SLO and a runbook matter most.

Write the map down and have each owning team confirm their part. The review conversations
are how you meet the people and learn what the files don't say.

### Find the gaps that hurt on call

The cheapest reliability win on most platforms is the on-call experience. Cross-reference
three sources:

- every **alert** and its runbook link;
- whether that **runbook** exists and is usable (does it say how to diagnose and how to
  mitigate, or is it a TODO?);
- the **incidents** each alert was part of, and how long they lasted.

Rank the alerts without usable runbooks by the incident time they were involved in. That
ranking, not alphabetical order or gut feel, decides which runbooks you write first. Note
also how *counting* incidents and *summing* their impact can rank differently: three short
incidents may cost less than one long one.

### High-leverage small wins

In the first month, look for changes that are small, safe, visible to the people who run
the platform, and that teach you the system while you make them:

- write the runbook for the alert that caused the longest recent incident;
- add the missing runbook links and owner labels to alerts;
- delete an orphaned resource (after the owner agrees in writing);
- fix a flaky pipeline step everyone retries by hand;
- add the graph the last postmortem said the on-call couldn't find.

Each one should come with evidence (the incident, the file, the cost) so it's obviously
worth doing. Avoid in the first month: re-architecting, changing tools, and anything that
needs every team to change at once.

### Earning trust

Trust comes from being right about small things, being reliable about what you said you'd
do, and making other people's work easier. Concretely:

- **Ask before you judge.** The odd design probably had a reason. "Why is it like this?" is a
  question; "this is wrong" is a conclusion you haven't earned yet.
- **Credit the history.** The people who built it are your users and your reviewers.
- **Close loops.** If you said you'd look at something, report back, even to say you were
  wrong.
- **Do on-call well.** Nothing earns a platform team's trust faster than a good on-call
  shift and a useful postmortem.

### The first RFC

By day 60 to 90 you should have one proposal worth making: usually the fix for the
pattern behind several incidents. A good RFC (request for comments) has:

1. **Problem**, with evidence: the incidents, the minutes, the cost, the toil.
2. **Goals and non-goals**: what success looks like, and what you are deliberately not
   solving.
3. **Options considered**, including doing nothing, with trade-offs.
4. **The proposal**, with its failure modes and how it will be measured.
5. **Rollout and rollback**: phases, exit criteria, the way back (lesson
   [l03](../l03-system-design-for-platforms/)).
6. **Open questions** and who needs to review it.

Share a draft early with the people most affected. An RFC that surprises its reviewers at
the review meeting is already in trouble.

### The 30/60/90 plan

- **Days 1-30: learn.** Access, catalog, incidents, the map, shadow on-call, meet every
  owning team. Deliverable: the map and a list of risks, confirmed with the owners.
  Measure: the owners agree it is right.
- **Days 31-60: contribute.** Small wins, the most valuable runbooks, reverse-shadow on
  call (you lead, someone experienced watches). Deliverable: runbooks tested in a game day,
  an RFC draft. Measure: the next incident on those alerts is handled from the runbook.
- **Days 61-90: lead.** Primary on-call, the RFC through review, its first phase shipped.
  Measure: something users or on-call engineers feel, such as fewer pages, shorter
  incidents, or fewer users affected.

Every goal needs a measure, or you will not know at day 90 whether you achieved it.

### On-call readiness checklist

Before your first primary shift:

- access to everything you would need at 3 a.m., tested from the device you will use
  (clusters, cloud console, GitOps UI, dashboards, logs, the paging app);
- a test page received and acknowledged;
- every runbook read, and the top ones exercised in a non-production environment;
- the escalation path and owner for every tier-1 service;
- a change rolled back through Git, so you know exactly how long it takes;
- you know where the key graphs are, without searching.

## Try it

Do the map for a system you know (your home lab, a previous job's platform from memory, or
this course's own challenges): list five applications, the infrastructure each needs, and
mark anything not created by code. Then take the last three incidents you were part of and
ask, for each alert involved, whether a runbook existed that would have helped. Expect to
find at least one unmanaged dependency and one alert nobody could act on.

## Common mistakes

- **Proposing the big change in week three.** You'll propose the change you already knew
  from your last job, not the one this platform needs.
- **Reading the diagrams and not the incidents.** Diagrams show intent; incidents show
  behaviour.
- **Ranking by gut feel.** Rank runbook gaps and risks by evidence (minutes, frequency,
  blast radius), and show the ranking.
- **Deleting "unused" infrastructure without asking.** "Unused" by the deployed apps is a
  hypothesis; a cron job on a laptop may still read that database. Confirm with the owner.
- **A plan without measures.** "Improve reliability" can't be checked at day 90.
- **Skipping on-call shadowing** because you've done on-call before. This platform's
  failure modes, tools and people are new.

## Check yourself

1. Why read incident history before architecture diagrams?
2. An archived Argo CD application still references a database. Is the database in use?
   What do you check before proposing to delete it?
3. Two alerts lack runbooks. One was in three incidents totalling 40 minutes; the other in
   one incident of 90 minutes. Which runbook do you write first, and what would change your
   mind?
4. What makes a first-month win "high leverage"?
5. What goes in an RFC's problem section, and why does it come first?

<details>
<summary>Answers</summary>

1. Diagrams show how the system was meant to work; incidents show how it actually fails,
   which parts are fragile, and where the on-call struggles. That's where both risk and
   quick wins are.
2. Not by the deployed applications, since archived ones aren't synced. Before proposing
   deletion: check the database's own connection metrics and audit logs over a few weeks,
   ask the owning team, and look for jobs outside Argo CD (cron jobs, warehouse loaders)
   that might read it. Snapshot it before removal.
3. The 90-minute one, by impact. You'd reconsider if the 40-minute alert's incidents are
   growing in frequency, involve a tier-1 service, or if the 90-minute incident's root cause
   has since been removed.
4. Small and safe to make, visible to the people running the platform, backed by evidence
   (an incident, a cost), and teaching you part of the system while you do it.
5. The problem with evidence: the incidents, minutes, cost or toil it causes. It comes first
   because reviewers must agree there is a problem worth solving before any solution can be
   judged, and because the evidence sets the measure of success.

</details>

## Further reading

- *Cracking the Kubernetes Interview* (Vedmich, Dovnar): ch 17 (telling the story of an
  incident and its follow-up, STAR answers with measurable results), ch 18 (the authors'
  interview stories: what senior interviewers listen for).
- *Site Reliability Engineering* (Google): ch 28, "Accelerating SREs to On-Call and Beyond",
  and ch 15, "Postmortem Culture: Learning from Failure", free at
  [sre.google/sre-book](https://sre.google/sre-book/accelerating-sre-on-call/).
- *The Site Reliability Workbook* (Google): ch 9, "Incident Response", and ch 10,
  "Postmortem Culture".
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 9 (the assessment
  ledger, ADRs, choosing which debt to pay).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 14 (assessing
  an existing platform: current and target state, red flags).
- Course lessons: [12/l04](../../12-observability/l04-incident-response/),
  [15/l01](../../15-platform-engineering/l01-platform-as-a-product/),
  [15/l04](../../15-platform-engineering/l04-anti-patterns-and-tech-debt/).
