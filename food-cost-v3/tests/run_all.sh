#!/usr/bin/env bash
# food-cost-v3/tests/run_all.sh - FIXED: accepts FIXED schema + PGHOST=localhost for CI
# Patch 05, patch 06, patch 07, patch 08, patch 09, patch 10, and patch 11 are applied after the schema.
# Patches 01-04 remain merged/skipped.
set -euo pipefail

# --- CI Postgres connection defaults (GitHub Actions service) ---
# In GitHub Actions postgres runs as a service on localhost:5432 via TCP, NOT via local socket.
export PGHOST="${PGHOST:-localhost}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

# Resolve repo root: script is in food-cost-v3/tests/
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FC3_DIR="$(dirname "$SCRIPT_DIR")"
if [ ! -d "$FC3_DIR" ]; then
  FC3_DIR="food-cost-v3"
fi

DB="fc3_test_$$"
echo ">> creating throw-away DB $DB on $PGHOST:$PGPORT as $PGUSER"

PSQL="psql -v ON_ERROR_STOP=1 -X -q"
$PSQL -d postgres -c "DROP DATABASE IF EXISTS \"$DB\";" || true
$PSQL -d postgres -c "CREATE DATABASE \"$DB\";"
export PGDATABASE="$DB"

cleanup() {
  export PGDATABASE="postgres"
  $PSQL -d postgres -c "DROP DATABASE IF EXISTS \"$DB\";" || true
}
trap cleanup EXIT

run_file() {
  local f="$1"
  echo ">> $f"
  $PSQL -f "$f"
}

find_file() {
  for f in "$@"; do
    if [ -f "$f" ]; then
      echo "$f"
      return 0
    fi
  done
  return 1
}

STUBS="$(find_file \
  "$FC3_DIR/tests/00_stubs.sql" \
  "food-cost-v3/tests/00_stubs.sql" \
  "tests/00_stubs.sql" || true)"
if [ -z "${STUBS:-}" ]; then
  echo "MISSING: 00_stubs.sql"
  exit 1
fi
run_file "$STUBS"

SCHEMA="$(find_file \
  "$FC3_DIR/fc-schema-v3-final-FIXED.sql" \
  "$FC3_DIR/fc-schema-v3-final.sql" \
  "food-cost-v3/fc-schema-v3-final-FIXED.sql" \
  "food-cost-v3/fc-schema-v3-final.sql" \
  "fc-schema-v3-final-FIXED.sql" \
  "fc-schema-v3-final.sql" || true)"
if [ -z "${SCHEMA:-}" ]; then
  echo "MISSING: fc-schema-v3-final.sql"
  exit 1
fi
run_file "$SCHEMA"

PATCH05="$(find_file \
  "$FC3_DIR/patch-05-core-rls-fix.sql" \
  "$FC3_DIR/patches/patch-05-core-rls-fix.sql" \
  "food-cost-v3/patch-05-core-rls-fix.sql" \
  "food-cost-v3/patches/patch-05-core-rls-fix.sql" \
  "patch-05-core-rls-fix.sql" || true)"
if [ -z "${PATCH05:-}" ]; then
  echo "MISSING: patch-05-core-rls-fix.sql"
  exit 1
fi
run_file "$PATCH05"

PATCH06="$(find_file \
  "$FC3_DIR/patch-06-cook-operational-read.sql" \
  "$FC3_DIR/patches/patch-06-cook-operational-read.sql" \
  "food-cost-v3/patch-06-cook-operational-read.sql" \
  "food-cost-v3/patches/patch-06-cook-operational-read.sql" \
  "patch-06-cook-operational-read.sql" || true)"
if [ -z "${PATCH06:-}" ]; then
  echo "MISSING: patch-06-cook-operational-read.sql"
  exit 1
fi
run_file "$PATCH06"

PATCH07="$(find_file \
  "$FC3_DIR/patch-07-operational-security-fix.sql" \
  "$FC3_DIR/patches/patch-07-operational-security-fix.sql" \
  "food-cost-v3/patch-07-operational-security-fix.sql" \
  "food-cost-v3/patches/patch-07-operational-security-fix.sql" \
  "patch-07-operational-security-fix.sql" || true)"
