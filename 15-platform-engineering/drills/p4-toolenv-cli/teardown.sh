#!/usr/bin/env bash
set -euo pipefail
docker rmi toolenv-test/fake:1.0.0 toolenv-test/fake:1.1.0 toolenv-test/fake:latest >/dev/null 2>&1 || true
echo "p4 images removed. (Your toolenv repo is yours; it stays.)"
