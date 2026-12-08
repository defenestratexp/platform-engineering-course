# l04 Incident response: stop the bleeding, then fix it, then learn from it

By the end you can run an incident: take a role, set a severity, keep a timeline, mitigate
before you diagnose, communicate on a cadence, hand back a stable system, and write a
blameless postmortem with contributing factors and owned action items.

This lesson puts [f10 The troubleshooting method](../../00-fundamentals/f10-troubleshooting-method/)
under time pressure. It assumes that method and doesn't repeat it.

## Why it matters on a platform team

Platform engineers are on call for the shared pieces (clusters, networking, the CI/CD
system, the observability stack) and are pulled into other teams' incidents because they
know the platform. In the first minutes of an incident, process matters more than
brilliance: someone has to be in charge, users have to be told something, and the
system has to stop hurting before anyone works out why. Teams that get this right have
short, boring incidents and useful postmortems. Teams that don't have long ones, the same
outage twice, and an on-call rotation nobody wants to join.

## Concepts

### What counts as an incident

An **incident** is an unplanned event that degrades a service for its users, or threatens
to, and needs a coordinated response. Declaring one early is cheap; declaring one late is
expensive. A good rule: if you've been working an alert for 15 minutes without a clear path,
if more than one team is involved, or if customers can see it, declare. Downgrading an
incident costs nothing; nobody gets blamed for one that turned out to be small.

### Severity levels

Severity sets the urgency, who gets pulled in and how often you communicate. Every company
defines its own; a typical scale:

| Severity | Meaning | Response |
|---|---|---|
| SEV-1 | critical: a core user journey down for most users, data loss, security breach | all hands now, executives informed, status page updated, updates every 15-30 min |
| SEV-2 | major: a core journey degraded, or down for a subset (one region, one tier) | on-call plus owning team now, status page if customers notice, updates every 30-60 min |
| SEV-3 | minor: a non-core feature broken, a workaround exists | owning team in working hours |
| SEV-4 | no user impact yet: a risk (a certificate about to expire, a failing backup) | ticket |

Tie the levels to **impact**, not to cause or to how hard the fix looks, and to SLOs where
you have them: "burning error budget at a rate that empties it in hours" is a good SEV-2
trigger. Severity can change as you learn more; say so when it does.

### Roles

For anything beyond a one-person fix, split the work. The incident command model (from
emergency services, adapted for software by Google SRE and others) separates:

- **Incident commander (IC):** owns the incident, not the keyboard. Sets the severity,
  assigns roles, decides (roll back or not, escalate or not), keeps everyone on one plan,
  and declares when it is over. The IC delegates; an IC who starts debugging stops
  commanding.
- **Operations lead (ops):** the hands. Investigates and changes the system, and is the
  only one doing so, which prevents two people "fixing" the same thing in different ways.
  Large incidents have several ops people, each with an assigned area.
- **Communications lead (comms):** keeps stakeholders, support and the status page informed
  on a regular cadence, and keeps them out of the working channel.
- **Scribe** (often the IC or comms in small incidents): keeps the **timeline**: what was
  seen, what was decided, what was changed, with times. Write it as you go; reconstructing
  it from memory the next day is slow and wrong.

