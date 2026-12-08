# l01 challenge: the release pipeline review

**Type:** break/fix, offline. **Time:** 45-75 minutes. **Needs:** Python 3 with PyYAML.
Optional: [actionlint](https://github.com/rhysd/actionlint) (if it's installed, `verify.sh`
runs it too). No GitHub account, no cloud.

## The ticket

> **PLAT-6120** · shop-api: new pipeline, needs platform review before merge
>
> We moved shop-api to GitHub Actions. `ci.yml` runs the tests and an image build on pull
> requests ("ci / test" is a required check on `main`); `release.yml` builds and deploys to
> staging, then production, on every merge. The image build is in our composite action
> `.github/actions/build-image`. It "works" in the sense that it's green.
>
> Things people have already noticed:
>
> - Outside contributors' PRs get test results, which is great, but the security team flagged
>   the workflow in their quarterly scan without saying why.
> - A PR that only touched `docs/` has been sitting on "Expected — Waiting for status to be
>   reported" for two days.
> - Last week prod ran an image that staging never saw. Nobody can explain the difference.
> - Two merges five minutes apart left staging on the older commit.
> - The GCP service-account key in the repo secrets is from 2023 and nobody knows who else
>   has it.
>
> Please fix the pipeline so it can merge. It must keep doing its job: tests and a no-push
> image build on every pull request, and on every push to `main` a build, a staging deploy,
> then a production deploy (in the `production` environment, which has the reviewers).

The repository under review is copied into `work/` by `./setup.sh`. Edit it the way you would
before approving: change the files, split or merge workflows, whatever the fix needs. There's
no GitHub here; if you need a real value from outside (an action's commit SHA), look it up as
you would at work. The deploy script's contract is `./scripts/deploy.sh <environment>
<image-reference>`. Use workload identity federation for GCP; the provider and service
account names can be placeholders.

## Setup

```bash
./setup.sh
```

## Done when

`./verify.sh` prints PASS. It parses everything under `work/.github` and checks properties of
the result (who can run what with which token and secrets, what is pinned, how the image
travels from build to production, what runs on pull requests). It reports consequences, not
fixes. Any layout that has those properties passes. If `actionlint` is installed it must be
clean as well; if it isn't, that check is skipped and doesn't affect the grade.

And you can say, for each problem you fixed, who could exploit it or what it would break.

## Rules

- **No AI assistance.** Use the GitHub Actions docs and `--help`.
- Don't read `verify.sh` or `check_pipeline.py` first: they name what they check.
- Don't edit `starter/`, `verify.sh` or `check_pipeline.py`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh     # removes work/
```
