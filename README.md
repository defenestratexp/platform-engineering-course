# Platform Engineering Course

A hands-on course in Go, Kubernetes, Terraform and cloud platform engineering, built for one
goal: walking onto a large cloud-native platform team (multi-region GKE, hundreds of
microservices, Terraform, Helm, Argo CD, Prometheus) and being useful in the first month.

Every lesson has two halves:

- **A tutorial** (`README.md`): the concepts, explained plainly, with the commands and code
  you need to try them.
- **A challenge** (`challenge/`): a task with a contract. You build something, or fix
  something that is genuinely broken, and `verify.sh` grades it from the outside. Any correct
  solution passes; the grader never checks *how* you did it.

## Start here

1. **[00 Fundamentals](00-fundamentals/)**. Do this first, even the parts that feel familiar.
   Everything later assumes it, and it includes the **troubleshooting method** that the rest
   of the course drills.
2. Follow [CURRICULUM.md](CURRICULUM.md) in order. It marks the **Week-1 track**: the
   lessons that matter most before a first day on a platform team.
3. Keep notes in each lesson's `MY-NOTES.md`. `verify.sh` grades the fix; your notes are where
   the understanding lives.

## Doing a challenge

```bash
cd 00-fundamentals/f10-troubleshooting-method/challenge
cat README.md     # the task or the symptom
./setup.sh        # build the starting state (when there is one)
#  ... work it, write MY-NOTES.md ...
./verify.sh       # PASS / FAIL
./teardown.sh     # clean up (when there is one)
```

`verify.sh` exit codes: `0` pass, `1` fail, `2` not runnable (a tool is missing, or the
cluster isn't up). A `2` is never your fault and never a fail.

## Rules for the challenges

- **No AI assistance while working a challenge.** Real incidents and live interviews don't
  come with a copilot. Use docs, `--help`, `man`, `go doc`, `kubectl explain`.
- **Narrate.** Say what you expect to see before you run a command, then compare.
- **One change at a time.** If you change three things and it works, you learned nothing.
- **`verify.sh` is the grade.** Don't self-grade, and never edit `verify.sh` or `lib/`.

## What you need

| Tool | Version | Used from |
|---|---|---|
| Go | 1.25+ (tested on 1.27) | 00, 01-03, 13-14 |
| Docker | 24+ | 00, 04 |
| k3d + kubectl | k3d 5.x, kubectl within one minor of the cluster | 00, 05-07, 10-13, 24 |
| Terraform | 1.9+ | 00, 08-09, 24 |
| Helm | 3.x | 07, 10 |
| AWS CLI / gcloud | current | 09 (cloud labs only) |
| curl, jq, openssl, dig | any | throughout |

Local Kubernetes challenges expect a k3d cluster named `practice`
(`k3d cluster create practice --agents 1`). Override with `DRILL_KUBE_CONTEXT`. Modules that
install cluster-wide components (10, 19, 24) create their own throwaway k3d cluster instead;
the module README names it, and its `teardown.sh` deletes it.

### Cloud labs cost money

Labs that need a real cloud account (EKS, GKE, IAM, serverless) are marked **☁ cloud** in
their README with an estimated cost per hour. They are **built and destroyed with
Terraform** from the lab's `infra/` directory. Always finish with `./teardown.sh`, which runs
`terraform destroy` and then checks nothing billable is left.

## Repository layout

```
00-fundamentals/        the floor everything else stands on
01-go-core/ ...         numbered modules, in study order (see CURRICULUM.md)
  lNN-topic/
    README.md           the tutorial
    challenge/          README.md, setup.sh, verify.sh, teardown.sh, MY-NOTES.md
lib/drill.sh            shared verify helpers (exit-code contract, waits, k8s/compose checks)
docs/                   diagrams and reference sheets
```

## Sources

Lessons are original writing and original code. Each lesson's **Further reading** section
lists the book chapters and official documentation it draws on, so you can go deeper. No book
text, code listings or exercises are reproduced here.
