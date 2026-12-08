# l01 challenge: the oral exam

**Type:** build to a contract (an answer sheet, graded offline). **Time:** 60-90 minutes,
closed book. **Needs:** Python 3 with PyYAML (for `verify.sh`).

## The ask

Fifty questions of the kind a staff-level interviewer or a design reviewer asks: scenarios
where you have to say what the system *does*, in order, and how far the damage spreads.
They span the request path, scheduling, workloads, networking, storage, security,
resources and reliability. None of them is answered by remembering a flag name.

Treat it as an oral exam you write down. For each question, say the answer out loud in one
or two sentences *before* you pick an option: the mechanism, then the choice. If you can't
say why, mark it in `MY-NOTES.md` as a guess, even if you get it right.

## Setup

```bash
./setup.sh      # copies starter/answers.yaml to work/answers.yaml
```

`questions.yaml` is the question bank (read-only). Each question has an `id`, a `topic`, a
`type` and its `options`.

## Contract: `work/answers.yaml`

One key per question id. The format depends on the question's `type`:

| type | answer | example |
|---|---|---|
| `choice` | one letter | `q02: c` |
| `multi` | a list of every correct letter, any order | `q40: [a, d]` |
| `order` | a list of **all** the letters, in order | `q01: [c, a, d, b, e, f, g, h, i]` |
| `token` | one short value, exactly as the question asks (numbers as numbers) | `q04: 7` |

A blank answer counts as wrong. Answers are case-insensitive; `13` and `13.0` are the same
number.

## Done when

`./verify.sh` prints PASS: **at least 80% overall and at least 60% in every topic.**
Whether you pass or not, it prints your score per topic, weakest first, and the lessons to
revisit for the weakest three. It never says which questions you got wrong; go back to the
lesson, not to the answer.

## Rules

- No AI assistance, no docs, no cluster. This is the version of you that walks into the
  room. The cluster is for afterwards: test the answers you were unsure of.
- Don't edit `verify.sh`, `answers.sha` or `questions.yaml`.
- Retake it the week before a design review or an on-call shift. A topic below 100% is
  the one to reread.

## Clean up

Nothing to tear down. Delete `work/` to start over.
