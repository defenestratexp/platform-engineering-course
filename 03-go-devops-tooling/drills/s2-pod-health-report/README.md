# Scripting: which pods are sick, cluster-wide

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From a teammate, in the platform channel:

> Every morning I run `kubectl get pods -A` and eyeball 2,000 lines for anything
> restarting or not Ready. Can you write me something that takes
> `kubectl get pods -A -o json` and prints just the problem pods, grouped by namespace,
> worst first? I want to paste the output into the standup doc, so the format has to
> be exactly the same every day.

This is a timed coding exercise in the style of a HackerRank screen. Write it in
`solve.py` (Python 3, standard library only). If you would rather use Bash (with `jq`),
delete `solve.py` and write `solve.sh`; `verify.sh` uses `solve.sh` when it exists.

## Input

Your program is run as `python3 solve.py N` (or `bash solve.sh N`), with the output of
`kubectl get pods -A -o json` on **stdin**. `N` is the restart threshold, an integer
`N >= 0`. The JSON is always well-formed; the fields you need are:

- `.items[]`: the pods (possibly none).
- `.metadata.name`, `.metadata.namespace`
- `.spec.containers[]`: the pod's (non-init) containers.
- `.status.phase`: `Pending`, `Running`, `Succeeded`, `Failed` or `Unknown`.
- `.status.conditions[]`: objects with `type` and `status`. May be missing.
- `.status.containerStatuses[]`: objects with `ready` (bool) and `restartCount` (int),
  for the regular containers. May be missing (for example on a pod that hasn't started).
- `.status.initContainerStatuses[]`: the init containers. **Ignore these.**

## Rules

- Pods with phase `Succeeded` are ignored completely: not reported, not counted.
- Every other pod is **considered**. For each one:
  - `restarts` = the sum of `restartCount` over `containerStatuses` (0 if missing).
  - `ready` = `<x>/<y>`, where `x` is the number of `containerStatuses` with
    `ready: true` and `y` is the number of entries in `spec.containers`.
  - The pod is **Ready** only if it has a condition with `type` `"Ready"` and `status`
    `"True"`. Anything else, including no conditions at all, is not Ready.
- A considered pod is **flagged** if `restarts > N` (flag `RESTARTS`), or if it is not
  Ready (flag `NOT_READY`), or both.

## Output

For each namespace with at least one flagged pod, in ascending byte order of the
namespace name (plain `strcmp` order, not locale order):

```
<namespace> <number of flagged pods in it>
  <pod name> restarts=<restarts> ready=<x>/<y> <flags>
```

Pod lines are indented two spaces and sorted by `restarts` descending, then by pod name
in ascending byte order. `<flags>` is `RESTARTS`, `NOT_READY`, or `RESTARTS,NOT_READY`
(in that order). Namespaces with no flagged pods are not printed.

Then always one final line: `total <flagged>/<considered>`.

Nothing else on stdout. Exit 0.

## Worked example

Input, `N=4` (trimmed to the fields that matter):

```json
{
  "apiVersion": "v1",
  "kind": "List",
  "items": [
    {
      "metadata": {"name": "cart-7d9f-x2k4q", "namespace": "shop"},
      "spec": {"containers": [{"name": "cart"}, {"name": "envoy"}]},
      "status": {
        "phase": "Running",
        "conditions": [{"type": "Ready", "status": "True"}],
        "containerStatuses": [
          {"name": "cart", "ready": true, "restartCount": 3},
          {"name": "envoy", "ready": true, "restartCount": 2}
        ]
      }
    },
    {
      "metadata": {"name": "web-5c4b-8hh2m", "namespace": "shop"},
      "spec": {"containers": [{"name": "web"}]},
      "status": {
        "phase": "Running",
        "conditions": [{"type": "Ready", "status": "False"}],
        "containerStatuses": [{"name": "web", "ready": false, "restartCount": 0}]
      }
    },
    {
      "metadata": {"name": "coredns-6f9c-p8d2r", "namespace": "kube-system"},
      "spec": {"containers": [{"name": "coredns"}]},
      "status": {
        "phase": "Running",
        "conditions": [{"type": "Ready", "status": "True"}],
        "containerStatuses": [{"name": "coredns", "ready": true, "restartCount": 1}]
      }
    },
    {
      "metadata": {"name": "report-29321-abcde", "namespace": "batch"},
      "spec": {"containers": [{"name": "report"}]},
      "status": {
        "phase": "Succeeded",
        "conditions": [{"type": "Ready", "status": "False"}],
        "containerStatuses": [{"name": "report", "ready": false, "restartCount": 0}]
      }
    }
  ]
}
```

Output:

```
shop 2
  cart-7d9f-x2k4q restarts=5 ready=2/2 RESTARTS
  web-5c4b-8hh2m restarts=0 ready=0/1 NOT_READY
total 2/3
```

`cart` restarted 3 + 2 = 5 times across its containers, which is over 4. `coredns` is
Ready with 1 restart, so `kube-system` doesn't appear. The `Succeeded` pod is ignored, so
three pods were considered.

## Setup

```bash
./setup.sh      # writes a 40-pod practice input to sample/pods.json
python3 solve.py 3 < sample/pods.json
```

Real practice input is also one command away:
`kubectl --context k3d-practice get pods -A -o json`.

## Grading

```bash
./verify.sh
```

Runs your program against hidden test cases (including an empty pod list, ties, odd pod
states, and 2,000 pods) and compares the output exactly. Each case's input and your
output are left in `.verify-last/<case>/` so you can debug a failure. Exit 2 means
`solve.py` is still the stub.

Keep notes in `MY-NOTES.md` as you go: how you approached it, what you tested, what
you'd change with more time. In the interview, narrating that is half the score.

## Rules of the drill

- **No AI assistance.**
- Talk through your approach out loud before you type, the way you would on a screen.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