if [ -z "${PATCH07:-}" ]; then
  echo "MISSING: patch-07-operational-security-fix.sql"
  exit 1
fi
run_file "$PATCH07"

PATCH08="$(find_file \
  "$FC3_DIR/patch-08-protect-code-fix.sql" \
  "$FC3_DIR/patches/patch-08-protect-code-fix.sql" \
  "food-cost-v3/patch-08-protect-code-fix.sql" \
  "food-cost-v3/patches/patch-08-protect-code-fix.sql" \
  "patch-08-protect-code-fix.sql" || true)"
if [ -z "${PATCH08:-}" ]; then
  echo "MISSING: patch-08-protect-code-fix.sql"
  exit 1
fi
run_file "$PATCH08"

PATCH09="$(find_file \
  "$FC3_DIR/patch-09-kitchen-settings.sql" \
  "$FC3_DIR/patches/patch-09-kitchen-settings.sql" \
  "food-cost-v3/patch-09-kitchen-settings.sql" \
  "food-cost-v3/patches/patch-09-kitchen-settings.sql" \
  "patch-09-kitchen-settings.sql" || true)"
if [ -z "${PATCH09:-}" ]; then
  echo "MISSING: patch-09-kitchen-settings.sql"
  exit 1
fi
run_file "$PATCH09"

PATCH10="$(find_file \
  "$FC3_DIR/patch-10-team-shifts.sql" \
  "$FC3_DIR/patches/patch-10-team-shifts.sql" \
  "food-cost-v3/patch-10-team-shifts.sql" \
  "food-cost-v3/patches/patch-10-team-shifts.sql" \
  "patch-10-team-shifts.sql" || true)"
if [ -z "${PATCH10:-}" ]; then
  echo "MISSING: patch-10-team-shifts.sql"
  exit 1
fi
run_file "$PATCH10"

PATCH11="$(find_file \
  "$FC3_DIR/patch-11-daily-orders.sql" \
  "$FC3_DIR/patches/patch-11-daily-orders.sql" \
  "food-cost-v3/patch-11-daily-orders.sql" \
  "food-cost-v3/patches/patch-11-daily-orders.sql" \
  "patch-11-daily-orders.sql" || true)"
if [ -z "${PATCH11:-}" ]; then
  echo "MISSING: patch-11-daily-orders.sql"
  exit 1
fi
run_file "$PATCH11"

for p in \
  "patch-01" \
  "patch-02" \
  "patch-03-chef-only-recipes-costs" \
  "patch-04-chef-only-costs"
do
  PF="$(find_file \
    "$FC3_DIR/$p.sql" \
    "$FC3_DIR/patches/$p.sql" \
    "food-cost-v3/$p.sql" \
    "food-cost-v3/patches/$p.sql" \
    "$p.sql" || true)"
  if [ -n "${PF:-}" ]; then
    echo ">> skipping patch $p (already merged in FIXED schema) - file: $PF"
  fi
done

# FIXED: run each test file ONCE
# Old code listed the same dir twice (FC3_DIR/tests + food-cost-v3/tests)
# because FC3_DIR == food-cost-v3, so every file ran twice -> duplicate key / buy already exists
declare -A _seen=()
for t in "$FC3_DIR"/tests/[0-9]*_*.sql food-cost-v3/tests/[0-9]*_*.sql; do
  [ -f "$t" ] || continue
  case "$t" in
    *00_stubs.sql) continue ;;
  esac
  _key="$(basename "$t")"
  if [ -n "${_seen[$_key]:-}" ]; then
    echo ">> skipping duplicate $_key"
    continue
  fi
  _seen[$_key]=1
  run_file "$t"
done

echo ">> failed checks"
$PSQL -Atc "select 'FAIL: ' || name || coalesce(' | ' || message, '') from test.checks where not passed order by name;"

echo ">> test summary"
$PSQL -Atc "select test.summary();"
echo ">> ALL DONE"
