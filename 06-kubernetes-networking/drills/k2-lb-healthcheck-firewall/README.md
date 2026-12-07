# LB: every backend marked down after the firewall change

**Budget:** ~30m  ·  **Needs:** Docker + Compose, curl
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)

## Symptom

Pager, 14:05, ten minutes after change CHG-3190 ("catalog-web: host firewall hardening,
default deny inbound") was marked complete:

> **[FIRING] catalog-web: 0/2 backends healthy on edge-lb.** Users get
> `503 Service Unavailable`.

From the change thread:

> - Change owner: "Rollout was clean. I tested from the LB box afterwards and port 8080 on
>   both backends answers fine. The app is up."
> - App team: "Nothing deployed on our side today. `docker compose logs web1` looks normal."
> - Security: "Rolling back the hardening is not an option. The reporting jobs that share
>   that network were hitting the backends directly, which is why CHG-3190 exists."

## Setup

```bash
./setup.sh
```

The first run builds a small backend image (alpine, python3, iptables) and needs the Alpine
package mirror. Compose project `drill-k2`:

| Service | Address | What it is |
| --- | --- | --- |
| `lb` | `172.31.74.10`; `127.0.0.1:9446`, stats `127.0.0.1:9447/stats` | edge-lb (haproxy), config in `lb/haproxy.cfg` |
| `web1`, `web2` | `172.31.74.21`, `172.31.74.22` | catalog-web backends |
| `reports` | `172.31.74.66` | the reporting job's container |

Each backend loads its host firewall from `firewall/rules.v4` (`iptables-restore` format)
when it starts; `docker compose restart web1 web2` reapplies it. You can run `iptables`
inside a backend with `docker compose exec web1 iptables ...`. After editing the LB config,
`docker compose restart lb`.

```bash
curl -i http://127.0.0.1:9446/
```

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

`verify.sh` restarts the backends before grading, so the fix has to survive a restart.
Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS: both backends are healthy on the LB and users get 200, a backend
that reports itself unhealthy is still taken out of rotation, and the reporting job still
cannot reach the backends. You should be able to say why the change owner's test passed.

## Cleanup

```bash
./teardown.sh
```
