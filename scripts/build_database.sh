#!/usr/bin/env bash
# Build the RetailQ PostgreSQL database from data/processed/transactions_clean.csv.
# Connection settings come from the standard PG* environment variables
# (PGHOST, PGPORT, PGUSER, PGPASSWORD); the database name defaults to retailq.
set -euo pipefail

cd "$(dirname "$0")/.."
DB="${RETAILQ_DB:-retailq}"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"

if ! psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1; then
    echo "creating database $DB"
    createdb "$DB"
fi

for file in sql/schema/*.sql sql/checks/quality_checks.sql; do
    echo "running $file"
    psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$file"
done
