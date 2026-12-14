#!/usr/bin/env bash
# food-cost-v3/tests/run_all.sh - FIXED: no double-run + FIXED schema + localhost
set -euo pipefail

export PGHOST="${PGHOST:-localhost}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FC3_DIR="$(dirname "$SCRIPT_DIR")"
if [ ! -d "$FC3_DIR" ]; then FC3_DIR="food-cost-v3"; fi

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
    if [ -f "$f" ]; then echo "$f"; return 0; fi
  done
  return 1
}

STUBS="$(find_file "$FC3_DIR/tests/00_stubs.sql" "food-cost-v3/tests/00_stubs.sql" "tests/00_stubs.sql" || true)"
if [ -z "${STUBS:-}" ]; then echo "MISSING: 00_stubs.sql"; exit 1; fi
run_file "$STUBS"

SCHEMA="$(find_file "$FC3_DIR/fc-schema-v3-final-FIXED.sql" "$FC3_DIR/fc-schema-v3-final.sql" "food-cost-v3/fc-schema-v3-final-FIXED.sql" "food-cost-v3/fc-schema-v3-final.sql" "fc-schema-v3-final-FIXED.sql" "fc-schema-v3-final.sql" || true)"
if [ -z "${SCHEMA:-}" ]; then echo "MISSING: fc-schema-v3-final.sql"; exit 1; fi
run_file "$SCHEMA"

for p in "patch-01" "patch-02" "patch-03-chef-only-recipes-costs" "patch-04-chef-only-costs"; do
  PF="$(find_file "$FC3_DIR/$p.sql" "$FC3_DIR/patches/$p.sql" "food-cost-v3/$p.sql" "food-cost-v3/patches/$p.sql" "$p.sql" || true)"
  if [ -n "${PF:-}" ]; then
    echo ">> skipping patch $p (already merged in FIXED schema) - file: $PF"
  fi
done

# FIX: dedupe - sort -u عشان كل ملف ينrun مرة وحدة بس، مو مرتين
for t in $(printf "%s\n" "$FC3_DIR"/tests/[0-9]*_*.sql food-cost-v3/tests/[0-9]*_*.sql | sort -u); do
  [ -f "$t" ] || continue
  case "$t" in *00_stubs.sql) continue;; esac
  run_file "$t"
done

echo ">> ALL DONE total checks passed"
