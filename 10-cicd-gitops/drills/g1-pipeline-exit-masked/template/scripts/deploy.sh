#!/usr/bin/env bash
# Stand-in for the deploy. Records that it ran.
touch "${STAGE_MARKS:-.}/deploy.ran"
echo "deployed ledger-sync $(date +%H:%M:%S)"
