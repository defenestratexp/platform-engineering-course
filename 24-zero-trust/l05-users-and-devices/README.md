# l05 Users and devices: identity-aware access without a VPN

By the end you can explain the BeyondCorp model (access decided per request by user,
device and context at a proxy, from any network), put an identity-aware proxy in front of
an internal app with an OIDC identity provider, and close the usual holes: anyone in the
IdP gets in, health-check bypasses, apps reachable around the proxy, sessions that never
end. You can also place SASE, SSE and ZTNA products on the same map.

## Why it matters on a platform team

Internal tools (dashboards, Argo CD, Grafana, admin pages, runbooks) are where attackers
go after a phished laptop. The VPN model puts all of them one hop away from anyone who gets
on the network. An identity-aware proxy puts each tool behind a login with MFA and device
checks, works the same from the office and from home, and produces an access log per
request. Platform teams usually own that proxy (IAP on GCP, or oauth2-proxy and an ingress
controller in-cluster) and the pattern every internal app follows to sit behind it.

## Concepts

### BeyondCorp: the model

BeyondCorp is Google's internal programme (described in a series of papers from 2014) to
move every employee's access off the privileged corporate network. Its essentials:

- **The network grants nothing.** Corporate offices are put on an *unprivileged* network,
  no different from a café's. Being in the building gets you internet access, nothing else.
- **Every app is behind an access proxy.** Users reach internal apps on public DNS names;
  the proxy terminates TLS, authenticates the user (SSO with strong MFA) and asks an
  **access control engine** whether this user, on this device, may use this app now.
- **Devices have identities and a trust tier.** A device inventory knows every managed
  device; each holds a device certificate. A trust-inference step assigns a tier from its
  state (OS version, patch level, disk encryption, screen lock, management agent), and
  each app requires a minimum tier.
- **Decisions are per request and re-evaluated.** If the device falls behind on patches,
  its tier drops and access to sensitive apps stops, without anyone revoking anything.

In SP 800-207 terms (l01), the access proxy is the PEP, the access control engine is the
PE, and the device inventory, IdP and trust inference are policy information points. This
is the **resource portal** deployment model.

### The identity-aware proxy pattern

```
 browser --HTTPS--> [ identity-aware proxy (PEP) ] --> app (trusts only the proxy)
    |                   |  1. no session? redirect to IdP
    |                   |  4. check user/group/device/context -> 403 or forward
    |                   v     + identity headers / signed assertion
    +---- login ---> [ IdP (OIDC) ] 2. password + MFA  3. code -> tokens -> proxy
```

The flow with OIDC (OpenID Connect, an identity layer on OAuth 2.0):

1. No session cookie: the proxy redirects the browser to the IdP's authorization
   endpoint with its `client_id`, `redirect_uri`, the scopes it wants (`openid email`) and a
   random `state` it also stores in a cookie (CSRF protection).
2. The user authenticates at the IdP (password, MFA, perhaps a device check).
3. The IdP redirects back to the proxy's callback with a short-lived authorization
   `code`. The proxy, server to server, exchanges it (with its client secret) for an
   **ID token**: a JWT signed by the IdP, saying who the user is (`sub`, `email`), for
   which client (`aud`), until when (`exp`).
4. The proxy validates the token, applies its policy (allowed domains, groups, emails),
   creates a session (an encrypted cookie, or a server-side session store) and forwards
   requests to the app with the identity attached.

The proxy has two jobs and you need both: **authentication** (is this alice?) and
**authorization** (may alice use this app?). An IdP that holds every employee, contractor
and partner account authenticates them all; the proxy's policy is what narrows that.

### The four holes

Every identity-aware proxy deployment needs these checked:

1. **Authorization too broad.** "Anyone who can log in" is everyone in the IdP, which
   often includes contractors, partners and test accounts. Restrict by group (best),
   domain or explicit list.
2. **Bypass routes.** Health checks and static assets often skip authentication. A
   skip rule must match exactly those paths: an unanchored regex like `healthz` also
   matches `/admin/healthz-report` and `/anything?healthz`.
3. **A way around the proxy.** If the app is reachable directly (a Service, a NodePort,
   a public IP) and trusts identity headers such as `X-Forwarded-Email`, anyone who can
   reach it can claim to be anyone. Two fixes, best together: make the app unreachable
   except from the proxy (NetworkPolicy, firewall), and have the app verify a **signed**
   assertion instead of a plain header (Google's IAP sends a signed JWT in
   `x-goog-iap-jwt-assertion`; oauth2-proxy can pass the ID token).
4. **Sessions that don't end.** A 30-day cookie is a 30-day credential, valid after the
   person leaves, after the laptop is stolen, after the device falls out of compliance.
   Keep sessions to hours, refresh them against the IdP so revocation takes effect, and
   require recent authentication for sensitive actions.

