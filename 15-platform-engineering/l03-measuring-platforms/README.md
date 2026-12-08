# l03 Measuring platforms: DORA, SPACE, developer experience and honest numbers

By the end you can define the DORA delivery metrics precisely enough to compute them from
raw events, explain what SPACE and developer-experience surveys add, choose adoption,
satisfaction, cost and toil measures for a platform, and spot the metrics that look good
on a slide while the platform gets worse.

## Why it matters on a platform team

A platform team's budget is renewed because someone believes it made engineering better.
"Developers seem happier" does not survive a budget review; "median lead time for the 60
services on the golden path fell from 4 days to 9 hours while change failure rate held"
does. Numbers also decide the roadmap (l01) and tell you when a capability has failed.
But every metric that is used to judge people gets gamed, so the Staff engineer's job is
both to measure and to keep the measures honest.

## Concepts

### What to measure, from the top down

*Effective Platform Engineering* (ch 10) describes a ladder that is a good test for any
proposed metric: platform **capabilities** lead to **adoption**, adoption to
**productivity** (delivery speed), productivity to **quality** (fewer incidents and
defects), and quality to **business results**. A metric is useful if you can say which rung
it sits on and how it connects to the next. "Number of Backstage templates" sits on no rung
at all.

Two kinds of measures work together:

- **System measures** come from tools: deploy logs, Git, the incident tracker, the
  service catalog, cloud bills. They are cheap to collect continuously, precise, and blind
  to *why*.
- **Perceptual measures** come from people: surveys, interviews, office hours. They are
  slower and noisier, and they are the only way to learn that builds are fast but the
  docs are unusable, or that a team is quietly avoiding the golden path.

### The DORA metrics

DORA (DevOps Research and Assessment, now part of Google Cloud) found over a decade of
surveys that a small set of delivery measures predicts organisational performance, and
that speed and stability go together rather than trading off. The current set:

| Metric | Measures | Question it answers |
|---|---|---|
| **Change lead time** | time from commit to running in production | how fast does a change reach users? |
| **Deployment frequency** | production deploys per unit of time | how often do we ship? |
| **Change failure rate** | share of deploys that cause a failure in production (rollback, hotfix, incident) | how often does shipping hurt? |
| **Failed deployment recovery time** | time to restore service after a failed deploy | how fast do we recover? |
| **Rework rate** | share of deploys that are unplanned fixes for production problems | how much of our shipping is cleaning up? |

The first three plus recovery time are the classic "four keys" (recovery time was called
MTTR). DORA's 2024 report regrouped them into **throughput** (lead time, deployment
frequency, recovery time) and **instability** (change failure rate, rework rate). A
**reliability** measure (meeting your SLOs, module
[12/l02](../../12-observability/l02-alerting-and-slos/)) sits beside them as an operational
outcome.

The definitions sound obvious until you implement them. Every one hides decisions:

- **Which deploys count?** Production only. Failed deploys that never served traffic? A
  rollback is a deploy of old code, not a change; counting it inflates frequency exactly
  when things go wrong.
- **Lead time from when?** First commit, last commit, PR opened, PR merged? DORA uses commit
  to production. A commit that rides in three deploys (failed, retried, redeployed)
  reached users once: at its *first* successful deploy.
- **What is a failure?** A rollback, a hotfix, an incident linked to the deploy. You need a
  link from incident to deploy, which most incident tools don't capture unless the
  platform makes it easy.
- **Medians, not means.** Delivery times are long-tailed; one deploy that waited over a
  holiday drags a mean for weeks. Report the median and look at the tail separately.
- **Time zones.** Commit timestamps carry the author's offset. A deploy at 23:30 local
  time on the last day of the month may be in next month in UTC. Normalise every instant
  before comparing.

Which is why the challenge makes you write the definitions down and then code them.

### Leading and lagging indicators

DORA metrics are **lagging**: they tell you about last month. Pair each with something you
can act on sooner. For lead time, time per pipeline stage (where is the wait: build, test,
approval?). For deployment frequency, the share of deploys that are fully automated. For
change failure rate, the share of changes with tests, or the rollback rate in staging. For
recovery time, **time to detect** (until the team that can fix it is engaged) and time to
acknowledge.

A platform-specific one from *Effective Platform Engineering* (ch 3): **deployment time**,
how long the golden-path pipeline takes from push to production for a reference service.
It measures what the platform controls; raw deployment frequency mostly measures team
behaviour.

### SPACE and developer experience

