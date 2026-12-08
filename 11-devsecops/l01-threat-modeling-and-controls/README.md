# l01 Threat modeling, controls and evidence

By the end you can threat-model a platform with STRIDE, place each defence in the cloud /
cluster / container / code layers, read a NIST SP 800-53 control and say which platform
feature implements it, and build the thing an assessor actually wants: a map from each
control to the evidence that shows it working, with the gaps tracked on a POA&M.

## Why it matters on a platform team

On a platform that runs regulated workloads (FedRAMP, or DoD impact levels IL2, IL4 and
IL5), "secure" is not a feeling; it is a list of controls, each with an implementation
statement and evidence that the statement is true. The platform team owns a large share of
those controls, because private clusters, audit logs, admission policy and encryption keys
are platform features. If you can't say which control a feature serves and where its
evidence comes from, you can't explain why a change is risky, and the next assessment finds
out for you.

## Concepts

### Shift left and defence in depth are not alternatives

**Shift left** means moving a check earlier in the delivery path: a policy check on the
Terraform plan instead of a finding in production, a secret scan on the pull request
instead of an incident. Earlier is cheaper: nothing has been built on top of the mistake
yet, and the person who made it still has the context.

**Defence in depth** means no single control is trusted to hold. Assume each layer will fail
sometimes and put another behind it. A CI scan that blocks vulnerable images is a good
control; admission policy that refuses unsigned images is the layer behind it (someone will
push from a laptop), and runtime detection is the layer behind that.

The two fit together: shift left gives you cheap, early layers; defence in depth says keep
the later ones anyway. A pipeline-only security programme fails the day someone deploys
around the pipeline, and a runtime-only one finds everything too late.

### Four layers: cloud, cluster, container, code

A model popularised by the Kubernetes documentation splits a cloud-native system into four
nested layers. Each layer can only be as secure as the one around it.

| Layer | What lives there | Example controls on GKE | Who usually owns it |
|---|---|---|---|
| **Cloud** | projects, networks, IAM, KMS, logging, org policy | private clusters, org policy constraints, CMEK, audit log sinks | platform + security |
| **Cluster** | API server, RBAC, admission, nodes, network policy | RBAC, Pod Security Admission, Binary Authorization, NetworkPolicy, shielded nodes | platform |
| **Container** | images, base layers, runtime settings | minimal base images, scanning, signing, non-root, read-only root filesystem | platform sets the rules, tenants follow them |
| **Code** | the application and its dependencies | SAST, dependency scanning, secret scanning, authentication in the app | tenant teams |

The useful question for any feature is "which layer is this, and what is the layer
around it doing?" A perfectly hardened pod spec (container layer) doesn't help if a tenant
can bind themselves `cluster-admin` (cluster layer); a perfect RBAC model doesn't help if
the node's service account can read every bucket in the project (cloud layer).

### Threat modeling in four questions

A threat model is a structured answer to four questions:

1. **What are we working on?** Draw the system as a data-flow diagram: components,
   data stores, flows between them, and **trust boundaries**, the lines where data or
   control passes between parties who trust each other differently (internet to load
   balancer, CI to cloud APIs, one tenant namespace to another).
2. **What can go wrong?** Walk each element and each boundary-crossing flow with a
   checklist. STRIDE is the common one.
3. **What are we going to do about it?** Mitigate, transfer, accept (with a record), or
   eliminate the feature.
4. **Did we do a good job?** Check the model against what was built, and redo it when the
   architecture changes. A threat model that predates your last three architecture changes
   describes a different system.

**STRIDE** names six kinds of threat, each the violation of a property you want:

| Letter | Threat | Property violated | Platform example |
|---|---|---|---|
| S | Spoofing | authentication | a workload presents another workload's service account token |
| T | Tampering | integrity | someone pushes a modified image under an existing tag |
| R | Repudiation | non-repudiation | an admin deletes a namespace and there is no audit record tying it to them |
| I | Information disclosure | confidentiality | a tenant pod reads another tenant's Secret through an over-broad Role |
| D | Denial of service | availability | one tenant's job exhausts node memory and evicts everyone else |
| E | Elevation of privilege | authorisation | a pod with `privileged: true` escapes to the node and reads every pod's token |

