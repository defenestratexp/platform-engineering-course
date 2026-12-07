#!/usr/bin/env bash
# Builds the broken environment for j2-secret-in-git-history. Idempotent: deletes and
# rebuilds workspace/ from scratch.
#
# workspace/origin.git      bare repo standing in for the hosted remote
# workspace/payments-service the team's working clone
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
WS="$DRILL_DIR/workspace"
rm -rf "$WS"; mkdir -p "$WS"
SRC="$WS/.build"; git init -q -b main "$SRC"; cd "$SRC"
git config user.name "Dana Okafor"; git config user.email "dana.okafor@example.com"

commit() {  # commit <days-ago> <message>
    local when; when=$(date -d "$1 days ago 14:00" '+%Y-%m-%dT%H:%M:%S')
    git add -A
    GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git commit -q -m "$2"
}

mkdir -p config exporter
cat > app.py <<'PY'
from config import settings

def main():
    print(f"payments-service starting in {settings.REGION}")

if __name__ == "__main__":
    main()
PY
cat > README.md <<'MD'
# payments-service

Reconciles card settlements and exports the daily ledger to S3.
MD
printf 'boto3==1.35.0\n' > requirements.txt
cat > config/settings.py <<'PY'
REGION = "us-west-2"
PY
commit 190 "Initial payments-service skeleton"

cat > config/settings.py <<'PY'
REGION = "us-west-2"

# S3 export credentials (TODO move these somewhere better)
AWS_ACCESS_KEY_ID = "AKIAZDRILL7J2EXAMPLE"
AWS_SECRET_ACCESS_KEY = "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"
EXPORT_BUCKET = "payments-ledger-exports"
PY
cat > exporter/s3_export.py <<'PY'
import boto3
from config import settings

def client():
    return boto3.client(
        "s3",
        aws_access_key_id=settings.AWS_ACCESS_KEY_ID,
        aws_secret_access_key=settings.AWS_SECRET_ACCESS_KEY,
        region_name=settings.REGION,
    )
PY
commit 160 "Add S3 ledger export"

printf 'boto3==1.35.0\npsycopg[binary]==3.2.3\n' > requirements.txt
commit 150 "Pin psycopg for settlement reads"
git tag -a v1.2.0 -m "Release 1.2.0"

cat >> config/settings.py <<'PY'
EXPORT_PREFIX = "daily/"
PY
commit 135 "Export under a daily/ prefix"

cat > config/settings.py <<'PY'
import os

REGION = "us-west-2"

# Credentials come from the environment (instance role in production).
EXPORT_BUCKET = os.environ.get("EXPORT_BUCKET", "payments-ledger-exports")
EXPORT_PREFIX = "daily/"
PY
cat > exporter/s3_export.py <<'PY'
import boto3
from config import settings

def client():
    # Uses the default credential chain: env vars locally, instance role in production.
    return boto3.client("s3", region_name=settings.REGION)
PY
commit 122 "Remove hardcoded credentials, use the default credential chain"

cat >> README.md <<'MD'

## Running locally

Export `AWS_PROFILE` for an account that can write to the export bucket.
MD
commit 60 "Document local credentials"

cat > exporter/retry.py <<'PY'
import time

def with_retry(fn, attempts=3):
    for i in range(attempts):
        try:
            return fn()
        except Exception:
            if i == attempts - 1:
                raise
            time.sleep(2 ** i)
PY
commit 21 "Retry S3 export with backoff"
git tag -a v1.3.0 -m "Release 1.3.0"

cat >> app.py <<'PY'
# settlement window: T+1
PY
commit 4 "Note the settlement window"

git clone -q --bare "$SRC" "$WS/origin.git"
git clone -q "$WS/origin.git" "$WS/payments-service"
git -C "$WS/payments-service" config user.name "Dana Okafor"
git -C "$WS/payments-service" config user.email "dana.okafor@example.com"
rm -rf "$SRC"

echo
echo "Environment built:"
echo "    workspace/payments-service   the team's clone"
echo "    workspace/origin.git         the hosted remote (stands in for GitHub)"
echo "The report is in README.md."
