# l03 notes

## Schema or CEL
For each rule in the contract, where I put it (OpenAPI keyword, CEL rule, or both) and why:

## Defaults
Why `quota` needed a default of its own for `quota.cpu`'s default to apply:

## The cross-field rule
Which node I attached the bronze CPU rule to, and what happens when `quota.cpu` is not a
quantity at all:

## Transition rules
Why `team is immutable` doesn't stop anyone creating a tenant, and what would happen if
`team` were optional and someone removed it:

## Status
What I saw when I sent a status block on create, and what `generation` did on spec and
status writes:

## What I would change before tenants depend on this
(names, scope, fields, versions: things that are hard to change later)

## Edge cases verify.sh found that I missed
