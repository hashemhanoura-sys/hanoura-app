#!/usr/bin/env bash

# Usage: PGURL=postgresql://postgres@localhost:5432/postgres tests/run_all.sh

# Creates a brand-new database named fc3_test_<timestamp> (never touches existing databases),
# loads stubs + schema + patches + fixtures, runs all SQL tests and the concurrency tests, prints results.
# REVIEW ONLY - never point PGURL at production or the existing Supabase project.

set -euo pipefail

: "${PGURL:?set PGURL to a superuser URL of a THROW-AWAY PostgreSQL server (not Supabase production)}"

cd "$(dirname "$0")/.."

DB="fc3_test_$(date +%s)"

psql "$PGURL" -v ON_ERROR_STOP=1 -qc "create database $DB"

URL="${PGURL%/*}/$DB"

export PGURL="$URL"

# ORDER MATTERS - do not reorder without checking dependencies:
# 00_stubs -> fc-schema-v3-final -> patch-01 -> patch-02 -> patch-03
# -> 05_fixtures -> functional / recipes / security / concurrency-setup
# All three patch files now exist in food-cost-v3/:
# patch-01.sql, patch-02.sql, patch-03-chef-only-recipes-costs.sql
for f in tests/00_stubs.sql fc-schema-v3-final.sql patch-01.sql patch-02.sql patch-03-chef-only-recipes-costs.sql tests/05_fixtures.sql tests/10_functional.sql \
tests/20_recipes_production_periods.sql tests/30_security.sql tests/35_conc_setup.sql; do

echo ">> $f"; psql "$URL" -v ON_ERROR_STOP=1 -q -f "$f"

done

echo ">> tests/40_concurrency.sh"; bash tests/40_concurrency.sh

echo; echo "=== RESULTS ($DB) ==="

psql "$URL" -qtA -F ' | ' -c "select case when ok then 'PASS' else 'FAIL' end, name, coalesce(detail,'') from test.results order by id"

FAILS=$(psql "$URL" -qtA -c "select count(*) from test.results where not ok")

TOTAL=$(psql "$URL" -qtA -c "select count(*) from test.results")

echo "total=$TOTAL failed=$FAILS (drop database $DB when finished)"

[ "$FAILS" = "0" ]
