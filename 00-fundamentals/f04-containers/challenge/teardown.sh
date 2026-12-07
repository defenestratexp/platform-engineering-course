#!/usr/bin/env bash
# Removes any container or image left behind by verify.sh or by your own testing with the
# names the README suggests.
set -uo pipefail
docker rm -f f04-verify f04-test >/dev/null 2>&1
docker image rm -f f04-tinyweb:verify f04-tinyweb:dev >/dev/null 2>&1
echo "f04 torn down."
