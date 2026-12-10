# l06 challenge: read the captures from the node that's gone

**Type:** investigation, graded offline. **Time:** 45-60 minutes. **Needs:** `python3`
(for `verify.sh`). No root, no cluster: the tool output was captured for you. Use `awk`,
`sort`, `uniq`, Python, whatever you like.

## The ticket

> **NODE-77** · Priority: medium
>
> Node `gke-pool-b-7` was "a bit slow at everything" for an hour this morning. Before the
> autoscaler replaced it, on-call ran five BCC tools on it for about ten seconds each and
> saved the output, plus a `ps` of the long-running processes. The node is gone; the files in
> `data/` are all we have. Write up what they show so the owning teams can act.

## Setup

```bash
./setup.sh          # copies starter/answers.json to work/
ls data/
```

| File | Captured with |
|---|---|
| `execsnoop.txt` | `execsnoop-bpfcc -T` |
| `ps.txt` | `ps -eo pid,ppid,comm` (long-running processes) |
| `opensnoop-failed.txt` | `opensnoop-bpfcc -T -x` |
| `biolatency.txt` | `biolatency-bpfcc -D 10 1` |
| `runqlat.txt` | `runqlat-bpfcc -p 5521 10 1` |
| `tcpretrans.txt` | `tcpretrans-bpfcc` |
| `probes.txt` | four probe specs a teammate proposed for a permanent retransmit counter |

## Contract: `work/answers.json`

```json
{
  "exec_storm_parent": "comm of the long-running process responsible for the most process executions in the capture, counting everything it caused",
  "failed_open_path": "the path that failed to open most often",
  "bimodal_disk": "the disk whose I/O latency has two distinct modes",
  "slow_mode_bucket_usecs": "integer: lower bound (us) of the bucket where that disk's slower mode peaks",
  "runq_p99_bucket_usecs": "integer: lower bound (us) of the runqlat bucket that contains the 99th percentile",
  "top_retrans_remote": "ip:port of the remote endpoint with the most retransmits in total",
  "stable_probe": "the letter in probes.txt that will keep working unchanged across kernel upgrades",
  "capabilities": ["the Linux capabilities that let a non-root process load and attach these tracing tools on a 5.8+ kernel, without CAP_SYS_ADMIN"]
}
```

## Done when

`./verify.sh` prints PASS. It names the fields that are wrong.

## Rules

- No AI assistance.
- Every answer gets the command (or the arithmetic) that produced it in `MY-NOTES.md`, so
  someone else can rerun it on the next capture.
- For each finding, write one line for the owning team: what you saw and what they should
  look at first.
- Don't edit `data/`, `answers.dat` or `verify.sh`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
