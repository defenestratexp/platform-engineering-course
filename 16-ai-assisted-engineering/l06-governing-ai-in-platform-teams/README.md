# l06 Governing AI in platform teams: standards, review, measurement, cost and data

By the end you can run AI-assisted engineering as an organisation rather than one team
at a time: publish shared standards every repository and agent inherits, tier code by
risk and route review accordingly, find where AI speed is lost to queues, measure impact
honestly against a baseline, keep spend proportional to value, and keep regulated code
and data inside the boundary it belongs to.

## Why it matters on a platform team

l04 made one agent safe and covered how a single team adopts coding agents. At 400
services and dozens of teams, each with its own assistant, a different problem appears:
the same rule written forty slightly different ways, a dashboard of adoption numbers
nobody can act on, a review queue that doubled, a bill nobody budgeted, and code from a
regulated service pasted into whatever model a developer had open. None of that is
fixed inside one repository. It is the platform team's job because the platform team
owns what every repository inherits: the CI templates, the standards, the paved road
and the measurements.

## Concepts

### Org-level standards: write a rule once, enforce it everywhere

Per-repository rules files (l04) don't scale on their own: every team writes its own,
they drift apart, and the rules that should hold everywhere (how secrets are handled,
which licences are allowed, which code needs a person's sign-off) get copied
inconsistently or not at all.

Add a tier above them:

| Tier | Holds | Owned by |
|---|---|---|
| **0: organisation** | rules for every repository and every tool: the one approved secrets pattern, regulated-data handling, the allowed licence set, human sign-off on authentication and authorisation code | the platform or architecture team, in a central standards repository |
| **1: repository** | this service's invariants and commands | the service team |
| **2: directory** | rules for one area (a "supervised zone" notice in a payments directory) | the area's code owners |
| **3: element** | markers on individual types or functions ("locked", "regulated") | the code's authors |

The central standards are **imported read-only and pinned to a version** in each
repository, and the import is checked by the shared CI template that every pipeline
extends. A floating "latest" import means a standards change lands everywhere at once,
untested; a pinned one is upgraded by a bot pull request, like any dependency.

**Govern by stewardship, not committee.** If every team must agree to every change, the
standard stops moving and rots. A named team owns it, changes it on a fixed cadence,
gives breaking changes a migration window, and makes compliance the easy path: an
adoption dashboard, automated upgrade pull requests, and an escalation route for repos
below the baseline.

### A rules file is a probability; measure it

Code, contracts and tests can fail a build. A rules file can't: an edit to it just
merges, and nobody knows whether the agents follow it. Treat each important rule as a
hypothesis:

- **Adherence rate:** run a fixed set of small tasks many times and check the result
  with a deterministic detector ("does every new endpoint have an integration test?").
  A rule everyone believes in can turn out to be followed four times in ten.
- **Binding power:** adherence with the rule minus adherence without it. Near zero means
  the model does it anyway (or ignores it anyway), and the rule only costs context.
- **Decay:** adherence falls as the file grows (dilution), when a model is upgraded
  (drift: nothing changed in the file), or when two rules collide.

Then act: rewrite a weak rule so it names its trigger and required output, move it closer
to the code it governs, **promote** it to a check (a hook, an architecture test, a merge
gate) if it must always hold, or **delete** it if it binds nothing. Gate what must
always hold; evaluate what should usually hold. About ten trials per rule is enough to
tell 90% from 50%, not 95% from 90%, so set floors in coarse bands.

### Risk tiers: where agents may work, and how they are reviewed

Let the **cost of being wrong**, not the model's apparent ability, decide how much
autonomy an agent gets:

| Tier | Typical code | Agent use | Review |
|---|---|---|---|
| **free** | features, internal tools, tests, docs | normal | normal review; the author owns every line |
| **supervised** | payments, authorisation checks, data migrations | allowed, under extra rules | a named specialist reviews against a named risk class, not a general "looks fine" |
| **prohibited** | cryptographic primitives, token schemes, secret handling | not allowed; audited libraries only | changes to these paths are blocked for agent-assisted work |

To make tiers real, they need three things:

1. **Marking in the repository**: path prefixes in a policy file (as in this lesson's
   challenge), directory-level notices for the agents, and code-owner entries.
2. **Provenance**: knowing which changes were agent-assisted. Signals from weakest to
   strongest: a label or commit trailer (easy to forget or omit), the identity of a bot
   account (only covers that bot), the harness's own record of the session and its cost,
   and a signed build attestation that travels with the artifact. For protected paths,
   **unknown provenance counts as agent-assisted**, so a missing label can't bypass the
   rule.
3. **Routing in CI**: a required check that sends supervised changes to the specialist
   reviewers and fails agent-assisted changes to prohibited paths.

**Blended adoption metrics push AI into the wrong tiers.** "Share of commits written with
AI" rewards using it everywhere, including where it is prohibited. Report agent use per
tier: heavy in free, low and reviewed in supervised, zero in prohibited is the healthy
shape.

### A review policy for AI-assisted changes

Review is where AI speed meets human capacity, and it is the first thing to break:

- **Small changes only.** A reviewer can't hold a two-thousand-line change in their
  head, and a large, clean, confident diff gets *less* scrutiny than a small messy one.
  Cap change size per tier.
- **Two layers of automated review** (l05's adversarial reviewer, at org scale): a
  platform layer that applies the org standards, is version-pinned, blocks merges, and
  can't be changed by teams; and a team layer each team owns, which may be stricter than
  the platform's but never weaker.
- **Agents propose, people merge.** Agent accounts can push branches and open pull
  requests; merging needs green required checks and a human approval. Tests, CI
  definitions and policy files stay outside every agent's write scope.
- **Watch the review load.** Review hours per change and time waiting for review are
  health signals. A team whose agent output grew while review time per change shrank is
  probably rubber-stamping.

### The bottleneck moves to the organisation

AI shrinks the time spent writing code. It does nothing to the queues around it: the
security review that meets weekly, the ticket for a test database, the manual QA pass,
the release board. **Process cycle efficiency** (PCE) makes the effect visible:

```
PCE = touch time / lead time
before:  5 days of work in a 25-day lead time    PCE = 20%
after:   0.5 days of work, same queues           lead time = 20.5 days, PCE ≈ 2.4%
```

Coding became ten times faster; lead time improved by 18%. Speeding up a step that
isn't the constraint only piles up work in front of the constraint (the theory of
constraints, applied to delivery). Measure **time in each workflow state** over a few
months: if AI only shrank "in development", the next investment is the queues, by
turning each manual gate into an automated check that keeps the control (self-service
infrastructure, security scanning on every push, automated pre-deploy policy checks,
canary releases). Keep people for decisions someone must be accountable for; automate
carrying out decisions already made.

### Measuring impact without vanity metrics

Module 15's [l03](../../15-platform-engineering/l03-measuring-platforms/) covers DORA,
SPACE and Goodhart's law. Applied to AI-assisted work:

- **Activity metrics are dead.** Lines, commits, pull requests, story points and
  "suggestions accepted" stood in for human effort when effort was scarce. Generated
  code makes them free, so they measure generation, and anything you reward, a model
  optimises immediately.
- **Measure whether the structure holds while code is produced:**

  | Kind | Examples |
  |---|---|
  | leading (is the discipline in place?) | share of features with a spec before code; share of high-risk paths covered by a gate; rules files' size and adherence |
  | health (is it working?) | change failure rate; escaped defects; rework rate; architecture violations caught in CI vs in production |
  | efficiency | review hours per merged change; cost per accepted change; time spent planning vs debugging |

- **Decide the counting rules before you look.** Which changes are "AI-assisted"? What
  is a failure, and who caused it when one deploy shipped five changes? What counts as
  rework? Bots in or out? Each choice moves the result, and choosing after seeing the
  data is how a team finds the answer it wanted.
- **Compare like with like.** Agents are used more for some kinds of work than others.
  A blended comparison can say "AI-assisted changes fail three times as often" when the
  truth is "they fail about as often in ordinary code, and far more often in the
  payments path where they are also used most". Segment by risk tier (and by size, by
  team) before concluding anything. This is Simpson's paradox, and it is the usual way
  AI dashboards mislead.
