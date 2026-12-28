# l01 The zero-trust model

By the end you can explain zero trust in the vocabulary of NIST SP 800-207 (policy engine,
policy administrator, policy enforcement point, the seven tenets, the deployment models),
say exactly why "inside the network means trusted" fails, and write an access policy whose
decisions depend on identity, device and context, never on where a packet came from.

## Why it matters on a platform team

"Zero trust" shows up in compliance requirements (US federal agencies have a mandate for
it, and FedRAMP reviews ask about it), in security reviews of every new service, and in
vendor pitches. The platform team is the one that has to turn it into mechanisms: workload
identity, mTLS, network policy, an identity-aware proxy, short-lived credentials. Knowing
the model well lets you answer "are we zero trust?" with specifics, push back on products
that only rename a VPN, and design controls that still hold after something inside is
compromised.

## Concepts

### What changed: the perimeter stopped being a boundary

The older model draws one line around "the network". Inside are employees, servers and
databases; outside is everyone else. The firewall and the VPN guard the line, and anything
inside it is trusted by default: a server accepts connections from any internal address,
an admin page skips login on the office range, a database listens on `0.0.0.0` because
"only internal hosts can reach it".

That model fails for reasons a platform engineer sees every week:

- **One compromise reaches everything.** A phished laptop on the VPN, a vulnerable
  internal web app or a malicious package in a CI job lands *inside*. From there, flat
  trust lets the attacker move sideways (lateral movement) to whatever answers on the
  network.
- **The network has no single inside any more.** Services run in several clouds and
  regions, people work from home and phones, CI runners and SaaS tools call your APIs.
  Stretching the perimeter around all of that (site-to-site VPNs, peering, allow-listed
  NAT addresses) makes "inside" huge and meaningless.
- **Addresses aren't identities.** A source IP says where a packet came from, not who sent
  it or whether that machine is healthy. In Kubernetes, pod IPs are reused within minutes;
  behind NAT, thousands of users share one address.
- **Trust is decided once, at connection time.** A VPN session authenticated eight hours
  ago, on a device whose state nobody checked since, still carries full access.

### Zero trust in one paragraph