**SPACE** (Forsgren, Storey, Maddila, Zimmermann, Houck, Butler, 2021) is a framework for
choosing productivity measures, not a metric. Its five dimensions are **S**atisfaction and
well-being, **P**erformance (outcomes), **A**ctivity (counts of actions), **C**ommunication
and collaboration, and **E**fficiency and flow. The rules that make it useful: measure at
least three dimensions, include at least one perceptual measure, and never use activity
counts (commits, PRs, lines) alone, and never per individual.

The **DevEx** framework (Noda, Storey, Forsgren, Greiler, 2023) narrows the developer side
to three things a platform can actually move: **feedback loops** (how fast tools and people
respond), **cognitive load** (l01), and **flow state** (uninterrupted focus). Each gets a
perceptual measure ("how often are you blocked waiting for a build?") and a system measure
(build time p90).

### Surveys that work

A developer survey is a product instrument; run it like one:

- **Same questions, regular cadence** (quarterly is common), so you get trends. Change
  questions rarely, and say when you do.
- **Short:** 10 to 20 questions, 1-5 scales on specific areas (environments, CI,
  databases, docs) plus one or two free-text questions. Long surveys get abandoned.
- **Anonymous, reported by team only above a minimum size** (five respondents is a common
  floor), or people stop being honest.
- **Report response rate.** A 15% response rate measures the people with opinions.
- **Close the loop visibly:** publish what you heard and what changed on the roadmap
  because of it. The second survey's response rate depends on the first one's follow-up.
- **Combine with telemetry.** "CI is slow" (survey) plus build p90 by repo (system) tells
  you where.

### Adoption, satisfaction, cost and toil

- **Adoption:** the share of services or teams on each capability, weighted by what matters
  (production services, not experiments). Track it against a migration plan, and read it
  with its life cycle in mind: onboarding requests rise then fall; support tickets rise with
  users and should fall as self-service matures, so a drop can mean good docs or no users.
  Drill [p8](../drills/p8-adoption-report/) builds an adoption report from usage logs.
- **Time to first deploy:** from "new team or new service" to running in production, for a
  standard reference service. Onboarding time is one of the clearest platform outcomes.