In a small team one person may hold several roles, but the roles still exist: say out loud
which hat you have on. **Hand over** explicitly ("I'm handing IC to Sam; current state is
..."), especially across time zones and long incidents.

### The response loop under pressure

The troubleshooting method still applies, with one change in priority: **mitigate first,
diagnose second**. Users don't care why it's broken; they care that it stops. Mitigations
are actions that restore service without understanding the cause:

- **Roll back** the most recent change. Most incidents follow a change (a deploy, a config
  push, a feature flag, an infrastructure apply), so "what changed?" is the first question
  and reverting it is the first move, even before you are sure it is the cause. It is
  usually safe and reversible.
- **Fail over** or drain traffic away from a bad region, zone or cluster.
- **Turn off** a feature flag; **shed load** (rate limit, disable expensive features).
- **Scale out**, when the problem really is capacity. Scaling a crash-looping or
  misconfigured service only gives you more broken copies.

A loop to run, out loud:

1. **Assess impact.** Who is affected, how much, since when? Set the severity.
2. **What changed?** Deploy history (`kubectl rollout history`, the CD system), config,
   infrastructure, dependencies, traffic.
3. **Mitigate.** Pick the safest action that could restore service; say what you expect to
   see; do it; check it worked (the user-facing symptom, not just "pods are running").
4. **Re-assess.** Layered faults are common: the first mitigation may uncover a second
   problem. If the symptom is still there, the loop starts again.
5. **Stabilise, then fix.** With users safe, find the actual cause and ship a real fix,
   at normal speed with normal review. The fix is often "the change we rolled back, done
   correctly".

Avoid making the incident worse: one change at a time, announced before it is made; no
heroics in production without the IC agreeing; and don't delete evidence (a crashed pod's
logs, a node you're about to replace) before someone has looked at it.

### Communication cadence

Silence during an incident is read as "nobody's on it". Post updates on a fixed rhythm
(every 30 minutes for a SEV-2 is common), even when there is nothing new. A useful update
has four parts:

```
[SEV-2] Orders: customers cannot place orders. Impact: all order requests failing since 10:01 UTC.
Status: a release at 10:01 is the likely trigger; rolling it back now.
Next: confirm recovery, then find which part of the release caused it.
Next update: 10:45 UTC or sooner.
```

Internal updates go to the incident channel; customer-facing ones go to the status page,
written by comms, without internal jargon or speculation about causes.

### Ending the incident

Declare it over when the user-facing symptom is gone **and** has stayed gone for a while
(watch the SLI, not just pod status). Record the end time, open the follow-up tickets you
already know about, and schedule the postmortem while memories are fresh, usually within a
few working days.

### Blameless postmortems

A **postmortem** (or incident review) is a written account of what happened, why, and what
will change. Its purpose is learning, so it is **blameless**: it assumes everyone acted
reasonably given what they knew at the time, and it asks what about the system (tooling,
process, defaults, documentation) made the mistake possible and its effects large. "The
engineer pushed a bad config" ends the inquiry; "the pipeline accepted a config that could
never work, and nothing tested it before 100% rollout" produces action items. Blame also
teaches people to hide mistakes, which destroys the information postmortems need.

A useful structure:

- **Summary:** two or three sentences anyone in the company can read.
- **Impact:** quantified. Duration, fraction of requests or users affected, error budget
  consumed, money or data if relevant.
- **Detection:** how and when you found out, and how long after the start.
- **Timeline:** times (UTC) and events: the trigger, detection, each action, recovery.
- **Root cause and contributing factors:** in complex systems there is rarely one cause.
  List the factors that made the incident possible, made it bigger, or made it last
  longer: the trigger, the missing safeguard, the misleading dashboard, the slow
  rollback. "Five whys" is a tool for digging, not a rule that there is exactly one chain.
- **What went well, what went wrong, where we got lucky.** Luck is a risk you haven't
  fixed yet.
- **Action items:** each specific, with an **owner** and a due date, and typed by what it
  does: **prevent** (this can't happen again), **detect** (we'd notice sooner),
  **mitigate** (it would hurt less or be shorter). Few, real items beat a long wishlist;
  track them like any other work and review completion.

### On-call health

Incident response depends on rested, willing people. Keep rotations large enough that
nobody is on call more than about one week in four or five; cap pages per shift and fix
the noisy alerts (l02); give people time off after a bad night; pair new people with
experienced ones before they hold the pager alone; and make escalation normal, never a
failure. Track pages, incidents and time-to-mitigate per rotation, and treat a rising trend
as a reliability problem in its own right.

## Try it

On the `practice` cluster, practise the mitigation moves the challenge needs, in a scratch
namespace:

```bash
kubectl create namespace scratch-l04
kubectl -n scratch-l04 create deployment web --image=nginx:1.27-alpine --replicas=2
kubectl -n scratch-l04 annotate deployment web kubernetes.io/change-cause="v1: initial"
kubectl -n scratch-l04 set image deployment/web nginx=nginx:does-not-exist
kubectl -n scratch-l04 annotate deployment web kubernetes.io/change-cause="v2: bad tag" --overwrite
kubectl -n scratch-l04 rollout status deployment/web --timeout=20s   # times out: why?
kubectl -n scratch-l04 rollout history deployment/web
kubectl -n scratch-l04 rollout history deployment/web --revision=2   # what changed in v2
kubectl -n scratch-l04 rollout undo deployment/web                   # back to the previous revision
kubectl -n scratch-l04 rollout status deployment/web
kubectl -n scratch-l04 get rs -o wide                                # one ReplicaSet per revision
kubectl delete namespace scratch-l04
```

Things to notice: a rollout with the default strategy keeps old pods serving while new ones
fail, so a bad image is often invisible to users, but a bad *config* that passes the
readiness probe is not. `rollout undo` creates a **new** revision with the old template; it
does not delete history. And if the Deployment is managed with `kubectl apply` (or GitOps),
an undo is a temporary state: the next apply of the bad manifest brings the bug back, which
is why the real fix has to land in the source of truth.

Also try reading a crash: for a pod in `CrashLoopBackOff`, `kubectl describe pod` shows
`Last State: Terminated` with a `Reason` (`Error`, `OOMKilled`, `Completed`) and an exit
code (137 is SIGKILL, which is what the kernel's OOM killer sends).

## Common mistakes

- **Diagnosing while users are down,** because the cause "must be close". Roll back first;
  investigate on a stable system.
- **Scaling up a broken service.** More replicas of a crash loop, or of a service pointed
  at the wrong dependency, fix nothing and can hide the signal.
- **Declaring victory on pod status.** "All pods Running" while requests still fail. Check
  the user-facing symptom and watch it for a few minutes.
- **Stopping at the first fault.** One rollback restored one component, but the symptom
  remains because a second change in the same release is also broken.
- **Leaving the rollback as the fix.** The next deploy reapplies the bad change; the
  feature that was meant to ship is still not live. Fix forward in the source of truth.
- **Raising limits to make an OOM go away** without asking why memory grew: limits exist
  for the node's neighbours, and namespace guardrails (LimitRange, ResourceQuota) may
  refuse the change anyway.
- **No timeline.** Reconstructing times from memory afterwards produces a fictional
  postmortem.
- **A postmortem that names a person as the cause,** or action items without owners. Both
  guarantee a repeat.

## AWS ↔ GCP

Incident response is mostly process, and the same everywhere. The tooling around it:

| Need | Google Cloud | AWS |
|---|---|---|
| Is it us or the provider? | Google Cloud Service Health dashboard and Personalized Service Health | AWS Health Dashboard |
| What changed? | Cloud Audit Logs (Admin Activity is always on), GKE rollout history, Cloud Deploy releases | CloudTrail, CodeDeploy deployment history |
| Alert routing into an incident | Cloud Monitoring incidents and notification channels, or Alertmanager to a paging service | CloudWatch alarms to SNS; AWS Systems Manager Incident Manager (response plans, engagement, timelines) |
| Rollback | `kubectl rollout undo` or the GitOps revert; Cloud Deploy rollback; GKE node pool upgrade rollback where supported | `kubectl rollout undo`; CodeDeploy automatic rollback; ECS deployment circuit breaker |

Most large teams use a dedicated incident tool (PagerDuty, incident.io, FireHydrant,
Rootly or similar) for paging, roles, the channel and the timeline, whichever cloud they
run on.

## Check yourself

1. Why should the incident commander not also be the person typing commands?
2. A release changed two Deployments. You roll back one and the errors continue. What do
   you do next, and what does this tell you about the release?
3. A pod in the incident is in `CrashLoopBackOff` with `Last State: Terminated, Reason:
   OOMKilled`. Give two possible causes, and say why "raise the limit to 1 GiB" is not an
   automatic answer.
4. What are the four parts of a good status update?
5. Rewrite "Alex deployed a broken config" as a blameless contributing factor.
6. Name the three types of action item, with one example of each for a bad config rollout.

<details>
<summary>Answers</summary>

1. Commanding and operating compete for attention. Someone has to keep the whole picture:
   impact, communication, coordination, decisions about risk. A commander who is deep in a
   terminal stops seeing the incident, and nobody is steering.
2. Roll back the other Deployment too (the safest mitigation), then confirm the symptom is
   gone. A release that changes several components at once couples their failures; it
   argues for smaller releases or rolling components out separately.
3. The workload's memory use really grew (a leak, a bigger cache, more load), or the limit
   was always too tight. A bigger limit may hide a leak, may not fit the node or the
   namespace's LimitRange, and takes memory from neighbours; first find why memory use
   changed (often a config change like a cache size).
4. What is affected and how badly (impact), what is being done (status), what happens next,
   and when the next update will come.
5. For example: "The deploy pipeline accepted a configuration whose dependency port did not
   match the Service, and the readiness probe did not check the dependency, so the release
   reached 100% of pods without any signal."
6. Prevent: validate the config in CI (a test that the URL matches a real Service port).
   Detect: a post-deploy smoke test that calls the real endpoint and fails the rollout.
   Mitigate: canary rollouts with automatic rollback on error rate, so a bad release hurts
   a few percent of traffic for a few minutes.

</details>

## Further reading

- *Site Reliability Engineering* (Google): ch. 14, "Managing Incidents", and ch. 15,
  "Postmortem Culture: Learning from Failure", free at
  [sre.google/sre-book](https://sre.google/sre-book/managing-incidents/).
- *The Site Reliability Workbook* (Google): ch. 9, "Incident Response", and ch. 10,
  "Postmortem Culture", free at [sre.google/workbook](https://sre.google/workbook/incident-response/).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus, Arundel): ch. 16 (on-call,
  alert fatigue) and ch. 15 (readiness, graceful degradation).
- Kubernetes docs: [Deployments: rolling back](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#rolling-back-a-deployment),
  [debugging running pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/),
  [LimitRange](https://kubernetes.io/docs/concepts/policy/limit-range/).
- Google Cloud: [Service Health](https://cloud.google.com/service-health/docs/overview),
  [Cloud Audit Logs](https://cloud.google.com/logging/docs/audit),
  [incidents in Cloud Monitoring](https://cloud.google.com/monitoring/alerts/incidents-events).
- AWS: [Systems Manager Incident Manager](https://docs.aws.amazon.com/incident-manager/latest/userguide/what-is-incident-manager.html).
