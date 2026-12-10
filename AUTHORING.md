# Authoring guide

How every lesson in this repo is written. Keep to it so the course reads as one thing.

## Layout

```
NN-module/
  README.md                 module overview: what it covers, lesson table, prerequisites
  lNN-short-slug/           (fNN- in 00-fundamentals)
    README.md               the tutorial
    challenge/
      README.md             the task: symptom or contract, setup, done-when, rules
      setup.sh              build the starting state (omit if none)
      verify.sh             objective grade, sources ../../../lib/drill.sh
      teardown.sh           clean up everything setup.sh made (omit if none)
      MY-NOTES.md           template the learner fills in
      (starter files, manifests/, infra/ for Terraform, go.mod ...)
```

`verify.sh` finds the library with:

```bash
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
```

**No leftover background processes.** If `setup.sh`, `verify.sh` or a "Try it" step starts
something in the background (`kubectl port-forward`, `kubectl proxy`, `python3 -m http.server`,
a test server), record its PID and stop it: `verify.sh` with a `trap ... EXIT`, everything else
in `teardown.sh`. Bind to `127.0.0.1` only. Check with `ss -tlnp` after a run.

Ported drills live in `NN-module/drills/<slug>/` and use the same `../../../lib/drill.sh`
(and `../../../lib/scripting.py` or `gitrepo.py` when they need a grader).

## The tutorial (`lNN-*/README.md`)

1. **Title and one-line goal.** "By the end you can …"
2. **Why it matters on a platform team.** Two or three sentences, concrete.
3. **Concepts.** Plain language, short paragraphs, small original examples. Explain the
   *mechanism*, not just the command: what actually happens, in what order, and which
   component does it.
4. **Try it.** Commands or code to run, with what you should expect to see.
5. **Common mistakes.** What goes wrong and how it shows up (the error text you'll see).
6. **AWS ↔ GCP** where cloud-specific: say what the equivalent is.
7. **Check yourself.** 4-6 questions, answers in a collapsed `<details>` block.
8. **Further reading.** Book + chapter, and official docs links.

Length: a tutorial should take 20-45 minutes to read and try. Split rather than sprawl.

## The challenge

- **Build-to-a-contract** (write a program, module or manifest that behaves a certain way) or
  **break/fix** (setup.sh builds something genuinely broken; the README gives only the
  symptom, written like a real ticket).
- `verify.sh` asserts **observable behaviour from the outside**: exit codes, program output,
  HTTP responses, `kubectl` state, `terraform` state or plan, `go test` results. It never
  greps for a particular edit. Any correct solution passes.
- Exit codes: `0` PASS, `1` FAIL, `2` NOT RUNNABLE (missing tool, cluster down). Use
  `pass`, `fail`, `unrunnable`, `require_*`, `wait_for`, `assert_*`, `kc` from `lib/drill.sh`.
- Kubernetes challenges use the k3d context `k3d-practice` (via `kc`) and **their own
  namespace** named after the lesson (`m05-l03`, `f07`), created by setup.sh and deleted by
  teardown.sh.
- Learner code lives **inside `challenge/`** (e.g. `challenge/work/`), created by the learner;
  starter files are fine. `verify.sh` builds and runs it.
- Go: target Go 1.25+, standard library first. Third-party modules only when the lesson is
  about them.
- **Cloud (☁) challenges:** all infrastructure in `challenge/infra/` as Terraform, created by
  `setup.sh` (`terraform apply`) and removed by `teardown.sh` (`terraform destroy` plus a check
  that nothing tagged `course=platform-engineering` remains). README states the cost per hour.
  Tag/label every resource `course=platform-engineering`. Never hard-code account IDs,
  project IDs or credentials.
- Test every challenge both ways before committing: from the starting state `verify.sh` must
  FAIL (exit 1), and after a correct solution it must PASS (exit 0). The solution itself is
  **not committed** to this repo.

## Writing rules

- **Original words and original code only.** Books inform the lessons; nothing is copied from
  them: no sentences, code listings, figures or exercises. Cite chapters in Further reading.
- No personal or employer details, internal hostnames, IPs or account IDs. Use
  `example.com`, `10.0.0.0/8` style ranges, and placeholders.
- No mention of who or what wrote the material. No AI attribution anywhere.
- Plain, direct English. Short sentences. Define a term the first time it appears.
- Every command shown must actually work as written on the tool versions in the README.