- **Satisfaction:** a CSAT-style score per capability, from the survey. NPS-style questions
  are popular and weak for internal products (users can't choose another vendor).
- **Cost per team:** showback (report costs to teams) or chargeback (bill them), from
  labels on workloads plus a price per unit. Pair with a unit cost (cost per request, per
  deploy, per active service) so growth doesn't look like waste. l04 goes deeper.
- **Toil:** manual, repetitive, automatable work that scales with the size of the system
  and leaves nothing lasting behind (Google SRE's definition). Measure it from tickets and
  on-call logs (hours, by category), set a budget (SRE's common cap is 50% of a team's
  time), and treat a breach as a signal to automate, not to hire. A half-automated job
  someone has to kick off by hand is still toil.

### Vanity metrics and Goodhart's law

**Goodhart's law:** when a measure becomes a target, it stops being a good measure. Every
delivery metric has a cheap way to improve it:

| Metric | Gamed by | Counter-measure |
|---|---|---|
| Deployment frequency | splitting deploys, redeploying unchanged code | count changes shipped, pair with lead time |
| Lead time | squashing history, committing just before deploy | measure from first commit of the change or PR opened |
| Change failure rate | not linking incidents to deploys, calling rollbacks "config changes" | make the link automatic in the platform |
| Recovery time | closing incidents early, reopening as new ones | measure from user impact (SLO data), audit reopenings |
| Adoption | mandates, counting services that only have a catalog entry | measure actual use (deploys through the path), plus satisfaction |

Some numbers are **vanity metrics**: they only go up and decide nothing (portal page views,
templates published, YAML lines generated). Ask of any metric: what decision would change
if it moved? If none, drop it.

Defences that work in practice: use metrics at team or system level, never for individual
performance; always show paired metrics (speed next to stability, adoption next to
satisfaction); look at trends and distributions rather than single numbers; and keep
asking people.

## Try it

From `challenge/`, after `./setup.sh`:

```bash
head -3 sample/deploys.jsonl
python3 -c '
import json
for line in open("sample/deploys.jsonl"):
    d = json.loads(line)
    print(d["id"], d["env"], d["kind"], d["status"], d["time"], d["commits"])'
```

Count the deploys that are production changes, the first definition you have to get right:

```bash
python3 -c '
import json
ds = [json.loads(l) for l in open("sample/deploys.jsonl") if l.strip()]
print(sum(1 for d in ds if d["env"] == "prod" and d["status"] == "succeeded" and d["kind"] != "rollback"))'
```

Expect 3. See why string comparison of timestamps is wrong:

```bash
python3 -c '
from datetime import datetime, timezone
a = "2026-10-31T23:30:00-07:00"
print(a < "2026-11-01", datetime.fromisoformat(a).astimezone(timezone.utc))'
```

The string sorts before November; the instant is in November.

## Common mistakes

- **Counting rollbacks as deploys.** Frequency goes up during an outage.
- **Lead time from every deploy a commit appears in.** A commit retried or redeployed is
  counted two or three times, and its later deploys make it look slow.
- **Comparing timestamps as strings, or parsing them without their offset.** Off by up to
  14 hours at the window edges.
- **Not deduplicating.** Log pipelines deliver at least once; duplicates inflate every
  count.
- **Mean instead of median.** One slow outlier dominates.
- **A dashboard of one metric.** Deployment frequency on its own invites splitting deploys;
  show it with change failure rate.
- **Measuring individuals.** The fastest way to make every metric lie.

## Check yourself

1. Why are speed and stability metrics reported together, and what pattern would you
   expect for a team that is gaming deployment frequency?
2. A commit is in a failed deploy on Monday, a successful deploy on Tuesday and a redeploy
   on Wednesday. Which deploy ends its lead time, and why?
3. Name the five SPACE dimensions, and say why activity counts should never stand alone.
4. Support tickets for the platform dropped 40% this quarter. Give two opposite
   explanations, and say what you'd check to tell them apart.
5. What makes work "toil", and why is a script someone must run by hand every morning
   still toil?
6. Your director wants "platform adoption" as a quarterly OKR. What do you propose to
   measure, and what do you put next to it?

<details>
<summary>Answers</summary>

1. Because either can be improved at the other's expense, and the research shows healthy
   teams improve both. A team gaming frequency shows frequency up while lead time per change
   and the number of changes shipped stay flat, and often change failure rate rises.
2. Tuesday's: it is the first *successful* production deploy containing the commit, the
   moment users got it. Monday's failed and Wednesday's is a redeploy of something already
   live.
3. Satisfaction and well-being, performance, activity, communication and collaboration,
   efficiency and flow. Activity (commits, PRs) rewards volume over value and is trivially
   gamed; it only means something alongside outcome and perceptual measures.
4. Self-service and docs got better (good), or teams stopped using the platform (bad).
   Check adoption and usage (deploys through the golden path) and the survey: if usage held
   or rose while tickets fell, it's the good one.
5. Manual, repetitive, automatable, tactical, without lasting value, and growing with the
   system. A script that needs a human to start it still consumes a person every day and
   fails when they're away; only the typing was automated.
6. Share of production services that deploy through the golden path (actual use, not
   catalog entries), next to satisfaction for that path from the survey and change lead
   time for adopters vs non-adopters. Mandated adoption with falling satisfaction is a
   warning, not a win.

</details>

## Further reading

- *Effective Platform Engineering* (Oliver, Cheneweth, Chankramath, Alvarez): ch 3
  (success measures, value modelling, cognitive load, DORA with platform twists: deployment
  time, MTTD, change failure rate by environment), ch 10 (the value ladder, leading
  indicators for each DORA metric, feedback channels).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 2 (adoption KPIs
  over the life cycle; DORA, SPACE and DevEx; cost per change), ch 6 (DORA metrics from CI/CD
  data into Prometheus), ch 9 (toil, SLOs on toil, adoption data exposing failed
  components).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 1 (the DORA
  metrics as evidence of culture change), ch 10 (purpose-driven metrics vs metric dumping).
- DORA: [dora.dev/guides/dora-metrics](https://dora.dev/guides/dora-metrics/) and the
  annual *Accelerate State of DevOps* reports; Forsgren, Humble, Kim, *Accelerate* (2018).
- Forsgren et al., "The SPACE of Developer Productivity", *ACM Queue* 19(1), 2021.
- Noda, Storey, Forsgren, Greiler, "DevEx: What Actually Drives Productivity", *ACM Queue*
  21(2), 2023.
- Google, *Site Reliability Engineering*, ch 5 "Eliminating Toil", free at
  [sre.google/sre-book](https://sre.google/sre-book/eliminating-toil/).
- CNCF [Platform Engineering Maturity Model](https://tag-app-delivery.cncf.io/whitepapers/platform-eng-maturity-model/):
  the Measurement aspect.
