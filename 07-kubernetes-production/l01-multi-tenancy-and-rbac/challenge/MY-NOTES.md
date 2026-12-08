# l01 notes

## Each audit finding: the object that caused it, and my fix

| # | Finding | Object(s) responsible | Fix |
|---|---|---|---|

## Why search could do nothing (two separate reasons)

## What `edit` actually grants that the model forbids
<!-- kubectl describe clusterrole edit. Which rules surprised you? -->

## How a lead can grant the developer role without holding `bind` on everything
<!-- What does the API server check when someone creates a RoleBinding? -->

## The sudo pattern: what on-call has, what break-glass has, and what the audit log would show

## Fixes that needed a delete, not an apply, and why

## How I'd stop this drifting again (tooling, admission, reviews)