- **Respect small numbers.** A rate from 17 deploys moves by six points with one more
  failure. Report the counts beside every rate.
- **Know what the data can't tell you.** Who chose to use an agent, and for what, is not
  random. A comparison of cohorts shows an association, not a cause; a controlled
  rollout (some teams first, the rest later, compared against their own baseline) gets
  closer.
- **Report team trends, not individuals**, and expect a dip before the improvement.

### Cost: usage-based, and growing unless governed

Agent work adds a cost that grows with use: every file read, every re-sent turn of
history and every retry is billed input. As the price per token falls, total spend
tends to *rise*, because more work clears the bar (the Jevons effect). So:

- **Habits first.** Short sessions (history is re-sent on every request), background
  loops only when deliberate (a five-minute loop is 288 requests a day whether anything
  changed or not), and sub-agents only when the task earns them.
- **Route by decision density.** Judgment work (diagnosis, decomposition, architectural
  review) goes to the strongest model; fully specified mechanical work goes to a
  cheaper one with a precise brief and a way to hand the task back up. Pin each tier to
  an exact model version in reviewed configuration.
- **Budget per task class, like an error budget**, and govern the aggregate spend, not
  the price per call.
- **Measure cost per accepted change**: all spend, including sessions that produced
  nothing merged, divided by changes that shipped and stayed shipped. Abandoned work is
  real cost; leaving it out flatters the numbers.

