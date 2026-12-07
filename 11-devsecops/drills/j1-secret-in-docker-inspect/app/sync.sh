#!/bin/sh
# ledger-sync: reconcile once a minute. Reads its database password from
# DB_PASSWORD, or from the file named by DB_PASSWORD_FILE if that is set.
set -eu
if [ -n "${DB_PASSWORD_FILE:-}" ]; then
    DB_PASSWORD=$(cat "$DB_PASSWORD_FILE")
fi
export PGPASSWORD="${DB_PASSWORD:?no database password configured}"
if [ "${1:-}" = "check" ]; then
    exec psql -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" -tAc "select 'ledger-sync ok'"
fi
while true; do
    psql -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" -tAc "select 'reconciled at ' || now()" || echo "reconcile failed"
    sleep 60
done