### Device posture

Identity alone can't tell alice's managed laptop from alice's credentials on an attacker's
machine. Device signals close that gap:

- **Device identity:** a certificate issued at enrolment (often in hardware: TPM, Secure
  Enclave), presented in mutual TLS to the proxy, or an agent that reports a device ID.
- **Posture:** OS version and patch age, disk encryption, screen lock, firewall, EDR agent
  running, corporate ownership. Collected by an endpoint agent or the MDM and evaluated by
  the policy engine.
- **Policy by sensitivity:** the wiki from any device with MFA; payroll only from managed,
  encrypted, recently patched devices (exactly l01's contract).

On GCP, Endpoint Verification reports device attributes, and Access Context Manager
**access levels** turn them into conditions IAP checks (l06). Device-based access levels
are a Chrome Enterprise Premium (formerly BeyondCorp Enterprise) feature; check current
licensing. Device posture isn't something this lab can simulate honestly, so the
challenge focuses on the four holes.

### Short-lived credentials everywhere

The same principle applies beyond the browser:

- **SSH:** no long-lived keys in `authorized_keys`. Short-lived SSH certificates from a
  CA, or (on GCP) OS Login with IAP TCP forwarding, so SSH goes through the same identity
  checks and never needs a public IP or a port open to the internet.
- **Cloud CLIs:** user credentials via SSO that expire in hours (`gcloud` tokens last an
  hour; AWS IAM Identity Center sessions are configurable).
- **Kubernetes:** OIDC login to the API server (or the cloud's IAM integration) instead of
  static kubeconfigs with client certificates that can't be revoked.
- **Break-glass:** an emergency path exists, is logged, alerts when used, and is tested.

### Why not just a better VPN?

A VPN authenticates once and then grants a network. Even with MFA and posture checks at
connect time, it hands the user (and any malware on the device) every address the routes
allow, for the whole session. ZTNA-style access grants one application at a time, checks
every request, and never puts the device on the internal network. Some protocols still
need network-level access (legacy thick clients, some databases); there, an agent-based
connector that tunnels only to named apps is the usual compromise.

### How vendors package this: SASE, SSE, ZTNA

The market uses a few overlapping terms. Vendor-neutral definitions:

| Term | What it means | Typical components |
|---|---|---|
| **ZTNA** (zero trust network access) | Access to specific private applications, brokered per user and device, without network-level access. The commercial form of the identity-aware proxy (resource portal) and of agent-plus-connector designs (device agent/gateway). | a cloud broker, an endpoint agent (optional for web apps), connectors next to the apps that dial out to the broker |
| **SSE** (security service edge) | Security services delivered from the provider's cloud: ZTNA plus a secure web gateway (SWG) for internet traffic, a cloud access security broker (CASB) for SaaS, data loss prevention, sometimes firewall as a service. | one agent and one policy console for all user traffic |
| **SASE** (secure access service edge) | SSE combined with the networking side (SD-WAN for branch offices) as one cloud service. | SSE + SD-WAN |

Questions that cut through a pitch: where does the policy decision happen and what
signals does it use; is access per application or per network; what's the session
lifetime and is it re-evaluated; how do apps learn who the user is (signed assertion?);
what happens to traffic when the vendor's cloud is down; and can you export decision logs.
Cloud providers' native options (IAP, Verified Access) cover the "apps in my cloud" part
well; the SSE products cover users' internet and SaaS traffic too.

## Try it

The challenge's environment has everything: an IdP (Dex), oauth2-proxy and a wiki, on the
`practice` cluster. Set it up and trace one login hop by hop (this doesn't give away the
challenge; the symptoms are in its ticket anyway):

```bash
cd 24-zero-trust/l05-users-and-devices/challenge
./setup.sh
alias k='kubectl --context k3d-practice -n m24-l05'
b() { k exec -i deploy/browser -- python3 - "$@" < browser.py; }
b get http://wiki.m24-l05.svc.cluster.local/ | jq .
```

A `302` whose `location` is Dex's `/dex/auth` endpoint, carrying `client_id=wiki`, the
`redirect_uri` (the proxy's `/oauth2/callback`), `scope=openid email profile` and a
`state`. Follow it yourself:

```bash
LOC=$(b get http://wiki.m24-l05.svc.cluster.local/ | jq -r .location)
b get "$LOC" | jq '{status, location}'
```

Dex sends you on to its password connector (`/dex/auth/local?...`), which serves the
login form. The full flow, automated as a browser would do it:

```bash
b login alice@example.com zt-lab-password http://wiki.m24-l05.svc.cluster.local/ | jq .
k logs deploy/oauth2-proxy | tail -3
k logs deploy/dex | grep 'login successful' | tail -1
```

You see alice's page from the wiki, how long her session cookie lasts, the proxy's access
log line with her email, and the IdP's record of the login. Both logs are the raw material
for tenet 7.

Keep the environment for the challenge, or `./teardown.sh && rm -rf work` to reset.

## Common mistakes

- **"Any authenticated user"** as the authorization policy (`--email-domain=*`,
  `allAuthenticatedUsers`).
- **Unanchored skip-auth patterns** for health checks and static files.
- **Apps that trust plain identity headers** and are reachable around the proxy.
- **Month-long sessions** with no refresh against the IdP, so disabling a user in the IdP
  does nothing until the cookie expires.
- **Proxy callback and cookie domains too broad** (a cookie for `.example.com` is sent to
  every subdomain, including ones you don't control).
- **No MFA at the IdP**, or MFA that can be phished (SMS, push without number matching)
  for privileged apps; prefer FIDO2/WebAuthn security keys or passkeys.
- **Exempting "internal" traffic from the proxy.** The whole point is that there is no
  internal.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Identity-aware proxy for web apps | Identity-Aware Proxy on external/internal Application Load Balancers, Cloud Run, App Engine | AWS Verified Access; ALB authenticate-oidc actions (authentication only) |
| Device posture in decisions | Endpoint Verification + Access Context Manager access levels (Chrome Enterprise Premium) | Verified Access device trust providers (third-party EDR/MDM) |
| SSH without public IPs or keys | IAP TCP forwarding + OS Login | Systems Manager Session Manager; EC2 Instance Connect |
| Signed identity to the app | `x-goog-iap-jwt-assertion` (verify `aud` and signature) | Verified Access signed identity context header; ALB `x-amzn-oidc-data` JWT |

## Check yourself

1. In BeyondCorp, what grants access to an internal app, and what role does the office
   network play?
2. Walk through the OIDC authorization code flow between browser, proxy and IdP. Which
   step needs the client secret?
3. Why is "anyone who can log in to the IdP" usually the wrong policy?
4. The app trusts `X-Forwarded-Email`. Give two independent controls that stop a forged
   header.
5. What does a 30-day session cookie cost you when an employee leaves?
6. Define ZTNA, SSE and SASE in one line each.

<details>
<summary>Answers</summary>

1. The access proxy's per-request decision from user identity, group, device trust tier
   and context. The office network is unprivileged: it grants nothing.
2. The proxy redirects the browser to the IdP with client ID, redirect URI, scopes and
   state; the user authenticates; the IdP redirects back with a code; the proxy exchanges
   the code (server to server, with the client secret) for tokens, validates the ID token,
   applies policy and sets a session.
3. The IdP authenticates everyone it holds: contractors, partners, service and test
   accounts. Authentication isn't authorization; the app needs a group or list.
4. Make the app reachable only from the proxy (NetworkPolicy or firewall), and have the app
   verify a signed assertion (a JWT from the proxy or IdP) instead of a plain header.
5. Up to 30 days of access after they're disabled in the IdP (unless the proxy refreshes
   against the IdP), and the same for a stolen cookie.
6. ZTNA: per-application access brokered by identity and device, no network access. SSE:
   cloud-delivered security for users' traffic (ZTNA, SWG, CASB, DLP). SASE: SSE plus
   SD-WAN networking as one service.

</details>

## The challenge

[challenge/README.md](challenge/README.md): the wiki moved behind an identity-aware proxy,
and the audit found a partner account reading it, a health-check bypass, a way around the
proxy, and 30-day sessions.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- Google: [BeyondCorp research papers](https://research.google/pubs/?q=beyondcorp)
  ("A New Approach to Enterprise Security", "Design to Deployment at Google", "The Access
  Proxy", "Migrating to BeyondCorp").
- Google Cloud: [IAP overview](https://cloud.google.com/iap/docs/concepts-overview),
  [signed headers](https://cloud.google.com/iap/docs/signed-headers-howto),
  [Chrome Enterprise Premium overview](https://cloud.google.com/beyondcorp-enterprise/docs/overview).
- [OpenID Connect Core 1.0](https://openid.net/specs/openid-connect-core-1_0.html), sections
  3.1 (authorization code flow) and 2 (the ID token).
- oauth2-proxy: [configuration overview](https://oauth2-proxy.github.io/oauth2-proxy/configuration/overview).
- Dex: [getting started](https://dexidp.io/docs/getting-started/).
- AWS: [Verified Access](https://docs.aws.amazon.com/verified-access/latest/ug/what-is-verified-access.html).
- NIST [SP 800-207](https://csrc.nist.gov/pubs/sp/800/207/final), section 3.2.3 (resource
  portal deployment).
