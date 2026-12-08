# l02 Scanning in pipelines

By the end you can say what SAST, dependency (SCA), secret, IaC and image scanning each
catch and miss, place each at the right point in a pipeline, write a gate that fails closed
on structured scanner output, and run an exception process (waivers with owners and expiry
dates, VEX statements) that doesn't quietly turn the gate off.

## Why it matters on a platform team

Tenant teams don't choose whether to scan; the platform's pipeline templates and required
checks decide that for them. That makes the gate the platform team's code, and its failure
modes the platform team's incidents: a gate that passes when a scanner crashes, a
severity threshold nobody can explain, or a waiver from last year that still hides a
critical finding. In a FedRAMP system the scan results are also monthly evidence (RA-5),
and the remediation clock (SI-2) starts when the scanner first reports a finding, not when
someone gets round to reading it.

## Concepts

### Five kinds of scanner, five different questions

| Scanner | Reads | Finds | Misses | Noise |
|---|---|---|---|---|
| **SAST** (static application security testing) | your source code | injection, unsafe deserialisation, weak crypto calls, missing auth checks, debug modes left on | anything about dependencies or deployment; flaws that need runtime context | high: it reasons about code paths it can't run, so tune rules per language |
| **SCA** (software composition analysis, dependency scanning) | lock files, package manifests, binaries' embedded module lists | known vulnerabilities (CVEs) in third-party packages, direct and transitive; licences | your own bugs; vulnerabilities not yet published | low per finding, but high volume; many findings are unreachable from your code |
| **Secret scanning** | files and, crucially, Git history | API keys, tokens, private keys, passwords, by pattern and entropy | secrets with no recognisable shape; secrets in places it isn't pointed at (build logs, images) | moderate: test fixtures and example keys |
| **IaC scanning** (misconfiguration) | Terraform, Kubernetes YAML, Helm output, Dockerfiles | public buckets, open firewalls, privileged pods, root containers | values computed at plan time, module callers' inputs, what is actually deployed | moderate: rules are generic, your context is not |
| **Image scanning** | the built image's OS packages and language packages | CVEs in the base image and everything installed on top | your code's own flaws; anything added at runtime | like SCA, plus base-image churn |

Two more sit at the edges: **DAST** (dynamic testing) attacks a running test deployment
from outside and finds what only shows up at runtime (missing headers, injectable
endpoints), and **runtime detection** (Falco, GKE Security Posture, Container Threat
Detection) watches what containers actually do. Neither belongs in a merge gate, but a
security programme without them only knows what was true at build time.

An SCA finding is cheap to act on because it comes with a fix ("upgrade to 2.4.3"). A
SAST finding needs a human to decide whether the code path is real. Teams that gate on
both with the same severity threshold end up waiving SAST findings wholesale.

### Where each check runs

Shift left, but keep the later layers:

```
editor/IDE  ->  pre-commit  ->  pull request  ->  build  ->  registry  ->  admission  ->  runtime
 advisory       advisory       BLOCKING          BLOCKING   continuous    BLOCKING       detect
 SAST hints     secrets        SAST, SCA,        image      rescans for   signatures,
                               secrets (history),scan       new CVEs      policy (l03)
                               IaC
```

- **Pre-commit hooks** are a courtesy to the developer: they catch a token before it leaves
  the laptop. Anyone can skip them (`git commit --no-verify`), so everything they check runs
  again in CI.
- **The pull request** is the cheapest blocking point: the author is still in context and
  nothing has shipped. Secret scanning here must cover **every commit in the PR**, not only
  the final tree, because a secret added in commit 2 and deleted in commit 5 is still in
  the history that gets merged.
- **Build** scans the image actually produced. Scan before you push, or push to a
  quarantine repository and promote on pass.
- **The registry** rescans images when new CVEs are published. An image that was clean on
  Monday can have a critical on Thursday without anyone changing it. This is where the
  continuous monitoring evidence comes from.

Put the gate logic where developers can't edit it: a reusable workflow or pipeline template
owned by the platform, wired as a **required check**. A gate defined in the repository it
gates can be switched off by the pull request it is gating.

### Severity, and what to gate on

Scanners report a **severity**, usually from the CVSS base score (critical, high, medium,
low). CVSS measures how bad a vulnerability is in general, not in your system. Signals that
help decide what actually needs action:

- **Is a fix available?** Gating on "fixable critical and high" keeps the gate actionable.
  `trivy image --ignore-unfixed` hides findings with no fixed version; use it for the gate,
  not for the report.
- **Is it being exploited?** CISA's Known Exploited Vulnerabilities (KEV) catalogue lists
  CVEs exploited in the wild; EPSS (Exploit Prediction Scoring System) estimates the
  probability of exploitation. A medium on KEV beats a critical nobody can reach.