### Data boundaries in regulated environments

Everything placed in a model request leaves your systems for wherever the model runs.
l04 covered keeping secrets out of the context; at org level the question is *which
endpoints may see which code and data at all*:

- **Classify, then route.** Code and data under regulated or prohibited paths may only
  go to model endpoints authorised for that data: in the right boundary and region, with
  retention and training terms you can show an assessor. Some work goes to a model you
  run yourself, offline, accepting lower quality for zero egress.
- **Enforce in configuration, not memory.** An approved-tools list nobody checks is a
  wish. Route agent traffic through a gateway that knows the endpoint allowlist, block
  egress to anything else from build and agent environments, and make the repository
  markings (the tiers above) drive which endpoint a session may use.
- **Keep the record.** Which model version saw what, under whose session, for which
  change: the same audit-and-accountability evidence as any other privileged action.
  With provenance recorded, "did a qualified human review this regulated change?" is
  answerable from history alone.

### The policy itself

Write the result down as a short, versioned policy, owned by the platform team and
enforced by the CI template where it can be:

- a **decision per tier** (expand, continue, restrict, prohibit), each with the
  **evidence** it rests on;
- the **review policy** per tier;
- the **measures** you will track (outcomes, with counts and baselines);
- **cost controls** and **data boundaries**;
- the **violations** found, and what happens to them;
- a **date to revisit**: models, tools and your own data change, and a policy that is
  never re-examined becomes either too loose or too strict.

## Try it

After `./setup.sh` in `challenge/`, get a feel for the data with `jq` before you write
any Go:

```bash
cd challenge/work
jq '[.[] | select(.author | endswith("[bot]"))] | length' data/prs.json      # 8 bot PRs
jq -r '.[] | select(.merged == null) | [.id, .author, .ai_cost_usd] | @tsv' data/prs.json
jq '[.[] | select(.rollback_of != "")] | length' data/deploys.json            # rollbacks
jq -r 'group_by(.severity)[] | [.[0].severity, length] | @tsv' data/incidents.json
```

The second command lists work that cost money and shipped nothing. The last one shows
how many incidents your failure rule will ignore. Then do the PCE arithmetic above for
a team you know: how long did your last feature take from "agreed" to "in production",
and how much of that was someone working on it?

## Common mistakes

- **One blended number.** "AI-assisted vs not", across all code, mixes tiers with very
  different risk and usage; segment first.
- **Counting rules chosen after the result.** Decide bot exclusion, failure attribution
  and the rework window up front, and write them down.
- **Trusting labels alone.** People forget them; agents don't add them. Combine signals,
  and treat unknown provenance as agent-assisted where it matters.
- **Leaving abandoned work out of cost.** Only merged changes look cheap.
- **Floating standards.** An org rules import that tracks "latest" changes every repo at
  once, untested.
