# Linux: checkout times out at random, and the rates service looks fine

**Budget:** ~35m  ·  **Needs:** Docker, sudo
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f02](../../f02-networking/)  ·  **Index:** [drills](../README.md)

## Symptom

From the payments on-call, 11:50 on Black Friday:

> Checkout on edge-01 can't price orders: most calls to the rates service time out
> after two seconds, and every so often one goes through in a few milliseconds. Rates
> itself is idle, no errors, its listen queue is empty, and a restart of the whole box
> changed nothing. The network team says there's no packet loss on the wire. The only
> change this week was the session pool we sized up for today's traffic.

**Requirements:** fresh connections from checkout to rates succeed, every time, in
milliseconds. The box's firewall policy stays as it is.

## Setup

```bash
./setup.sh          # asks for sudo: see "What this drill changes on the drill host" below
docker exec -it e11-edge sh        # you are now on edge-01
```

Everything runs in the container `e11-edge` (rates on `:9000`, the session pool, and
checkout traffic). The pool's settings are in `work/pool.conf` (mounted at `/etc/edge`).
The container has `conntrack`, `iptables`, `ss` and `sysctl`; the drill host has `sudo`, `dmesg` and
`journalctl`.

## Your job

Prove what is dropping the connections, with the counters and the log line that show
it, then fix it and run:

```bash
./verify.sh
```

`verify.sh` opens 200 fresh connections from inside edge-01 and fails on any that is
dropped or slow. In `MY-NOTES.md`, put the evidence (which counter, which log line) and
why the fix you chose is the right one; there is more than one.

## What this drill changes on the drill host

The kernel's connection-tracking limit, `net.netfilter.nf_conntrack_max`, can only be set
from the host's own network namespace: it is read-only inside every container, the k3d
nodes included, and one value applies to all of them. Each namespace counts its own
connections against it, so only a namespace whose own table fills is affected.
`setup.sh` therefore lowers the **host-wide** value to 4096 for the length of the drill,
after checking that no namespace on the drill host tracks more than 2048 connections (it refuses to
run otherwise). It saves the original in `.state/` the first time it runs, and
`./teardown.sh` puts it back. A reboot also restores the default.

The risk: while the drill is up, anything else on the drill host that opens more than 4096
concurrent tracked connections in one namespace would see the same drops. Don't leave it
set up overnight; run `./teardown.sh` when you're done.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can explain why the drops never showed up as errors
in the rates service or as loss on the wire, and why a box restart changed nothing.

## Cleanup

```bash
./teardown.sh       # restores nf_conntrack_max
```
