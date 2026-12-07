#!/bin/sh
# Shard worker. Processes shard $JOB_COMPLETION_INDEX.
# Exit codes: 0 done; 42 the shard's input is corrupt (retrying can't help);
# anything else is a temporary failure.
i=${JOB_COMPLETION_INDEX:?JOB_COMPLETION_INDEX is not set: this must run as an Indexed Job}
echo "shard $i: start"
sleep 2
if [ -f "/kit/fail-$i" ]; then
    code=$(cat "/kit/fail-$i")
    echo "shard $i: failed with exit code $code"
    exit "$code"
fi
echo "shard $i: ok"
