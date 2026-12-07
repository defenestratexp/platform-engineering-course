# f06 challenge: answer questions with filters

**Type:** build to a contract. **Time:** 30-60 minutes. **Needs:** `jq`, mikefarah `yq` v4,
`bash`. No cluster.

## The task

A teammate keeps a script of one-liners for questions that come up in incident channels:
"which pods aren't running", "how many restarts", "what's actually enabled in these values".
The script is [`answers.sh`](answers.sh). Every function in it is a stub. Write the filters.

The data:

- [`fixtures/pods.json`](fixtures/pods.json): the output of `kubectl get pods -n shop -o json`.
- [`fixtures/values.yaml`](fixtures/values.yaml): a Helm values file that uses anchors and
  merge keys, and contains a couple of values that are not what they look like.

Each function's comment states the question and the exact output format.

## Rules

- Each answer must be a filter over `"$PODS"` or `"$VALUES"` (jq for the JSON, yq for the
  YAML; piping into `sort` is fine). The grader runs your script a second time against a
  **different data set** in `fixtures/holdout/`, so printing a literal answer fails.
- Text answers: one value per line, nothing else on stdout. Sorted means byte order, the
  order `jq`'s `sort` and `LC_ALL=C sort` produce.
- JSON answers: any formatting is fine (pretty or compact); key order inside objects doesn't
  matter, array order does.
- Don't edit `fixtures/` or `verify.sh`.

## Done when

```bash
./answers.sh all      # look at your own output first
./verify.sh           # PASS when all nine answers are right on both data sets
```

`verify.sh` tells you which questions are wrong and on which data set. Run a question against
the holdout data yourself with:

```bash
PODS=fixtures/holdout/pods.json VALUES=fixtures/holdout/values.yaml ./answers.sh q5
```

## Hints, if you are stuck for more than ten minutes

- Q2: some pods have no `containerStatuses`. What does `[]?` do?
- Q6: `split` the image on `/`, take the last part, then look for a `:`.
- Q7 and Q8: read the tutorial section on `explode` and `tag`.
