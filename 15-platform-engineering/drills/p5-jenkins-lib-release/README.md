# Platform SDK: version the Jenkins shared library and deprecate a flag

**Budget:** ~2.5h  ·  **Needs:** Docker, git, make
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f03](../../../00-fundamentals/f03-git/)

## Setup

```bash
./setup.sh      # creates work/jenkins-shared-lib (never overwrites it)
```

## The ask

`./setup.sh` creates `work/jenkins-shared-lib`: a git repo holding a small Jenkins shared
library that every pipeline in the company uses to push build status to ntfy (read its
README). Set `JENKINS_LIB_DIR` before running setup or verify to use another location. Today:

- Jenkins loads it at **`main`** (Global Pipeline Libraries, default version `main`), so every
  push to main changes every pipeline on its next build. There are no tags and no changelog.
- `notifyJenkinsBuild(onlyOnStatusChange: false)` is a boolean that can't grow, and
  `notifyOnFailure` exists because of that.
- The README says: "There is no unit-test scaffolding yet."

Make it a library other teams could safely depend on:

1. Tag the current state **`v1.0.0`**, unchanged.
2. Release **`v1.1.0`** with:
   - `notifyJenkinsBuild(notifyOn: 'change' | 'always' | 'failure')`. `change` is today's
     default behaviour; `always` notifies every result; `failure` notifies every non-SUCCESS
     result and never a SUCCESS, not even a recovery.
   - `Ntfy.shouldNotify(String current, String previous, String notifyOn)`; an unknown
     `notifyOn` throws `IllegalArgumentException`.
   - **The deprecation:** `onlyOnStatusChange` still works exactly as before (`true` = `change`,
     `false` = `always`) but the step `echo`es a warning containing the word `deprecated`. The
     boolean `Ntfy.shouldNotify` overload still works and carries `@Deprecated`.
   - Passing both `onlyOnStatusChange` and `notifyOn`, or an unknown `notifyOn`, calls
     `error(...)` and sends nothing.
   - `make test`: your tests, runnable from a clean checkout (Docker is fine, e.g. the
     `groovy:4.0-jdk21` image). Put them under `test/`.
   - `CHANGELOG.md` (Keep a Changelog): `## [1.1.0] - YYYY-MM-DD` with a `### Deprecated` entry
     for `onlyOnStatusChange` that says when it goes away, and `## [1.0.0] - ...`.
   - `vars/notifyJenkinsBuild.txt` (the Pipeline Syntax help) documents `notifyOn` and the
     deprecation. `README.md` shows consumers pinning a release:
     `@Library('jenkins-shared-lib@v1.1.0') _`.

Work on a branch and tag from it. **In real life, don't merge to main or change Jenkins until
verify passes**: main is what every pipeline loads, while pushing tags is harmless. Moving the
consuming Jenkinsfiles to a pinned version, or changing the library's default version in
Jenkins, is a separate, announced change; write down in MY-NOTES how you'd roll it out.

## What verify.sh checks

Against `git archive` copies of your **tags** (not your working tree):

1. `acceptance.groovy` "old" at v1.0.0 **and** v1.1.0: the v1 behaviour every existing
   Jenkinsfile relies on is unchanged. It runs `vars/notifyJenkinsBuild.groovy` in a tiny fake
   pipeline (`env`, `currentBuild`, `echo`, `error`, `notifyNtfy` as closures): read it, it's
   the idea behind JenkinsPipelineUnit in 40 lines.
2. "new" at v1.1.0: the `notifyOn` table, the exception, `@Deprecated`, the warning, `error()`.
3. `make test` passes at v1.1.0.
4. **Your tests have teeth:** `stubs/always-true.groovy` and `stubs/mode-ignored.groovy` are
   deliberately wrong `Ntfy` classes. Each replaces your `Ntfy.groovy` in turn, and `make test`
   must **fail** with it in place.
5. CHANGELOG, step help, README pin.

## Read first

- jenkins.io/doc/book/pipeline/shared-libraries: `@Library('lib@version')`, default version
  and "Allow default version to be overridden", load implicitly, `src/` vs `vars/`, and the
  trusted-library warning (anyone who can push to it can run code on the controller).
- JenkinsPipelineUnit README (github.com/jenkinsci/JenkinsPipelineUnit): `BasePipelineTest`,
  `registerAllowedMethod`, `registerSharedLibrary`. Optional here, standard in real life.
- docs.github.com, "Reusing workflows": `uses: org/repo/.github/workflows/x.yml@<ref>`, pin to a
  SHA or tag. Same problem, GitHub's answer.
- *Software Engineering at Google*, ch 15 Deprecation (advisory vs compulsory deprecation).

## Rules

- **No AI assistance.** Write the deprecation timeline in MY-NOTES.md before you write code.
- Don't move a tag after verify has seen it; cut a patch release instead.

## Done when

`verify.sh` prints PASS **and** you can say: why `@Library('...')` at `main` is a risk; how a
pipeline team finds out about the deprecation (build log warning, changelog, the help page)
and how long they have; and how you'd know when nobody uses `onlyOnStatusChange` any more,
so 2.0.0 can remove it (search every Jenkinsfile, or count the warning in build logs).
