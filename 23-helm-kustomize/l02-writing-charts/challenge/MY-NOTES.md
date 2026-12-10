# l02 notes

## Each bug report, its cause, and how I proved it

| # | Cause in the chart | How I saw it (`helm template`, `--debug`, lint, dry run) |
|---|---|---|

## Why `default` was the wrong tool for a boolean, and what else it gets wrong

## The whitespace bug: what the rendered YAML looked like, and why `nindent` fixes it

## Name lengths: why 63, why Helm caps release names at 53, and where my chart truncates

## `required` in a template vs `values.schema.json`: what each catches, and when each runs

## Anything a schema can't check that I'd still want checked (and where: lint, CI, admission)