Work boundary by boundary, not component by component: most real threats sit where a
flow crosses a trust boundary. For a CI runner that pushes images and opens pull requests,
the questions are concrete. Can a branch build from a fork reach the signing key (E)? Can
it push to the production repository (T)? Would we know who triggered it (R)?

### From threats to controls: NIST SP 800-53

**NIST SP 800-53 Rev. 5** is the catalogue of security and privacy controls that US federal
systems use, and that FedRAMP and the DoD build on. It has twenty **families**, each with
a two-letter ID; a control is `<family>-<number>`, and an **enhancement** adds a number in
brackets: `AC-6(9)` is "log use of privileged functions", an enhancement of AC-6 Least
Privilege. A separate document, **SP 800-53B**, picks the controls required at each
**baseline**: Low, Moderate and High.

The families a platform team meets most:

| Family | Name | Platform features that implement it |
|---|---|---|
| AC | Access control | IAM, RBAC, Workload Identity, NetworkPolicy (AC-4 information flow), break-glass access |
| AU | Audit and accountability | Cloud Audit Logs, Kubernetes audit logs, log sinks, locked retention |
| CA | Assessment, authorization and monitoring | POA&M (CA-5), continuous monitoring (CA-7) |
| CM | Configuration management | Git as the baseline (CM-2), reviewed changes (CM-3), hardened settings (CM-6), least functionality (CM-7), signed components (CM-14) |
| CP | Contingency planning | backups (CP-9), restore tests, multi-zone and multi-region designs |
| IA | Identification and authentication | SSO for humans, short-lived workload credentials, no long-lived keys |
| RA | Risk assessment | vulnerability scanning (RA-5) |
| SC | System and communications protection | private endpoints, firewalls (SC-7), TLS and mTLS (SC-8), key management (SC-12), encryption at rest (SC-28) |
| SI | System and information integrity | patching (SI-2), monitoring and threat detection (SI-4), image integrity (SI-7) |
| SR | Supply chain risk management | provenance, SBOMs, trusted suppliers |

Read a control in three parts: the **control statement** (what must be true), the
**discussion** (why, and how it is usually done) and the **parameters** in brackets, which the
organisation fills in ("retain audit records for [Assignment: organization-defined time
period]"). The filled-in version of a control, for one system, is its **implementation
statement**, written in the **System Security Plan (SSP)**.

### FedRAMP and impact levels, at the level you need on day one

**FedRAMP** authorises cloud services for US federal agencies. A system is categorised
**Low, Moderate or High** by the impact a breach would have (the FIPS 199 method), and the
FedRAMP baseline at that level (built from 800-53B) is the control set it must implement.
The authorisation package is:

- the **SSP**: the system description, boundary and an implementation statement per control;
- the **security assessment plan and report (SAP, SAR)**, written by an independent
  assessor, a **3PAO** (third-party assessment organisation);
- the **POA&M** (plan of action and milestones): every known weakness, with an owner and a
  date.

After authorisation comes **continuous monitoring** (ConMon): monthly vulnerability scans
and POA&M updates sent to the authorising agency, an annual assessment of a subset of
controls, and a **significant change request** before material changes to the boundary
(new services, new data flows). FedRAMP's long-standing ConMon guidance sets remediation
windows by severity: **30 days** for high (and critical), **90** for moderate, **180** for
low. A finding you can't fix in its window goes on the POA&M, and a finding you believe is
wrong becomes a **deviation request** (false positive, risk adjustment, or operational
requirement). FedRAMP has been reworking its process since 2025 ("FedRAMP 20x") towards
machine-readable, automatically collected evidence; check the current documents, but the
direction only rewards what this lesson teaches.

The **DoD Cloud Computing Security Requirements Guide (SRG)** defines **impact levels** for
Defense workloads, on top of FedRAMP:

| Level | Data | Starting point | What changes for the platform, practically |
|---|---|---|---|
| **IL2** | public or non-controlled unclassified information | FedRAMP Moderate | little beyond FedRAMP Moderate |
| **IL4** | Controlled Unclassified Information (CUI) | FedRAMP Moderate plus DoD-specific controls | US data location, stricter access and incident reporting, connection rules for DoD networks |
| **IL5** | higher-sensitivity CUI and unclassified national security systems | FedRAMP High plus DoD-specific controls | separation from non-federal tenants (dedicated or strongly isolated infrastructure), personnel requirements, tighter crypto and key custody |

