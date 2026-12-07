#!/usr/bin/env bash
# Writes the practice input for s3-cert-expiry-inventory. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import cryptography' 2>/dev/null || unrunnable "the Python 'cryptography' package is needed to build the certificates (apt install python3-cryptography)."
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample/certs"
python3 -B "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample/certs"
echo "Practice directory: sample/certs ($(find "$DRILL_DIR/sample/certs" -type f | wc -l) files). The task is in README.md."
echo "Use NOW=2026-11-05T12:00:00Z with it."
