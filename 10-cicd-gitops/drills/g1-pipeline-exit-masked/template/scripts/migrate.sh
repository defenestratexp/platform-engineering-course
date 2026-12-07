#!/usr/bin/env bash
# Stand-in for the migration step. Fails when MIGRATION_FAILS=1.
touch "${STAGE_MARKS:-.}/migrate.ran"
mkdir -p artifacts
if [ "${MIGRATION_FAILS:-0}" = 1 ]; then
    echo "ERROR: relation \"settlements_v2\" already exists" | tee artifacts/migrate.log >&2
    exit 1
fi
echo "applied 0042_settlement_index" | tee artifacts/migrate.log