**Zero trust** is a set of principles in which no user, device or workload is trusted
because of its network location. Every request to a resource is authenticated and
authorized on its own, using the identity of the caller and as much context as is
available (device health, time, behaviour, how recently and how strongly the user
authenticated). Access is the least needed, granted per resource and per session, and
the design assumes an attacker is already inside, so it limits what any one compromise
reaches and records everything. The network still matters (it's a layer of defence), but
it never grants access on its own.

### NIST SP 800-207: the vocabulary

NIST Special Publication 800-207, *Zero Trust Architecture* (2020), is the reference most
programmes and auditors use. Learn its terms; they make design discussions precise.

**The seven tenets** (paraphrased):

1. All data sources and computing services are **resources**: servers, SaaS, a personal
   device on the network, a function.
2. **All communication is secured regardless of network location.** A request from inside
   gets the same authentication and encryption as one from the internet.
3. Access to each resource is granted **per session**, and trust in the requester is
   evaluated before access is granted, with **least privilege**.
4. Access is decided by **dynamic policy**: the client's identity, the application or
   service, the requesting asset's state, and behavioural and environmental attributes.
5. The enterprise **monitors and measures the integrity and security posture** of all
   owned and associated assets; no asset is inherently trusted.
6. Authentication and authorization are **dynamic and strictly enforced before access**:
   a constant cycle of obtaining access, scanning, assessing threats, adapting and
   re-evaluating (for example, re-authentication during a session).
7. The enterprise **collects as much information as possible** about assets, network
   infrastructure and communications, and uses it to improve its security posture.

**The logical components:**

```
                         control plane
   +---------------------------------------------------------+
   |  PDP = Policy Engine (PE) + Policy Administrator (PA)   |
   |     ^ signals: IdP, device inventory/MDM, threat intel, |
   |       activity logs, data classification, compliance    |
   +---------------------------|-----------------------------+
                               | allow / deny, set up / tear down
   subject --> [ Policy Enforcement Point (PEP) ] --> resource
   (user,         data plane: a proxy, gateway,
    device,       sidecar, agent on the host
    workload)
```

- **Policy Engine (PE):** makes the decision. It runs the **trust algorithm**: takes the
  request and the signals, applies policy, returns allow or deny (and possibly
  conditions).
- **Policy Administrator (PA):** acts on the decision. It establishes or shuts down the
  communication path, for example by issuing a session token or credential, or by telling
  the PEP to open the path. PE + PA together are the **Policy Decision Point (PDP)**.
- **Policy Enforcement Point (PEP):** sits in the data path in front of the resource and
  enforces the decision: lets the session through, blocks it, ends it. An identity-aware
  proxy, a mesh sidecar, an API gateway, a host agent.
- **Policy information points** (in SP 800-207's figures, the data sources): the identity
  provider, the device inventory, CDM (continuous diagnostics and mitigation) systems,
  threat intelligence, SIEM, PKI, industry compliance rules, data-access policy.

The **trust algorithm** can be *criteria-based* (every listed condition must hold:
"finance group, MFA, managed device") or *score-based* (a confidence score from many
signals compared with a threshold per resource). It can be *singular* (each request judged
alone) or *contextual* (it considers the subject's recent history, so an unusual burst of
requests changes the answer).

**Deployment approaches** (how the enterprise builds it):

| Approach | The main lever | Example |
|---|---|---|
| Enhanced identity governance | identity and attributes of users and workloads | IdP + identity-aware proxy; workload identity |
| Micro-segmentation | small network segments with gateways or host firewalls | Kubernetes NetworkPolicy, host firewalls, cloud firewall rules per workload |
| Network infrastructure and software-defined perimeters | an overlay that only connects authorized parties | service mesh, SDP/ZTNA products |

**Deployment models** (where the PEP sits): a **device agent/gateway** (an agent on the
client talks to a gateway in front of the resource), an **enclave gateway** (one gateway
in front of a group of resources), a **resource portal** (a single portal or proxy that
users reach; no agent needed, like an identity-aware proxy), and **device application
sandboxing** (the trusted app runs isolated on the device).

**SP 800-207A** (2023) applies the model to cloud-native systems: it splits policy into an
**identity tier** (service identities, mTLS, per-request authorization, usually a service
mesh plus SPIFFE identities) and a **network tier** (network policy and segmentation), and
expects both. Lessons 2-4 build exactly those tiers.

### Five ideas that do the work

- **Identity everywhere.** Users authenticate to an IdP with strong MFA; devices have an
  identity (a certificate or an enrolment record); workloads have an identity issued by
  the platform (l02). Every request carries one, and the PEP verifies it cryptographically.
- **Least privilege, per resource.** Grants name a resource and an action, not "the
  production network". A role that can read payroll can't also deploy.
- **Context, re-evaluated.** The decision uses how recently and how strongly the user
  authenticated, whether the device is managed, patched and encrypted, and anything
  unusual. Sessions are short; credentials expire in minutes or hours, not months.
- **Assume breach.** Design as if one pod, laptop or credential is already in an attacker's
  hands: what can it reach, how fast do you notice, how quickly can you revoke it?
  Segmentation, short lifetimes and logging are the answers.
- **Default deny, explicit allow.** Nothing is reachable unless a policy says so, and the
  policy is code: reviewed, tested and versioned like everything else.

### What zero trust is not

- **Not a product.** Products implement parts (a proxy, a mesh, a device agent). If a
  vendor's "zero trust" still trusts everything once you're connected, it's a VPN.
- **Not "no network controls".** Network segmentation stays as defence in depth; it just
  stops being the thing that grants access.
- **Not all or nothing.** Real programmes migrate one application or one service path at a
  time. The useful question is "which resources still trust network location?"

### Writing policy as a PDP sees it

A PDP evaluates a request: subject (user, groups, authentication strength and age),
device (managed, patch level, disk encryption), resource, action and environment (source
address, time). A rule that tests the source address is the old perimeter wearing new
clothes. A rule that tests group membership and nothing else ignores device and session
context. Most policy engines combine rules one of two ways:

- **First match:** rules are ordered; the first that matches decides. Order is part of the
  policy, and a broad allow placed early silently wins.
- **Deny overrides:** any matching deny wins; otherwise any matching allow; otherwise
  default deny. Order doesn't matter, which makes rules easier to review independently.
  Istio's `AuthorizationPolicy` (DENY before ALLOW) and most cloud IAM deny policies work
  this way.

## Try it

You need Python 3.11 or newer (for `tomllib`). The challenge ships a tiny PDP; use it here.

```bash
cd 24-zero-trust/l01-zero-trust-model/challenge
./setup.sh
python3 pdp.py --policy work/policy.toml examples/office-payroll.json
```

You should see `"decision": "allow"` via `corp-network`: a user in no groups, with no MFA,
on an unmanaged, unpatched device, may **write payroll**, because the request came from a
`10.x` address. Now the same person from home:

```bash
sed 's/10.8.0.23/203.0.113.9/' examples/office-payroll.json | python3 pdp.py --policy work/policy.toml -
```

`deny`, via `(default deny)`. Same person, same device, same request: the only thing that
changed is the network, and it flipped the answer. That is the property the challenge
removes. Look at `examples/remote-wiki.json` too and predict its answer before you run it.

Leave `work/` for the challenge (or `rm -rf work` and run `./setup.sh` again later).

## Common mistakes

- **Translating the VPN into an allow rule.** "Office and VPN ranges are trusted" survives
  every migration unless someone deletes it on purpose. Search policies for CIDRs.
- **Identity without context.** "Group finance may read payroll" lets a finance user's
  stolen session cookie, replayed from anywhere, read payroll.
- **One long session.** Authenticating once a day and never re-checking. Tenet 6 is about
  re-evaluation; short sessions and step-up authentication for sensitive actions are how
  you get it.
- **Exceptions that never expire.** "Temporarily" allowing contractors from any device.
  Put an owner and an end date on every exception.
- **Calling it done at the network.** Micro-segmentation alone is the network tier;
  without identity at the request level, anything inside a segment trusts anything else
  inside it.
- **No logging of decisions.** Without decision logs you can't answer "who accessed
  payroll last week" or tune the policy (tenet 7).

## AWS ↔ GCP

| Concept | GCP | AWS |
|---|---|---|
| User access to apps without a VPN | Identity-Aware Proxy; Chrome Enterprise Premium (formerly BeyondCorp Enterprise) | AWS Verified Access |
| Context in decisions | Access Context Manager access levels (device, IP, region); IAM Conditions | Verified Access trust providers (identity and device); IAM condition keys |
| Policy engine for apps | IAP + IAM | Amazon Verified Permissions (Cedar policies) |
| Short-lived workload credentials | Workload Identity Federation (and for GKE) | IAM roles (STS), IAM Roles Anywhere, EKS Pod Identity |

l06 covers both clouds in detail.

## Check yourself

1. Name the three logical components of SP 800-207's architecture and what each does.
2. A user's laptop is compromised while on the VPN. What does the perimeter model let the
   attacker do next that a zero-trust design doesn't?
3. Why is a source IP a poor signal of identity, both for users and for pods?
4. What's the difference between a criteria-based and a score-based trust algorithm?
5. In a deny-overrides policy, where does a "suspended accounts" deny rule have to go?
6. SP 800-207A splits cloud-native policy into two tiers. What are they, and which
   mechanisms implement each in Kubernetes?

<details>
<summary>Answers</summary>

1. The policy engine decides (runs the trust algorithm over the request and signals); the
   policy administrator acts on the decision (sets up or tears down the session, issues
   credentials, instructs the PEP); the policy enforcement point sits in the data path and
   enforces it. PE + PA form the PDP.
2. Reach every internal service that trusts the network: scan, log in to admin pages that
   skip auth on internal ranges, connect to databases. In a zero-trust design every one of
   those requests needs the user's identity, passes device checks and is authorized per
   resource, so a foothold on the network alone gets nothing.
3. Addresses describe location, not who sent a packet. NAT puts many users behind one
   address; VPN users get internal addresses from anywhere; pod IPs are reassigned within
   minutes, so yesterday's address may be a different workload today.
4. Criteria-based: a fixed set of conditions that all have to hold. Score-based: many
   signals combine into a confidence value, compared with a threshold for the resource.
5. Anywhere. Deny overrides any allow regardless of order. (In a first-match engine it
   would have to come first.)
6. The identity tier (workload identity, mTLS, per-request authorization by service
   identity: SPIFFE IDs, a service mesh's authorization policies) and the network tier
   (segmentation: NetworkPolicy, firewall rules).

</details>

## The challenge

[challenge/README.md](challenge/README.md): the access policy from the VPN era trusts the
office network. Rewrite it so every decision depends on identity, device and session, and
none on where the request comes from.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- NIST [SP 800-207, Zero Trust Architecture](https://csrc.nist.gov/pubs/sp/800/207/final):
  section 2 (tenets), section 3 (components, approaches, deployment models, trust algorithm).
- NIST [SP 800-207A](https://csrc.nist.gov/pubs/sp/800/207/a/final): zero trust for
  cloud-native applications (identity tier and network tier).
- Google: [BeyondCorp research papers](https://research.google/pubs/?q=beyondcorp), starting
  with "BeyondCorp: A New Approach to Enterprise Security" (2014).
- CISA [Zero Trust Maturity Model](https://www.cisa.gov/zero-trust-maturity-model): the five
  pillars and maturity stages many programmes report against.
- Earlier in this course: [11/l01](../../11-devsecops/l01-threat-modeling-and-controls/)
  (controls and FedRAMP) for where zero trust sits among compliance controls.
