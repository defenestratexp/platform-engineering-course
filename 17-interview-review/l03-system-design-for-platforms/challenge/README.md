# l03 challenge: a design doc for the architecture review

**Type:** build to a contract (a structured design doc, graded offline). **Time:** 2-3
hours. **Needs:** Python 3 with PyYAML (for `verify.sh`).

## The ask

Read `prompt.md`: the fleet needs a regional image mirror, and you are bringing the design
to next week's architecture review. `inputs.yaml` has the numbers you're given. Write the
doc in `work/design.md`, starting from the template.

## Setup

```bash
./setup.sh      # copies starter/design.md to work/design.md
```

## Contract: `work/design.md`

Keep the template's headings (`verify.sh` finds sections by them) and replace every `TODO`.

| Section | What `verify.sh` checks |
|---|---|
| 1. Context and requirements | `### Functional` and `### Non-functional` subsections, at least 3 bullets each |
| 2. Constraints | at least 3 bullets |
| 3. SLOs | the yaml block has at least 2 SLOs, each with `name`, `sli`, `objective` (a percentage) and `window_days`; one matches the availability target and window in `inputs.yaml` |
| 4. Capacity | every key in the yaml block matches what follows from `inputs.yaml` and the definitions in `prompt.md`: within 2%, except `total_nodes` and `mirror_replicas_per_region`, which must be exact |
| 5. Architecture | at least 80 words |
| 6. Failure modes | the table (`Failure \| Blast radius \| Detection \| Mitigation`) has at least 6 distinct failures, every cell filled |
| 7. Trade-offs | the table (`Decision \| Chosen \| Alternative \| Why`) has at least 3 complete rows where the alternative differs from the choice |
| 8. Migration plan | at least 3 `### Phase ...` subsections, each with a `- Exit criteria: ...` and a `- Rollback: ...` line |
| 9. Open questions | at least 2 bullets |

## Done when

`./verify.sh` prints PASS. It grades structure and arithmetic only. Whether the design is
*good* is for a reviewer: before you call it finished, present it out loud in ten minutes
to someone (or a recording), take their three hardest questions, and write them and your
answers in `MY-NOTES.md`.

## Rules

- No AI assistance. The tutorial, the prompt and your own reasoning are enough.
- Do the capacity arithmetic by hand or in a few lines of your own code; show it in the
  section's prose.
- Don't edit `verify.sh`, `prompt.md` or `inputs.yaml`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
