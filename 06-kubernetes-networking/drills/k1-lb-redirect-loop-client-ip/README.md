# LB: the login page loops, and the audit log blames one address

**Budget:** ~35m  ·  **Needs:** Docker + Compose, openssl
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)

## Symptom

Two tickets landed the day after TLS moved off login-web and onto the new load balancer:

> **HELP-2207 (from support):** "Users can't sign in. The browser spins and then shows
> *ERR_TOO_MANY_REDIRECTS*. Clearing cookies does nothing."
<!-- next ticket -->
> **SEC-118 (from the security team):** "The login audit trail is useless since yesterday:
> every single request is logged as coming from `172.31.72.10`. We need the real user's
> address for lockouts and investigations. And before anyone 'fixes' it by trusting
> whatever address a request claims: the batch jobs share login-web's network, and we do not
> want them, or anyone, able to choose what lands in the audit log."

## Setup

```bash
./setup.sh
```

Compose project `drill-k1`:

| Service | Address | What it is |
| --- | --- | --- |
| `lb` | `172.31.71.10` (edge), `172.31.72.10` (backend); `127.0.0.1:9445` | the load balancer, config in `lb/nginx.conf` |
| `app` | `172.31.72.20:8000` | login-web, settings in `app/app.conf`, code in `app/app.py` |
| `client` | `172.31.71.50` (edge) | a user's laptop |
| `batch` | `172.31.72.66` (backend) | another team's workload on the backend network |

Reproduce what a user sees, from the user's laptop:

```bash
docker compose exec client curl -sv -L --max-redirs 5 --cacert /trust/drill-ca.crt \
    --resolve login.drill.test:443:172.31.71.10 https://login.drill.test/login
```

or from this machine with `--resolve login.drill.test:9445:127.0.0.1` and
`--cacert trust/drill-ca.crt`. The audit trail is login-web's output:
`docker compose logs app`. After editing a config, `docker compose restart lb` or `app`.

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS: a user reaches the login page over https, the audit log records the
user's own address, and neither a user nor the batch workload can make the audit log say
something else. You should be able to explain why it looped.

## Cleanup

```bash
./teardown.sh
```
