#!/usr/bin/env bash
# f06 challenge: answer each question with a jq or yq filter.
#
# Rules
#   - Read the data ONLY from "$PODS" and "$VALUES". verify.sh runs this script
#     against a second, different data set, so a hard-coded answer fails.
#   - One question per function. Print the answer to stdout, nothing else.
#   - Replace each `todo` line with your command. Keep the function names.
#
# Run one question:   ./answers.sh q4
# Run all of them:    ./answers.sh all
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PODS="${PODS:-$HERE/fixtures/pods.json}"
VALUES="${VALUES:-$HERE/fixtures/values.yaml}"

todo() { echo "not answered yet" >&2; return 3; }

# Q1. Names of pods whose status.phase is anything other than "Running".
#     Output: one name per line, sorted.
q1() {
    todo
}

# Q2. Total restartCount across every container status of every pod.
#     Pods that have no containerStatuses contribute 0.
#     Output: a single integer.
q2() {
    todo
}

# Q3. Every distinct image used in spec.containers (not initContainers).
#     Output: one image per line, sorted, no duplicates.
q3() {
    todo
}

# Q4. How many pods are bound to each node (spec.nodeName).
#     Pods with no nodeName are left out.
#     Output: a JSON object, node name -> count, e.g. {"node-x":1}.
q4() {
    todo
}

# Q5. Names of pods labelled app=cart that have at least one entry in
#     status.containerStatuses with ready == false. A pod with no
#     containerStatuses at all does not count.
#     Output: one name per line, sorted.
q5() {
    todo
}

# Q6. Containers (spec.containers) whose image has no tag, or the tag "latest".
#     The tag is the text after a ':' in the LAST path segment of the image
#     (registry.example.com:5000/app has a port, not a tag). Images pinned by
#     digest (they contain '@') are fine and must be left out.
#     Output: a JSON array of {"pod": ..., "container": ..., "image": ...},
#     ordered by pod name, then container name.
q6() {
    todo
}

# Q7. The effective replicas of components.worker in $VALUES, after YAML merge
#     keys (<<) are applied.
#     Output: a single integer.
q7() {
    todo
}

# Q8. Names of the components whose effective "enabled" is the boolean true
#     (not the string "true", not "false", not missing).
#     Output: one name per line, sorted.
q8() {
    todo
}

# Q9. From ingress.hosts in $VALUES, build a JSON object mapping each host to
#     the list of its paths, in file order, e.g. {"a.example.com":["/","/x"]}.
#     Output: JSON.
q9() {
    todo
}

case "${1:-}" in
    q[1-9]) "$1" ;;
    all) for q in q1 q2 q3 q4 q5 q6 q7 q8 q9; do echo "== $q"; "$q"; done ;;
    *) echo "usage: $0 q1..q9 | all" >&2; exit 64 ;;
esac
