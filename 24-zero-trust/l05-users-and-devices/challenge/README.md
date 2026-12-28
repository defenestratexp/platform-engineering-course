# l05 challenge: the wiki behind the proxy

**Type:** break/fix to a contract. **Time:** 45-60 minutes. **Needs:** the k3d cluster
`practice` (context `k3d-practice`), `jq`. Namespace `m24-l05`.

## The ticket

> **IT-2405** · Priority: high
>
> The internal wiki (incident runbooks, on-call notes) came off the VPN last week. It now
> sits behind an identity-aware proxy (oauth2-proxy) that logs people in through the
> company IdP. The access review found:
>
> - A partner contractor, `mallory@partner.example.net`, who has an IdP account for a
>   shared project, can read the wiki. Only `example.com` employees should.
> - Someone opened `/runbooks/healthz` without logging in and got a runbook page.
> - The wiki app itself can be called directly inside the cluster, and it believes
>   whatever `X-Forwarded-Email` it's sent.
> - Sessions last 30 days. Policy is 8 hours.
>
> The load balancer's health check (`GET /healthz`, no login) must keep working.

## Setup

```bash
./setup.sh
alias k='kubectl --context k3d-practice -n m24-l05'
b() { k exec -i deploy/browser -- python3 - "$@" < browser.py; }
b get http://wiki.m24-l05.svc.cluster.local/ | jq .                                    # no session
b login alice@example.com zt-lab-password http://wiki.m24-l05.svc.cluster.local/ | jq .   # a full login
```

| Component | What it is |
|---|---|
| `dex` | the IdP (OIDC issuer `http://dex.m24-l05.svc.cluster.local:5556/dex`); users `alice@example.com` and `mallory@partner.example.net`, both with password `zt-lab-password` |
| `oauth2-proxy` + Service `wiki` | the identity-aware proxy, at `http://wiki.m24-l05.svc.cluster.local/` |
| `wiki-app` | the app (port 8080); no authentication of its own |
| `browser` | a pod with Python; `browser.py` drives a login the way a browser would |

Your file is `work/proxy.yaml` (the proxy's Deployment and Service). Apply it with
`kubectl --context k3d-practice apply -f work/proxy.yaml`; you can add other objects to it
(or to new files in `work/`) as long as you apply them. Don't change `manifests/`
(the IdP, the app, the browser) or `browser.py`.

## The contract

- With no session, `GET /` redirects to the login (302) and shows no wiki content.
- `GET /healthz` answers 200 `ok` with no login. No other path shows wiki content without a
  login (`/runbooks/healthz`, `/healthz/../runbooks`, `/x-healthz` are tried).
- `alice@example.com` logs in and sees the wiki as herself.
- `mallory@partner.example.net` completes the login and gets 403.
- alice's session cookie expires within 8 hours.
- Nothing but the proxy can get wiki content from `wiki-app`: a pod calling it directly
  with a forged `X-Forwarded-Email: alice@example.com` gets nothing.

## Done when

`./verify.sh` prints PASS. It runs `browser.py` in the browser pod for every check above.

## Rules

- No AI assistance. `oauth2-proxy --help` (run it in the image:
  `docker run --rm quay.io/oauth2-proxy/oauth2-proxy:v7.15.6 --help`), the oauth2-proxy
  configuration docs and the lesson are your references.
- Fix the proxy's configuration and the cluster's network, not the app.
- In `MY-NOTES.md`, say which of the four holes in the lesson each finding is.

## Clean up

```bash
./teardown.sh        # deletes namespace m24-l05; work/ is kept
```
