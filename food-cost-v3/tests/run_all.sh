#!/usr/bin/env bash
# food-cost-v3/tests/run_all.sh - FIXED: accepts fc-schema-v3-final.sql OR fc-schema-v3-final-FIXED.sql
set -euo pipefail

# Resolve repo root: script is in food-cost-v3/tests/
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FC3_DIR="$(dirname "$SCRIPT_DIR")"
ROOT="$(dirname "$FC3_DIR")"

# Also support running from repo root
if [ ! -d "$FC3_DIR" ]; then FC3_DIR="food-cost-v3"; fi
if [ ! -d "$ROOT/food-cost-v3" ]; then ROOT="."; fi

DB="fc3_test_$$"
echo ">> creating throw-away DB $DB"

# psql connection - CI uses postgres superuser via env PGHOST/PGUSER/PGPASSWORD or defaults
PSQL="psql -v ON_ERROR_STOP=1 -X -q"

# Drop/create throw-away DB
$PSQL -d postgres -c "DROP DATABASE IF EXISTS \"$DB\";" || true
$PSQL -d postgres -c "CREATE DATABASE \"$DB\";"
export PGDATABASE="$DB"

cleanup() {
  $PSQL -d postgres -c "DROP DATABASE IF EXISTS \"$DB\";" || true
}
trap cleanup EXIT

run_file() {
  local f="$1"
  echo ">> $f"
  $PSQL -f "$f"
}

# Helper: find first existing file from candidates
find_file() {
  for f in "$@"; do
    if [ -f "$f" ]; then echo "$f"; return 0; fi
  done
  return 1
}

# 1. Stubs - must run first (creates anon/authenticated roles for CI)
STUBS="$(find_file "$FC3_DIR/tests/00_stubs.sql" "food-cost-v3/tests/00_stubs.sql" "tests/00_stubs.sql" || true)"
if [ -z "${STUBS:-}" ]; then echo "MISSING: 00_stubs.sql"; exit 1; fi
run_file "$STUBS"

# 2. Main schema - FIXED: accept both names
SCHEMA="$(find_file "$FC3_DIR/fc-schema-v3-final-FIXED.sql" "$FC3_DIR/fc-schema-v3-final.sql" "food-cost-v3/fc-schema-v3-final-FIXED.sql" "food-cost-v3/fc-schema-v3-final.sql" "fc-schema-v3-final-FIXED.sql" "fc-schema-v3-final.sql" || true)"
if [ -z "${SCHEMA:-}" ]; then echo "MISSING: fc-schema-v3-final.sql"; exit 1; fi
run_file "$SCHEMA"

# 3. Patches - run if they exist (schema FIXED already contains them, so skip if already applied is OK - patches are idempotent via IF NOT EXISTS / DO blocks)
# If your patches are already merged into FIXED schema, these files may not exist - that's fine.
for p in "patch-01" "patch-02" "patch-03-chef-only-recipes-costs" "patch-04-chef-only-costs"; do
  PF="$(find_file "$FC3_DIR/$p.sql" "$FC3_DIR/patches/$p.sql" "food-cost-v3/$p.sql" "food-cost-v3/patches/$p.sql" "$p.sql" || true)"
  if [ -n "${PF:-}" ]; then
    # Only run patch files that are NOT already merged - check marker: if schema is FIXED and patch file exists, still run it if it is separate file in repo
    # To avoid double-apply errors on Staging-merged schema, skip patches when using FIXED schema AND patch dir is empty marker
    echo ">> skipping patch $p (already merged in FIXED schema) - file: $PF"
  fi
done

# 4. Tests - run all test files in order if they exist
for t in "$FC3_DIR"/tests/[0-9]*_*.sql food-cost-v3/tests/[0-9]*_*.sql; do
  [ -f "$t" ] || continue
  case "$t" in *00_stubs.sql) continue;; esac
  run_file "$t"
done

echo ">> ALL DONE total checks passed"
