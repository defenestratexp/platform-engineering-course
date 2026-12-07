# l05 challenge: the gate that lets anything through

**Type:** build-to-a-contract. **Time:** 60-90 minutes. **Needs:** Terraform 1.9+, jq, bash.
No cloud account and no registry downloads: `terraform_data` stands in for cloud resources.

## The ticket

> **PLAT-3120** · CI for `infra-live` passes everything
>
> Last month a bucket with `allUsers` read access reached production, and finance can't
> bill three projects because their resources carry no `cost-center` label. The `infra-live`
> pipeline calls `ci.sh`, which today is a stub. Write the real gate.
>
> Security reviewed the first draft (a `grep allUsers`) and rejected it: the public flag is
> usually passed in by the caller of a module, and the draft flagged comments. The rules
> have to be evaluated on what Terraform is actually going to build.

## The repository

```
work/repo/
  live/<root>/      one root module per directory (dev, prod, sandbox ...), no backend blocks
  modules/<name>/   child modules the roots call
```

A **cloud resource** is any `terraform_data` resource whose planned `input` is an object
with a string attribute `kind` (`gcs_bucket`, `pubsub_topic`, `dns_zone` ...). Its
`input.labels` is a map of labels; buckets also have `input.iam_members`, a list of IAM
member strings. Other `terraform_data` resources are not cloud resources.

## The contract for `work/ci.sh`

`ci.sh [repo-dir]` (default: `repo/` next to the script). It runs these checks, all of
them, even when an earlier one fails:

1. **Formatting.** Every `.tf` file in the repository is in canonical format.
2. **Validation.** Every root module (each directory directly under `live/` that contains a
   `.tf` file) passes `terraform validate`. Child modules are checked through their callers.
3. **Policy**, on the plan of every root that validates:
   - `policy-labels`: every cloud resource has the labels `team` and `cost-center`, each a
     non-empty string.
   - `policy-public`: no cloud resource of kind `gcs_bucket` has `allUsers` or
     `allAuthenticatedUsers` in `iam_members`.

   A root that fails validation is reported once for validation and not planned.

Output, on stdout, one line per violation, in any order:

```
FAIL fmt <file>                            path relative to the repository root
FAIL validate <root>                       e.g. live/sandbox
FAIL plan <root>                           validates, but plan fails
FAIL policy-labels <root>:<address>        address as Terraform prints it, keys included
FAIL policy-public <root>:<address>
```

Anything after the location is free text (` -- missing cost-center` is a good idea). A
resource that breaks both rules gets two lines; a resource missing two labels gets one
`policy-labels` line. The **last line** of stdout is:

```
SUMMARY violations=<number of FAIL lines> roots=<number of root modules found>
```

Exit codes: `0` no violations, `1` one or more violations, `2` the gate can't run
(`terraform` or `jq` missing, or the repository directory doesn't exist). The gate never
modifies a `.tf` file. It may leave `.terraform/` directories and plan files in the roots.

## Setup

```bash
./setup.sh
work/ci.sh work/repo; echo "exit $?"
```

## Done when

- `work/ci.sh work/repo` reports the violations planted in `work/repo` (find them
  yourself first, by reading and by planning) and exits 1.
- `./verify.sh` prints PASS. It runs your gate against a fresh copy of the visible
  repository, a clean repository (expects exit 0 and no `FAIL` lines), and a repository it
  generates with violations of the kinds above in places you haven't seen: modules called
  with `for_each`, resources with `count`, modules nested in modules, values passed in by
  callers. It requires **exactly** the planted set: a missed violation fails, and so does a
  false one.

## Rules

- The graded checks use only `terraform`, `jq` and bash (or a Go program your script
  builds and runs, if Go is installed). TFLint, Trivy and terraform-docs are welcome as
  extras, but if you add them, skip them with a message when the tool is missing, and don't
  let their findings change the graded output.
- Rules are evaluated on `terraform show -json` of a plan, not on the source text.
- Don't edit `verify.sh` or anything under `starter/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