On Google Cloud, regulated workloads go in folders created through **Assured Workloads**,
which applies the data-location, personnel and service restrictions for the chosen regime
(FedRAMP Moderate or High, IL2, IL4, IL5) as organisation policy. For the platform team the
day-to-day consequences are concrete: separate folders and projects per impact level,
customer-managed keys (CMEK) where the regime requires them, only services allowed in that
regime, FIPS 140 validated cryptography (control **SC-13**), and no shortcuts that cross an
IL boundary, such as a shared CI runner pool building for IL2 and IL5 tenants.

**Shared responsibility.** Google's own FedRAMP High authorisation covers physical security,
the hypervisor and the managed services. Controls are **inherited** (fully the provider's),
**shared** (the provider supplies the feature, you must configure it, as with audit logs) or
**customer** (entirely yours: who has `roles/owner`). The provider publishes a **customer
responsibility matrix** saying which is which. Most platform work is in "shared".

### Evidence: what an assessor accepts

An assessor tests a control by **examining** documents and configuration, **interviewing**
the people who run it, and **testing** it (trying to do the forbidden thing). Good evidence:

- is **generated by the system**, not typed by a person: `gcloud ... --format=json`, a
  policy report, an export from the audit log;
- is **dated** and **scoped**: it says when it was collected and which cluster, project or
  folder it covers (evidence from the dev cluster says nothing about prod);
- shows **operation over time**, not only configuration: "branch protection requires two
  approvals" is configuration; "63 of 63 merged PRs had two approvals" is operation;
- is **reproducible**: someone else running the same command gets the same answer.

The strongest form is **evidence as code**: the same jobs that enforce a control also
record that it held, every month, without a person in the loop. NIST's **OSCAL** (Open
Security Controls Assessment Language) is a machine-readable format for SSPs, assessment
results and POA&Ms, and FedRAMP accepts packages in it.

### Mapping controls to platform features

Most controls a platform team owns map to a feature you already run:

| Control | SSP-style statement | GKE feature | Evidence |
|---|---|---|---|
| AC-4 | tenants deny all traffic by default | NetworkPolicy default deny (GKE Dataplane V2) | `kubectl get networkpolicy -A -o yaml` |
| AC-6 | no standing admin for individuals | IAM groups, conditional bindings for break-glass | `gcloud projects get-iam-policy` |
| AU-2 / AU-12 | data access logged | Cloud Audit Logs `auditConfigs` | folder IAM policy, audit config |
| AU-9 / AU-11 | logs protected, kept a year | aggregated sink to a locked log bucket | `gcloud logging buckets describe` |
| CM-3 | every change reviewed | GitOps with branch protection | branch protection settings plus PR and sync history |
| CM-7 | least functionality in pods | Pod Security Admission `restricted` | namespace labels |
| SC-7 | no public nodes or API | private cluster, authorised networks, org policy | cluster describe, org policies |
| SC-28 | CMEK at rest | KMS keys, application-layer Secrets encryption | cluster describe, KMS key list |
| SI-7 | only trusted images run | Binary Authorization | policy export, admission audit logs |

The trap is mapping a **feature** instead of the **statement**. "We have Binary
Authorization" doesn't meet SI-7 if the production cluster's rule is in dry-run mode. Always
read the evidence for the property the statement names: mode, scope, retention, exceptions.

### Continuous monitoring and the POA&M

The POA&M is not a list of shame; it is how a regulated system stays authorised while
imperfect. Each entry has the weakness, its source (scan, assessment, incident), the
affected control, severity, detection date, an owner, a scheduled completion date and
milestones. Assessors read it next to the scan results: a finding that is past its
remediation window **and not on the POA&M** is worse than the finding itself, because it
shows the process didn't catch it.

Platform work that pays off in every assessment: a monthly job that exports scan results,
compares them with the POA&M, and opens entries for anything past its window.

## Try it