- **Is the vulnerable code reachable?** Some SCA tools (for Go, `govulncheck`) report only
  vulnerabilities in functions your code actually calls.

A typical policy: block on fixable critical and high, and on anything in KEV; report the
rest; every report goes into the vulnerability tracking that feeds the POA&M. Write the
policy down; a threshold that lives only in a pipeline file is not a policy.

### A gate that fails closed

A gate has three outcomes, not two: **pass**, **block**, and **could not check**. The third
must never look like the first. The classic failures:

- `scanner ... || true`, added "temporarily" to unblock a release.
- Piping the scanner into `grep -c CRITICAL` and treating "0 matches" as clean. If the
  scanner crashed, printed nothing, or changed its output format, the count is still 0.
- Reading a report file that a previous run left behind.
- Scanning the wrong directory (the path variable is empty, so the scanner scans `/`, or
  nothing).

Parse **structured output** (`--format json`) and check the scanner's **exit code**
separately from the findings. Most scanners can set their own exit code on findings
(`trivy ... --exit-code 1`, gitleaks exits 1 by default when it finds leaks), but then
"found something" and "crashed" can both be exit 1. Parsing JSON and treating any non-zero
exit from the scanner as "could not check" keeps them apart.

### Secrets: history, rotation, and push protection

A secret is leaked the moment it is pushed, whatever happens to the file afterwards. Every
clone, fork, CI cache and mirror has it. So the order is always:

1. **Revoke and rotate** the credential. This is the fix; everything else is clean-up.
2. **Check whether it was used**: the provider's audit logs for that key, from the first
   push to the revocation.
3. **Remove it from history** (`git filter-repo` or `git filter-branch`, then rewrite tags,
   then make the hosting provider drop cached views), so the next scan is clean and the
   finding doesn't hide the next real leak. Drill [j2](../drills/j2-secret-in-git-history/)
   goes deep on what "removed" really requires.
4. **Prevent the next one**: push protection on the hosting side (GitHub and GitLab reject
   pushes containing recognised secrets), a pre-commit hook, `.env` in `.gitignore`, and
   credentials that don't exist in the first place (Workload Identity, see
   [09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/)).

gitleaks scans history with `gitleaks git` (every commit reachable from every ref by
default; `--log-opts` narrows it, for example to `origin/main..HEAD` for one PR) and a
plain directory with `gitleaks dir`.

### IaC and image scanning with Trivy

Trivy is one binary with several scanners:

- `trivy config <dir>`: misconfigurations in Dockerfiles, Kubernetes YAML, Helm charts,
  Terraform and CloudFormation. Offline once its check bundle is cached. IDs look like
  `KSV-0017` (Kubernetes), `DS-0002` (Dockerfile), `GCP-0027` (Google Cloud Terraform).
- `trivy fs --scanners vuln,secret <dir>`: vulnerabilities in lock files, and secrets in the
  working tree (not history).
- `trivy image <ref>`: OS and language packages in an image, matched against its
  vulnerability database.

The vulnerability scanners need Trivy's **vulnerability database**, a file it downloads
from a public OCI registry and refreshes every few hours. Air-gapped environments (common
at IL5) mirror it: download with `trivy image --download-db-only`, push it to an internal
registry, and point Trivy at it with `--db-repository`. The misconfiguration checks are a
separate bundle (`--checks-bundle-repository`), and `--skip-check-update` /
`--skip-db-update` stop Trivy reaching out at scan time. [08/l05](../../08-terraform/l05-quality-gates/)
covers Trivy and Checkov on Terraform as part of a quality gate; here the focus is the
gate itself.

### Exceptions: waivers, and VEX

Every gate needs a way to say "we know, and we accept it for now". Done badly, that is how
gates die: a suppression comment in the file, an ignore list nobody reviews, a severity
threshold quietly raised. Done well, an exception:

- names **one finding** (an ID, and ideally a file or package), not a category;
- has a **reason** a reviewer can check, usually with a ticket reference;
- has an **owner** who will be asked about it;
- **expires**, and the gate fails when it does, so someone has to look again;
- lives in **one place**, reviewed through pull requests, ideally owned (CODEOWNERS) by the
  security team rather than the team it exempts.

Tool-native mechanisms exist: `.trivyignore.yaml` entries can carry an `expired_at` date
and a `statement`, Checkov accepts `#checkov:skip=<ID>:<reason>` comments, gitleaks has
`.gitleaksignore`. The trouble with in-file suppressions is that the people being gated
write them. Many platform teams therefore ban inline suppressions in the gate and keep one
reviewed waiver file, which is what the challenge does.

