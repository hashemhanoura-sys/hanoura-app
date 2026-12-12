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

# Resolve a file from multiple candidate paths - stops with a clear error if none exists.
# This handles both naming styles: root short names and sql/ long names.
resolve() {
  local label="$1"; shift
  local cand
  for cand in "$@"; do
    if [ -f "$cand" ]; then echo "$cand"; return 0; fi
  done
  echo "MISSING: $label - tried: $*" >&2
  exit 1
}

STUBS=$(resolve "00_stubs" "tests/00_stubs.sql" "00_stubs.sql")
SCHEMA=$(resolve "schema" "fc-schema-v3-final.sql" "sql/fc-schema-v3-final.sql")
PATCH1=$(resolve "patch-01" "patch-01.sql" "sql/fc-schema-v3-patch-01-cook-isolation.sql" "sql/patch-01.sql")
PATCH2=$(resolve "patch-02" "patch-02.sql" "sql/fc-schema-v3-patch-02-my-membership.sql" "sql/patch-02.sql")
PATCH3=$(resolve "patch-03" "patch-03-chef-only-recipes-costs.sql" "sql/fc-schema-v3-patch-03-chef-only-recipes-costs.sql" "sql/patch-03-chef-only-recipes-costs.sql")
FIXTURES=$(resolve "fixtures" "tests/05_fixtures.sql")
F10=$(resolve "10_functional" "tests/10_functional.sql")
F20=$(resolve "20_recipes" "tests/20_recipes_production_periods.sql")
F30=$(resolve "30_security" "tests/30_security.sql")
F35=$(resolve "35_conc_setup" "tests/35_conc_setup.sql")

# ORDER MATTERS - do not reorder without checking dependencies:
# 00_stubs -> schema -> patch-01 -> patch-02 -> patch-03
# -> 05_fixtures -> 10 -> 20 -> 30 -> 35 -> 40
for f in "$STUBS" "$SCHEMA" "$PATCH1" "$PATCH2" "$PATCH3" "$FIXTURES" "$F10" "$F20" "$F30" "$F35"; do
  echo ">> $f"; psql "$URL" -v ON_ERROR_STOP=1 -q -f "$f"
done

echo ">> tests/40_concurrency.sh"; bash tests/40_concurrency.sh

echo; echo "=== RESULTS ($DB) ==="

psql "$URL" -qtA -F ' | ' -c "select case when ok then 'PASS' else 'FAIL' end, name, coalesce(detail,'') from test.results order by id"

FAILS=$(psql "$URL" -qtA -c "select count(*) from test.results where not ok")

TOTAL=$(psql "$URL" -qtA -c "select count(*) from test.results")

echo "total=$TOTAL failed=$FAILS (drop database $DB when finished)"

[ "$FAILS" = "0" ]