You need `jq` and the challenge's evidence package. From this lesson's directory:

```bash
cd challenge/package/evidence

# Who holds which role on the prod project? Individuals stand out.
jq -r '.bindings[] | .role as $r | .members[] | "\($r)\t\(.)"' EV-02-project-iam-policy.json

# Which members hold a role only under a condition (time-bound access)?
jq -r '.bindings[] | select(.condition) | "\(.role)\t\(.condition.expression)"' EV-02-project-iam-policy.json

# Open scan findings and how many days old each was on the evidence date
jq -r --arg d 2026-11-15 '.openFindings[] |
  [.cve, .severity, .firstSeen,
   (((($d + "T00:00:00Z") | fromdate) - ((.firstSeen + "T00:00:00Z") | fromdate)) / 86400 | floor),
   (.poamId // "none")] | @tsv' EV-11-vulnerability-summary.json
```

The last command prints each finding's age in days next to its POA&M ID. Compare the ages
with the remediation windows above before you read the POA&M export.

Now a five-minute STRIDE pass. Take one flow from `../platform.md`, "`ci-runner` pushes
an image to `artifact-registry`", and write one threat per letter before reading on.
Some you might have:

- S: a workflow on a fork mints a token for the CI identity because the Workload Identity
  Federation provider trusts every repository in the organisation (attribute condition
  missing).
- T: a build step downloads a tool over HTTP without a checksum, and a compromised mirror
  serves a modified one that ends up in the image.
- R: images are pushed with a shared service account and no build ID in the provenance,
  so nobody can say which pipeline run produced a digest.
- I: the build log prints an environment variable holding a registry credential.
- D: an unbounded number of builds fills the registry quota and blocks a security fix.
- E: the runner's identity has `roles/artifactregistry.admin` and can rewrite the
  repository's IAM policy.

Each of those maps to a control (IA-5, SI-7, AU-10, SC-28, SC-5, AC-6) and to a feature
that mitigates it. That last step is what turns a threat model into work.

## Common mistakes

- **Mapping features, not statements.** "Binary Authorization: yes" while production is in
  `DRYRUN_AUDIT_LOG_ONLY`. Read the mode, scope and exceptions.
- **Evidence from the wrong scope.** A dev cluster's config offered for prod, or one
  namespace offered for "all tenant namespaces" without showing the others match.
- **Configuration without operation.** Backups configured, never restored; a branch rule
  that admins can bypass (`enforceAdmins: false`); alerts with no notification channel.
- **Exceptions that never expire.** A "temporary" `PERMISSIVE` mTLS policy from six months
  ago is a finding. Every exception needs a reason, an owner and a date.
- **A POA&M that lags the scanner.** Findings past their window with no POA&M entry are the
  quickest way to lose an assessor's trust.
- **Treating the threat model as a one-off document.** Redo it when the architecture
  changes; the threats live at the new boundaries.
- **Crossing impact levels for convenience.** One CI runner pool or one Argo CD instance
  serving IL2 and IL5 tenants puts both at the higher level's requirements, or breaks them.

## AWS ↔ GCP

| Need | Google Cloud | AWS |
|---|---|---|
| Regulated environment with data-location and personnel controls | Assured Workloads folders (FedRAMP Moderate/High, IL2, IL4, IL5) | AWS GovCloud (US) regions |
| Preventive guardrails | Organization Policy constraints | Service control policies (SCPs) in AWS Organizations |
| Posture findings mapped to frameworks | Security Command Center (Security Health Analytics, compliance views) | Security Hub standards (including NIST SP 800-53 Rev. 5), AWS Config conformance packs |
| Evidence collection for audits | Cloud Asset Inventory exports, SCC findings, audit logs | AWS Audit Manager, AWS Config history, CloudTrail |
| Audit log protection | locked log buckets in a separate project | CloudTrail to an S3 bucket with Object Lock in a log-archive account |
| Customer-managed keys | Cloud KMS / Cloud HSM, CMEK org policy | AWS KMS customer managed keys, CloudHSM |

The control catalogue and the evidence logic are identical; only the commands that produce
the evidence change.

## Check yourself

