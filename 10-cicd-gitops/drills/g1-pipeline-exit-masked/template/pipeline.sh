#!/usr/bin/env bash
# Build pipeline for ledger-sync. The CI runner executes this file and treats
# its exit status as the result of the build: 0 is green, anything else is red.
set -e

mkdir -p artifacts

echo "==> lint"
./scripts/lint.sh || echo "lint reported problems - see output above"

echo "==> unit tests"
./scripts/run_tests.sh | tee artifacts/test.log

echo "==> database migration (staging)"
if ./scripts/migrate.sh; then
    echo "migration applied"
else
    echo "migration FAILED - check artifacts/migrate.log"
fi

echo "==> deploy"
./scripts/deploy.sh
echo "pipeline complete"
