# l06 Operating it: budgets, anomaly alerts, guardrails and the monthly cost review

By the end you can set up budgets and alerts that warn before money is spent rather than
after, detect cost anomalies without drowning in noise, enforce cost guardrails at admission
and organisation level, put cost into design reviews, and run a monthly cost review that
ends in decisions.

## Why it matters on a platform team

The first five lessons find problems. This one keeps them from coming back. The debug
logging from l02 will be turned on again during some future incident; the unlabelled
workloads from l03 will be created again by a new team next quarter; the commitment from l04
will lapse again if renewal is a calendar reminder in one person's head. A platform team
operationalises cost the same way it operationalises reliability: alerts with owners,
policies in the admission path, defaults that are cheap, and a regular review with a
runbook. Most of that is the platform team's own code.

## Concepts

### Process before automation

The operate phase turns a goal into a repeatable process. For each one, write down:

- **Owner, scope, goal**: who runs it, which teams it covers, which target it serves.
- **Onboarding**: how new projects, clusters and teams enter it automatically (a new project
  gets a budget and labels from the project factory; a new namespace gets quotas and policies
  from the platform's namespace template).
- **Responsibilities**: who must do what, how often. They grow with maturity: first "read
  your cost report", later "explain variances over 10%", later "own your forecast".
- **Visibility and action**: how people learn they must act, and what they do.

Automate a process only once it exists and works by hand. Automation without a policy behind
it ("we alert on unlabelled resources, but nobody has to fix them") is noise.

### Budgets and budget alerts on GCP

A **Cloud Billing budget** is set on a billing account and scoped to all of it or to some
projects, services or labels. You set an amount (fixed, or last period's spend) and
**threshold rules**, each a percentage of the budget on either:

- **actual** spend: fires when spend so far reaches the threshold;
- **forecasted** spend: fires when Google's forecast for the end of the period reaches it.

Notifications go to billing administrators by email, to Cloud Monitoring notification
channels, and to a **Pub/Sub topic** for programmatic handling (route to the owning team's
chat channel, open a ticket). Things people get wrong:

- **A budget doesn't cap spending.** It only notifies. Stopping spend automatically means
  writing your own handler on the Pub/Sub messages (scale something down, or in the extreme,
  detach the billing account from a sandbox project, which stops everything in it). That is
  sensible for sandboxes and dangerous for production.
- **Actual-spend alerts arrive late.** At 90% of actual, the month is mostly gone. A
  **forecasted** threshold at 100% warns while there's still time to act; keep actual
  thresholds as a backstop.
- **Billing data lags** by hours to a day or more, so no budget catches a fast runaway on the
  same day. For that you need quotas and guardrails (below) or usage metrics.
- **Credits**: choose whether the budget counts gross or net (with or without credits);
  match what the team's reports show (l02).
- **Budgets per owner**: a budget nobody owns is an email nobody reads. Scope budgets by
  project or label so each lands with one team.

How a run-rate forecast behaves is worth understanding even though Google's forecast model
is more involved: projecting month-to-date spend linearly to month end makes the forecast
jump after a single expensive day early in the month, and settle back later. That is why a
forecasted alert can fire on a spike that turns out to be harmless, and why it fires days
earlier than an actual-spend alert on a real step change.

### Anomaly detection

An **anomaly** is spend that departs from the expected level, trend or seasonal pattern. It
matters because large bills hide small changes: a new $3k a day is under 5% of a
two-million-dollar month and invisible in a monthly total.

Options on GCP: Cloud Billing has built-in cost anomaly detection (check the current docs
for what it covers and how it notifies); or roll your own with a scheduled BigQuery query
over the export that compares each project's or service's daily net cost with a trailing
baseline.

A simple, explainable detector:

```
anomaly(d) = cost(d) ≥ ratio × mean(cost over the previous N days)
             AND cost(d) − mean ≥ minimum dollar increase
```

- The **ratio** catches relative jumps; the **absolute floor** stops a sandbox project that
  went from $30 to $70 from paging anyone.
- A **level shift** (cost steps up and stays) fires for several days until the trailing
  window catches up, then stops. If nobody acted, the new level has become "normal".
  Investigate the first day, and track open anomalies until someone closes them.
- **Seasonality** (weekends, month-end batch) causes false positives with a short window;
  compare with the same weekday or use a longer window.
- Watch **usage**, not only cost: a cost anomaly can be masked by a concurrent credit (a
  commitment purchase the same week), but the usage jump is still there.

Every anomaly needs an owner (allocation, l03), a route (that team's channel or queue), and
a close-out: expected (a launch), fixed, or accepted with a new forecast.

### Guardrails: preventive and detective

Guardrails stop expensive mistakes before they're billed. Layer them:

| Layer | GCP mechanism | Examples |
|---|---|---|
| **Organisation** | Organization Policy Service: built-in constraints and **custom constraints** (CEL on supported resource types) | restrict regions (`gcp.resourceLocations`); restrict which services can be used; custom constraints on GKE clusters and node pools (for example, no GPU or memory-optimised node pools outside approved folders); check the current list of resource types custom constraints support |
| **Quota** | Cloud Quotas, adjusted down per project | cap GPUs or total vCPUs in dev projects; a hard ceiling no budget can give you |
| **Cluster admission** | ValidatingAdmissionPolicy (built in), Policy Controller / Gatekeeper, Kyverno | require `team` and `cost-center` labels and resource requests; forbid LoadBalancer Services outside approved namespaces; block expensive node selectors |
| **Namespace** | ResourceQuota, LimitRange | cap total requests per namespace; default requests for containers that set none |
| **Pipeline** | cost estimation in CI (Infracost for Terraform), policy checks on plans | show "+$1,840/month" on the pull request that adds a node pool |

Roll a new guardrail out the way you'd roll out any risky change: **audit or warn first**
(see what it would block, tell the owners), then **deny**. Give it a clear error message that
says what to do, and an exception path (a namespace label, an approved folder) with an owner
and an expiry. A guardrail that blocks a release at 2 a.m. with "denied" and nothing else
is how platform teams lose trust.

### ValidatingAdmissionPolicy in one page

A **ValidatingAdmissionPolicy** (VAP, GA since Kubernetes 1.30) is admission control written
in CEL and evaluated inside the API server: no webhook to run. Two objects:

- the **policy**: which requests it applies to (`matchConstraints`: resources, operations,
  namespace selectors), optional `variables`, and `validations` (CEL expressions that must be
  true, with messages);
- a **binding**: which policy, optionally narrowing where it applies, and what to do on a
  violation (`validationActions`: `Deny`, `Warn`, `Audit`).

In CEL, `object` is the incoming object, `oldObject` the previous one on updates,
`request` the admission request (`request.kind.kind`, `request.operation`), and
`namespaceObject` the namespace the object is in. Map fields are tested with `has()` or
`'key' in map`; optional access `map[?'key'].orValue('')` avoids errors on missing keys.
`all()`, `exists()` and `matches()` (regular expressions) do most of the work.

An example that is not this lesson's challenge: only namespaces labelled
`example.com/external=allowed` may create Services of type LoadBalancer.

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: no-stray-load-balancers
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [services]
  validations:
    - expression: >-
        object.spec.type != 'LoadBalancer' ||
        (has(namespaceObject.metadata.labels) &&
         namespaceObject.metadata.labels[?'example.com/external'].orValue('') == 'allowed')
      message: "LoadBalancer Services need an approved namespace; use ClusterIP or the shared Gateway"
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: no-stray-load-balancers
spec:
  policyName: no-stray-load-balancers
  validationActions: [Warn, Audit]    # start here; switch to [Deny] once nothing legitimate trips it
```

Test a policy without creating anything, with a **server-side dry run**, which runs
admission:

```bash
kubectl create --dry-run=server -f probe.yaml
```

Three things to know before writing one for workloads:

- **Pods vs controllers.** A policy on Pods alone lets a bad Deployment be accepted; the
  ReplicaSet then fails to create pods, and the only symptom is a Deployment stuck at zero
  ready replicas with events on the ReplicaSet. Check the pod template on the controller
  too, so the person running `kubectl apply` gets the error.
- **Scope it.** A policy with no namespace selector applies to `kube-system` as well. Opt
  namespaces in with a label, or exclude system namespaces explicitly.
- **Type checking is per kind.** When one policy matches several kinds, an expression valid
  for Deployments (`object.spec.template`) isn't for Pods. Branch on `request.kind.kind`
  in a variable.

### Cost in design reviews

The cheapest time to fix cost is before it exists. In design and architecture reviews, ask:

- What will this cost a month at launch, and at 10× load? What's the unit cost?
- What does it scale with: requests, data volume, tenants? Is there a ceiling?
- Where does data cross zones, regions or the internet?
- What's logged, at what level, and kept for how long?
- What are the hard limits (HPA `maxReplicas`, node pool maximums, quotas) if something
  loops?
- Who owns the cost, and is it labelled so they'll see it?

Treat a design that breaks its cost constraint like any other failed requirement. The FinOps
term is **cost as a non-functional requirement**: weighed with latency, availability and
security, not after them.

### Metric-driven, not calendar-driven

Reviewing commitments every quarter or rightsizing every January means acting late and on
stale data. Instead, give each cost metric a **target line** and act when it's crossed:
coverage below 80% opens a commitment review; a commitment's utilisation below 95% opens a
ticket to adjust it; a team's potential rightsizing savings above 15% of its spend lands in
its backlog. The calendar is for the review meeting; the metrics decide what's on its agenda.

### The monthly cost review

A runbook for a platform-led monthly review (about an hour, after the month's data is
complete, a few days into the next month):

1. **Reconcile.** Net cost for the month matches the invoice within tolerance; unattributed
   spend as a % of net, by cause (no labels, shared, untaggable). Trend it.
2. **Totals and unit costs.** Spend by team against budget and forecast; unit costs and their
   trend (l01). Flag teams whose unit cost rose, not those whose spend rose.
3. **Anomalies.** Every anomaly opened this month: owner, cause, status. Close or escalate.
4. **Rate.** Commitment coverage and utilisation against target, savings captured in dollars,
   expiries in the next 90 days, purchase recommendations (l04).
5. **Usage.** Top rightsizing and idle-resource opportunities by dollar value, by team; what
   was done since last month and what it saved (l05). Exceptions that are expiring.
6. **Guardrails.** Policy violations in audit mode, denials, and exception requests.
7. **Decisions and owners.** Each item ends as: act (owner, date), defer (why, until when), or
   accept (budget updated). Write the decisions down; next month starts by checking them.

Keep the meeting about decisions. Status that nobody needs to act on goes in the written
report.

## Try it

Run a policy in warn mode and watch it, without blocking anything. Use a scratch namespace:

```bash
kubectl --context k3d-practice create namespace m21-l06-try
kubectl --context k3d-practice label namespace m21-l06-try course=platform-engineering
cat <<'EOF' | kubectl --context k3d-practice apply -f -
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: m21-try-requests
  labels: {course: platform-engineering}
spec:
  matchConstraints:
    namespaceSelector:
      matchLabels: {kubernetes.io/metadata.name: m21-l06-try}
    resourceRules:
      - {apiGroups: [""], apiVersions: [v1], operations: [CREATE], resources: [pods]}
  validations:
    - expression: "object.spec.containers.all(c, has(c.resources.requests))"
      message: "containers should set resource requests"
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: m21-try-requests
  labels: {course: platform-engineering}
spec:
  policyName: m21-try-requests
  validationActions: [Warn]
EOF
sleep 2
kubectl --context k3d-practice -n m21-l06-try run probe --image=busybox:1.37 \
  --dry-run=server -o name -- sleep 1
```

You should see `Warning: Validation failed for ValidatingAdmissionPolicy 'm21-try-requests'
...` and the pod still accepted (it's a dry run, so nothing is created). Change the binding
to `[Deny]`, apply, and try again: now it's rejected. Clean up:

```bash
kubectl --context k3d-practice delete validatingadmissionpolicybinding,validatingadmissionpolicy m21-try-requests
kubectl --context k3d-practice delete namespace m21-l06-try
```

## Common mistakes

- **Budgets as a spending cap.** They notify; they don't stop anything.
- **Only actual-spend thresholds.** By the time 90% of actual fires, the money's spent.
- **Anomaly alerts with no owner or route**, or with no absolute floor, so the sandbox pages
  people over $40.
- **Treating a level shift as fixed** because the detector stopped firing.
- **A Pod-only admission policy** that lets Deployments through and fails at ReplicaSet time.
- **An unscoped policy** that blocks `kube-system` or the platform's own controllers.
- **Going straight to Deny** without an audit period, an exception path, or a message that
  says how to comply.
- **Automation before process**, and automation nobody knows about, which fights people (a
  scheduler that stops a VM a team keeps restarting).
- **A monthly review that ends without decisions**, or decisions nobody checks next month.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Budgets | Cloud Billing budgets: actual and forecasted thresholds, email, Monitoring channels, Pub/Sub | AWS Budgets: actual and forecasted, SNS and email; **budget actions** can apply an IAM or SCP policy or stop instances |
| Anomaly detection | Cloud Billing cost anomalies; custom queries on the BigQuery export | Cost Anomaly Detection (monitors per service, account, cost category or tag) |
| Organisation guardrails | Organization Policy (built-in and custom constraints), tags for conditional policy | Service Control Policies, Resource Control Policies, Tag Policies (standardise tag values), declarative policies |
| Hard limits | Cloud Quotas | Service Quotas |
| Cluster admission | ValidatingAdmissionPolicy, Policy Controller (Gatekeeper), Kyverno | the same (all Kubernetes-native) |
| Cost in CI | Infracost (supports Google), policy checks on plans | Infracost, policy checks on plans |

## Check yourself

1. Why does a budget with thresholds at 50%, 90% and 100% of actual spend often warn too
   late, and what would you add?
2. A project's cost steps from $3,000 a day to $7,500 a day and stays there. Your
   trailing-mean detector fires a few days running, then stops. Why, and what does that
   mean for how you handle anomalies?
3. A spike on the 3rd of the month makes the forecasted-spend alert fire, then the forecast
   falls back below the budget by the 10th. Was the alert wrong?
4. Your admission policy checks Pods for a `team` label. A team applies a Deployment without
   one. What do they see, and what should they have seen?
5. Give the rollout steps for a new guardrail that will deny memory-optimised node selectors
   outside approved namespaces.
6. What must every item in the monthly cost review end with?

<details>
<summary>Answers</summary>

1. At 90% of actual the month is mostly over and the money mostly spent. Add a forecasted
   threshold (100% of forecast) that warns days earlier, and per-team budgets so the alert
   reaches someone who can act; for fast runaways, quotas and guardrails, because billing data
   lags.
2. The trailing mean catches up with the new level, so after a few days the new cost is
   "normal" to the detector. Track the anomaly from its first alert until someone closes it
   (expected, fixed, or accepted with a new forecast), rather than treating silence as fixed.
3. Not necessarily: a run-rate forecast extrapolates the spike over the rest of the month,
   which is right if the spike is the new normal and wrong if it was one day. The alert is a
   prompt to check which; the owner closes it with the answer.
4. `kubectl apply` succeeds; the ReplicaSet can't create pods, the Deployment sits at 0
   ready, and the denial is only in the ReplicaSet's events. They should have been rejected
   at apply time: the policy should also validate Deployment (and other controllers') pod
   templates.
5. Write it with a clear message and an exception label; deploy in Audit or Warn; review
   what it would have blocked and contact those owners; create exceptions (with owners and
   expiry) for legitimate cases; announce the date; switch to Deny; watch denials and the
   exception queue.
6. A decision with an owner: act (who, by when), defer (why, until when), or accept (and
   update the budget or forecast). Next month starts by checking last month's decisions.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 10 (anomaly detection and who acts on it),
  ch 13 (forecasts and budgets), ch 14 (goals as target lines, expected vs unexpected
  anomalies), ch 20 (operate: owners, onboarding, responsibilities), ch 21 (automation:
  inform mode first, tools that fight, least privilege), ch 22 (metric-driven optimisation),
  ch 24 (cost constraints at design time).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 2 (guardrails
  mapped onto the delivery lifecycle), ch 4 (detective first, then preventive; budgets and
  cost estimates in CI).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 8 (enforcing labels
  at admission, cost-aware platform defaults).
- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 26 (alerting layers and
  their latency; caps before clever automation).
- Cloud Billing budgets: <https://cloud.google.com/billing/docs/how-to/budgets>, and
  programmatic notifications: <https://cloud.google.com/billing/docs/how-to/budgets-programmatic-notifications>
- Organization Policy custom constraints: <https://cloud.google.com/resource-manager/docs/organization-policy/creating-managing-custom-constraints>
- Kubernetes ValidatingAdmissionPolicy: <https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/>
- CEL in Kubernetes (optional types, libraries): <https://kubernetes.io/docs/reference/using-api/cel/>
- Infracost: <https://www.infracost.io/docs/>