1. A colleague says "we shift left, so we don't need runtime detection". What's the
   counter-argument, in one sentence?
2. Which STRIDE category is "an admin deletes a namespace and nobody can tell who", and
   which control family addresses it?
3. Binary Authorization is enabled on the production cluster. Is SI-7 met? What else do you
   need to see?
4. What does an IL5 workload need that an IL4 workload on the same platform does not, at the
   level of platform design?
5. A critical CVE was found 45 days ago in a running image and isn't fixed. What should the
   assessor find, and what's worse than the CVE itself?
6. Name one piece of evidence that shows a control **operating**, not just configured.

<details>
<summary>Answers</summary>

1. Every early layer will sometimes fail or be bypassed (a deploy from a laptop, a CVE
   published after the scan), and runtime detection is the layer that still sees it.
2. Repudiation; AU (audit and accountability), in particular AU-2/AU-12 for generating the
   record and AU-9 for protecting it (and AU-10 non-repudiation where required).
3. Not necessarily. You need the policy itself (default rule `REQUIRE_ATTESTATION` with
   `ENFORCED_BLOCK_AND_AUDIT_LOG` for prod, which attestors, any exempt images or cluster
   rules in dry-run) and ideally the audit log entries of blocked deploys.
4. A FedRAMP High-based baseline, separation from non-federal tenants (dedicated or
   strongly isolated infrastructure and projects), personnel requirements, and no shared
   components with lower levels unless they meet IL5 too.
5. The CVE on the POA&M with an owner, a milestone and a date, past the 30-day window. A
   critical past its window with no POA&M entry is worse: it shows the monitoring process
   failed, not just the patch.
6. For example: the PR history showing every merge had two approvals; audit log entries of
   Binary Authorization denials; a dated restore test; a month of scan exports.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a pre-assessment readiness review of a GKE
platform authorised at FedRAMP Moderate and IL4. Map sixteen controls to sixteen evidence
artifacts, judge each against the SSP, put the gaps on the POA&M, and redo the STRIDE threat
model.

## Further reading

- *Accelerating DevSecOps on AWS* (Swaraj), ch. 2 "Enforcing Policy as Code on
  CloudFormation and Terraform" (compliance, security and operational policy; separation of
  duties), and ch. 7 "Infrastructure Security Automation Using Security Hub and Systems
  Manager" (the NIST Cybersecurity Framework functions, findings aggregation).
- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 12 "Multitenancy" (the
  isolation boundaries a threat model walks).
- NIST: [SP 800-53 Rev. 5](https://csrc.nist.gov/pubs/sp/800/53/r5/upd1/final) (controls),
  [SP 800-53B](https://csrc.nist.gov/pubs/sp/800/53/b/upd1/final) (baselines),
  [SP 800-190](https://csrc.nist.gov/pubs/sp/800/190/final) (application container security),
  [OSCAL](https://pages.nist.gov/OSCAL/).
- FedRAMP: [fedramp.gov](https://www.fedramp.gov/) (baselines, continuous monitoring,
  POA&M template, FedRAMP 20x).
- DoD: [Cloud Computing SRG](https://public.cyber.mil/dccs/) (impact levels).
- Threat modeling: [Threat Modeling Manifesto](https://www.threatmodelingmanifesto.org/),
  [Microsoft STRIDE](https://learn.microsoft.com/en-us/azure/security/develop/threat-modeling-tool-threats).
- Kubernetes: [Cloud native security](https://kubernetes.io/docs/concepts/security/cloud-native-security/),
  [Security checklist](https://kubernetes.io/docs/concepts/security/security-checklist/).
- Google Cloud: [Assured Workloads](https://cloud.google.com/assured-workloads/docs/overview),
  [Security Command Center](https://cloud.google.com/security-command-center/docs/security-command-center-overview),
  [GKE hardening guide](https://cloud.google.com/kubernetes-engine/docs/how-to/hardening-your-cluster).
- AWS: [Security Hub NIST SP 800-53 Rev. 5 standard](https://docs.aws.amazon.com/securityhub/latest/userguide/standards-reference-nist-800-53.html),
  [AWS Audit Manager](https://docs.aws.amazon.com/audit-manager/latest/userguide/what-is.html).