- **A policy with no revisit date**, or one owned by a committee.
- **Speeding up coding and calling it done.** If the queues are unchanged, lead time
  barely moves.

## AWS ↔ GCP

Both clouds offer hosted model endpoints that run inside your own account or project
and region, reachable over private networking (AWS PrivateLink; GCP Private Service
Connect) and controlled with the usual IAM and organisation policies, with calls
recorded in the audit log (CloudTrail; Cloud Audit Logs). For regulated workloads, check
which model endpoints are authorised in the boundary you need (for example, the
government regions) before routing data to them, and restrict model access with
service-control or organisation policies rather than documentation.

## Check yourself

1. Why import the org standards at a pinned version, and how do upgrades then reach
   400 repositories?
2. A rule in the rules file has 85% adherence with it and 83% without it. What do you
   do with it?
3. Coding time per feature dropped from 4 days to 1. Lead time went from 30 days to 27.
   What is the next thing to measure?
4. The blended change failure rate for AI-assisted changes is 30% against 11% for the
   rest. What do you check before recommending anything?
5. Why does cost per accepted change include sessions that produced no merged change?
6. A team says its engineers never paste regulated code into a model. How would you
   make that true by construction rather than by trust?

<details>
<summary>Answers</summary>

1. So a standards change is reviewed and rolled out deliberately, not applied
   everywhere at once by a floating reference. Upgrades arrive as automated pull
   requests that bump the pinned version, run each repository's checks, and are merged
   like any dependency update, with a migration window for breaking changes.
2. Its binding power is about two points: the model behaves the same without it. Delete
   it (it costs context and attention on every request) or, if the behaviour must
   always hold, promote it to a deterministic check instead of hoping a rewrite helps.
3. Time in each workflow state. Coding (touch time) shrank, but almost all of the lead
   time is waiting: review, security, environments, release approval. PCE fell; the
   constraint is the queues, which is where the next investment goes.
4. Segment it: by risk tier, by change size, by team. Check the counts behind each rate,
   the counting rules (bots, failure attribution, what counts as AI-assisted), and
   whether AI use is concentrated in riskier code. The blended gap may come from one
   tier, and the decision should be per tier.
5. Because the spend was real. Leaving abandoned sessions out shows only the cost of the
   successes and makes agent work look cheaper than it is; including them shows what an
   accepted change actually costs.
6. Mark regulated paths in the repository; route all agent traffic through a gateway
   that allows only endpoints authorised for that data; block other model endpoints by
   egress policy in agent and build environments; make CI fail agent-assisted changes
   to prohibited paths; and keep a record of which endpoint and model saw which change.

</details>

## Further reading

- *Vibe Coding Architecture at Scale* (Isberg), as numbered in the reading notes:
  section 27 (ch. 11c, org scale: tier-0 standards in a pinned, imported repository, the
  two-layer reviewer, stewardship, leadership metrics), section 28 (ch. 11d, the
  organisational bottleneck, time in state, process cycle efficiency, the autonomy
  budget), section 29 (ch. 11e, measuring: leading, health and efficiency metrics, and
  anti-metrics), section 10 (ch. 3f, evals for rules files: adherence, binding power,
  decay), section 26 (ch. 11b, risk tiers and metrics per tier), section 46 (ch. 21,
  provenance and failing safe on unknown provenance), section 7 (ch. 3c, the token
  economy and budgets), section 50 (ch. 23b, routing work by decision density, budgets
  per task class, the Jevons warning).
- *The AI-Powered Developer* (Crocker): ch. 1 (proprietary code sent as context is a
  data-handling decision), ch. 8 (threat modelling and security reviews with and of
  AI-assisted work), ch. 9 (running a model locally for privacy and cost).
- DORA: [the four key metrics](https://dora.dev/guides/dora-metrics-four-keys/) and
  rework rate; Forsgren et al., "The SPACE of Developer Productivity" (ACM Queue, 2021).
- Goldratt, *The Goal*, for the theory of constraints.
- NIST SP 800-53, AU (audit and accountability) and SA (system and services
  acquisition) families, for what an assessor asks about tools that process regulated
  data.
- [SLSA](https://slsa.dev/) build provenance, for attestations that record how an
  artifact was produced.