**VEX** (Vulnerability Exploitability eXchange) is the standard, machine-readable form of
"this CVE does not affect this product, and here is why". A VEX statement says a product's
status for a vulnerability is `not_affected` (with a justification such as
`vulnerable_code_not_in_execute_path`), `affected`, `fixed` or `under_investigation`.
Formats include OpenVEX, CycloneDX VEX and CSAF. Scanners can consume it
(`trivy image --vex openvex.json ...`), so a supplier can ship VEX next to an image and
every consumer's scanner drops the false positives. For a FedRAMP system, a VEX
`not_affected` statement is roughly what a false-positive deviation request argues, in a
form a machine can apply.

## Try it

You need `git`, `jq`, Trivy and gitleaks. Work in a scratch directory.

```bash
mkdir -p /tmp/scan-demo && cd /tmp/scan-demo && git init -q -b main
cat > Dockerfile <<'EOF'
FROM python:3.12-slim
COPY app.py /app.py
CMD ["python", "/app.py"]
EOF
echo 'print("hi")' > app.py
git add -A && git commit -qm "first"

trivy config .                                   # one HIGH: the image runs as root
trivy config --severity HIGH,CRITICAL --exit-code 1 . ; echo "exit=$?"
trivy config -q --format json . | jq -r '.Results[] | (.Misconfigurations // [])[] | [.ID, .Severity, .Title] | @tsv'
```

Expect `DS-0002` (HIGH) and `DS-0026` (no HEALTHCHECK, LOW), and `exit=1` for the run that
gates on HIGH. Add `USER 10001` before `CMD` and run the last two commands again.

Now a secret that was "removed":

```bash
printf 'TOKEN=ghp_%s\n' "$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)" > .env
git add .env && git commit -qm "add token"
git rm -q .env && git commit -qm "remove token"

gitleaks dir . ; echo "dir exit=$?"     # 0: nothing in the files on disk
gitleaks git . ; echo "git exit=$?"     # 1: it is still in history
gitleaks git --report-format json --report-path /tmp/leaks.json . ; jq -r '.[] | [.RuleID, .File, .Commit[0:8]] | @tsv' /tmp/leaks.json
```

The difference between those two exit codes is the whole case for scanning history.

Last, the fail-open trap. Compare these two "gates" when the scanner is not found:

```bash
bad_gate()  { n=$(not-a-scanner config -q --format json . 2>/dev/null | jq '[.Results[]?.Misconfigurations[]?] | length'); [ "${n:-0}" -eq 0 ]; }
good_gate() { out=$(not-a-scanner config -q --format json . 2>/dev/null) || return 2; [ "$(jq '[.Results[]?.Misconfigurations[]?] | length' <<<"$out")" -eq 0 ]; }
bad_gate;  echo "bad gate: $?"     # 0, it passes
good_gate; echo "good gate: $?"    # 2, it can't check, so it doesn't pass
```

If Trivy's vulnerability database can be downloaded where you are, try an image scan too:
`trivy image --severity HIGH,CRITICAL --ignore-unfixed python:3.12-slim`. The first run
downloads the database (tens of megabytes).

## Common mistakes

- **Scanning only the final tree for secrets.** `gitleaks dir` on the checkout passes while
  the token sits in commit three.
- **`|| true`, `continue-on-error: true`, `allow_failure: true`.** Each turns a gate into a
  report. If a gate must be advisory for a while, say so in its name and give it an end
  date.
- **Counting severities with grep.** Structured output plus a separate exit-code check.
- **Waivers without expiry.** They outlive the people who wrote them. An expired waiver
  should fail the build, even when its finding is fixed, so the file stays honest.
- **Ignore files and inline suppressions the gated team can edit.** The gate is only as
  strong as the review on its exceptions.
- **Treating a clean scan as "secure".** Scanners find known problems in what they were
  pointed at. They don't find logic flaws, they don't see runtime, and the vulnerability
  database is only as current as its last update.
- **Blocking on unfixable findings.** The team can do nothing except waive, so they learn
  to waive. Gate on what has a fix, track the rest.
- **The vulnerability database is stale or missing.** In an air-gapped build, Trivy can't
  download it and either fails (good) or, with the wrong flags, scans against an old copy.
  Know which.

## AWS ↔ GCP

| Need | Google Cloud | AWS |
|---|---|---|
| Image scanning in the registry, on push and continuously | Artifact Analysis (automatic scanning for Artifact Registry) | Amazon ECR enhanced scanning (powered by Amazon Inspector); basic scanning on push |
| Scan an image on demand from CI | On-Demand Scanning API (`gcloud artifacts docker images scan`) | `aws inspector2` SBOM and scan APIs, or scan before push with Trivy/Grype |
| Central place for findings | Security Command Center | AWS Security Hub (findings in ASFF) |
| Workload vulnerability view in the cluster | GKE security posture dashboard | Amazon Inspector for EKS nodes and images |
| Code and secret scanning | third-party (GitHub Advanced Security, GitLab, Trivy, gitleaks) | Amazon CodeGuru Security; third-party |

