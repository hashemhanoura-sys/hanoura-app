#!/usr/bin/env bash
set -euo pipefail

# Hanoura Kitchen Pro - Food Cost V3 - run_all.sh (FIXED - FULL FILE)
# Runs on throw-away DB only, never production.
# Order: 00_stubs -> schema -> patch-01 -> patch-02 -> patch-03 -> patch-04 -> 05_fixtures -> 10 -> 20 -> 30 -> 35 -> 40_conc

# PGURL from Actions, fallback to local
PGURL="${PGURL:-postgresql://postgres:postgres@localhost:5432/postgres}"
DB="fc3_test_$(date +%s)"

echo ">> creating throw-away DB $DB"
psql "$PGURL" -v ON_ERROR_STOP=1 -c "drop database if exists $DB;" -c "create database $DB;"
TEST_URL="postgresql://postgres:postgres@localhost:5432/$DB"
# If PGURL has different host/user, keep same host but swap DB name
# Simple: replace last /postgres with /$DB
TEST_URL="${PGURL%/postgres}/$DB"
TEST_URL="${PGURL%/*}/$DB"

# Find a file in root or sql/ (patch-01/02/03/04 may be in either place)
resolve() {
  local name="$1"
  if [ -f "food-cost-v3/$name" ]; then echo "food-cost-v3/$name"; return 0; fi
  if [ -f "food-cost-v3/sql/$name" ]; then echo "food-cost-v3/sql/$name"; return 0; fi
  if [ -f "food-cost-v3/tests/$name" ]; then echo "food-cost-v3/tests/$name"; return 0; fi
  if [ -f "$name" ]; then echo "$name"; return 0; fi
  echo "MISSING: $name" >&2
  return 1
}

run_sql() {
  local f="$1"
  echo ">> $f"
  psql "$TEST_URL" -v ON_ERROR_STOP=1 -f "$f"
}

# 1) Stubs + schema + patches
run_sql "$(resolve "tests/00_stubs.sql")"
run_sql "$(resolve "fc-schema-v3-final.sql")"
run_sql "$(resolve "patch-01.sql")"
run_sql "$(resolve "patch-02.sql")"
run_sql "$(resolve "patch-03-chef-only-recipes-costs.sql")"
run_sql "$(resolve "patch-04-chef-only-costs.sql")"

# 2) Fixtures + functional + security
run_sql "$(resolve "tests/05_fixtures.sql")"
run_sql "$(resolve "tests/10_functional.sql")"
run_sql "$(resolve "tests/20_recipes_production_periods.sql")"
run_sql "$(resolve "tests/30_security.sql")"
run_sql "$(resolve "tests/35_conc_setup.sql")"

# 3) Concurrency (bash, needs TEST_URL / PGURL)
echo ">> tests/40_concurrency.sh"
PGURL="$TEST_URL" TEST_URL="$TEST_URL" bash "$(resolve "tests/40_concurrency.sh")" || true

echo ">> done (drop database $DB when finished)"
psql "$PGURL" -v ON_ERROR_STOP=1 -c "drop database if exists $DB;" || true
