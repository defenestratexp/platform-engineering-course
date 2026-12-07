# l07 challenge: test the module, then refactor it without breaking anyone

**Type:** build-to-a-contract. **Time:** 60-90 minutes. **Needs:** Terraform 1.9+ (for
`terraform test`, mocks and `expect_failures`), jq, Python 3 (used by `verify.sh`), and
network access to the Terraform registry for `hashicorp/random`. No cloud account.

## The ticket

> **PLAT-3254** · `subnets` module: tests, then the tidy-up
>
> The `subnets` module lays out the subnets for every multi-region network we run. It has
> no tests. Last quarter a one-character change shipped two regions with overlapping ranges,
> and nobody noticed until the peering failed.
>
> 1. Write a test suite for the module. It must pass on the module as it is (which is
>    correct) and it must fail on the kinds of bugs we keep shipping.
> 2. Then do the refactor the platform guidelines ask for: the subnet resource is called
>    `this` and lives in a child module `layout`, and consumers call the module `network`.
>    Every team that uses the module has state. Their next plan must show **no changes**.

## What you have

```
work/
  modules/subnets/        the module: versions.tf, variables.tf, main.tf, outputs.tf
  modules/subnets/tests/  empty: your tests go here (*.tftest.hcl, plus any helpers)
  consumer/               a root module that calls the subnets module as module "net",
                          already applied: it has state
```

Read `variables.tf` and the comment at the top of `main.tf`: they are the specification.

## Part 1: tests

Write `.tftest.hcl` files in `work/modules/subnets/tests/`. Run them with:

```bash
terraform -chdir=work/modules/subnets init
terraform -chdir=work/modules/subnets test
```

`verify.sh` grades them by **mutation testing**. It runs your tests against:

- the original module: they must pass;
- your refactored module (part 2): they must pass;
- six **mutants**: copies of the original module, each with one small, plausible bug
  planted (an off-by-one in the address maths, a validation that lets bad input through, a
  changed key, and so on). Your tests must **fail** on every one. A mutant your tests pass
  on "survives", and the challenge fails, naming the bug that slipped through.

Test through the module's interface (variables in, outputs and validation errors out), not
its internals: part 2 renames the internals, and the same tests must still pass.

## Part 2: the refactor

In `work/modules/subnets` and `work/consumer`:

- The subnet resource becomes `terraform_data.this`, inside a child module called `layout`
  that the subnets module calls (put its source wherever you like inside the module).
- `random_id.suffix` stays in the subnets module itself.
- The consumer calls the module `network` instead of `net`.
- The module's variables and outputs don't change.
- Against the consumer's state **as setup.sh created it**, `terraform plan` in `consumer/`
  shows no resource to create, update or destroy, and the outputs are unchanged.

## Done when

- `terraform test` passes in `work/modules/subnets`.
- `terraform plan` in `work/consumer` reports no changes (don't apply until it does).
- `./verify.sh` prints PASS. It needs no particular file names, test names or number of
  tests; it runs your tests against the modules above and plans your refactor against a
  copy of the original state.

## Rules

- Don't edit `verify.sh` or anything under `starter/`.
- Fix addresses in configuration. Editing state by hand or with `terraform state mv`
  doesn't count: `verify.sh` plans against the original state, and every team's
  production state would need the same edit.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