Either way, the platform pipeline usually runs an open-source scanner before push (fast
feedback, same tool everywhere) and the cloud registry's scanner after (continuous rescans,
evidence in the cloud's own console).

## Check yourself

1. Which scanner would find a vulnerable version of a logging library pulled in
   transitively, and which would find the SQL query built by string concatenation?
2. A secret was committed and then deleted in the same pull request. Which of `gitleaks dir`
   and `gitleaks git` finds it, and why does the order "rotate, then rewrite history" matter?
3. Your gate runs `trivy image ... | grep -c CRITICAL` and passes when the count is 0. Give
   two ways it passes a critical image.
4. Why should an expired waiver fail the gate even if the finding it covered has been fixed?
5. What does a VEX `not_affected` statement need besides the status, and who should write
   it?
6. The build runs in an air-gapped environment. What does Trivy need, and what happens to
   image scanning if you don't provide it?

<details>
<summary>Answers</summary>

1. SCA (or image scanning, if the library ends up in the image) finds the vulnerable
   dependency; SAST finds the injectable query.
2. `gitleaks git`, because it scans every commit; `gitleaks dir` sees only files on disk. The
   credential is exposed from the moment it was pushed, so revoking it is what ends the
   risk; rewriting history only stops the finding from recurring and from being found by
   the next person who clones.
3. Any two of: the scanner fails or isn't installed (empty output, count 0); the output
   format changes (severity printed differently); the scan targets the wrong image or path;
   the grep matches only one format of the word; findings are in a table that wraps.
4. To keep the waiver file true: a stale waiver can silently re-cover the same finding if it
   comes back, and nobody reviews entries the gate never complains about.
5. A justification (for example, the vulnerable code is not present or not in the execution
   path) and the product and version it applies to. The supplier or the team that owns the
   product, after analysis, signed so consumers can trust it.
6. A mirrored vulnerability database (and checks bundle) in a registry it can reach, with
   `--db-repository` (and `--checks-bundle-repository`). Without it, image scanning fails,
   which is right as long as the gate treats that as "could not check".

</details>

## The challenge

[challenge/README.md](challenge/README.md): clean leaked credentials out of a repository's
history, fix its Dockerfile, Kubernetes and Terraform findings, and write the platform's
merge gate: Trivy and gitleaks, a waiver file with owners and expiry dates, fails closed,
and no way to suppress findings from inside the repository. Graded on two dozen hidden
repositories.

## Further reading

- *Accelerating DevSecOps on AWS* (Swaraj), ch. 8 "DevSecOps Using AWS Native Services"
  (PR gates, image scanning thresholds, keeping pipeline definitions out of developers'
  reach) and ch. 9 "DevSecOps Pipeline with AWS Services and Tools Popular Industry-Wide"
  (pre-commit secret scanning, SCA vs SAST, DAST, runtime detection, and how in-repo build
  files let anyone bypass a gate).
- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 15 "Software Supply Chain"
  (registry scanning, blocking vs alerting, the quarantine workflow).
- Trivy: [docs](https://trivy.dev/latest/docs/),
  [misconfiguration scanning](https://trivy.dev/latest/docs/scanner/misconfiguration/),
  [filtering and `.trivyignore.yaml`](https://trivy.dev/latest/docs/configuration/filtering/),
  [VEX](https://trivy.dev/latest/docs/supply-chain/vex/),
  [air-gapped environments](https://trivy.dev/latest/docs/advanced/air-gap/).
- gitleaks: [README](https://github.com/gitleaks/gitleaks).
- VEX: [OpenVEX specification](https://github.com/openvex/spec),
  [CISA VEX documents](https://www.cisa.gov/resources-tools/resources/minimum-requirements-vulnerability-exploitability-exchange-vex).
- [CISA Known Exploited Vulnerabilities](https://www.cisa.gov/known-exploited-vulnerabilities-catalog),
  [EPSS](https://www.first.org/epss/), [CVSS v4.0](https://www.first.org/cvss/).
- Google Cloud: [Artifact Analysis](https://cloud.google.com/artifact-analysis/docs/artifact-analysis),
  [On-Demand Scanning](https://cloud.google.com/artifact-analysis/docs/on-demand-scanning).
- AWS: [ECR image scanning](https://docs.aws.amazon.com/AmazonECR/latest/userguide/image-scanning.html),
  [Amazon Inspector](https://docs.aws.amazon.com/inspector/latest/user/what-is-inspector.html).
- NIST SP 800-53 Rev. 5: RA-5 (vulnerability scanning), SI-2 (flaw remediation), SA-11
  (developer testing).
