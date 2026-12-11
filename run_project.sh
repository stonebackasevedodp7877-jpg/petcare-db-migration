#!/usr/bin/env bash
# =============================================================================
# Crescent Tails Pet Care - database design + spreadsheet migration, one-command runner
#   STEP 1  make the messy legacy workbook (fictional data)     -> data/legacy/
#   STEP 2  extract every sheet to raw text CSV                 -> data/staging/
#   STEP 3  build the database: schema, staging, mapping tables, cleaning functions, procedures
#   STEP 4  run the migration                                    -> results/migration_run.txt
#   STEP 5  reconcile source vs target                           -> results/reconciliation.txt
#   STEP 6  test the stored procedures, trigger and constraints  -> results/procedure_tests.txt
#   STEP 7  run the migration again and prove it gives the same tables -> results/rerun_check.txt
#   STEP 8  reports for the owner                                -> results/reports.txt
#   STEP 9  export the exception log                             -> results/*.csv
#   STEP 10 check everything against the answer key              -> results/verify_against_truth.txt
# Needs: python3 with openpyxl, MySQL 8.0 server and client.
# One-time MySQL login setup (keeps your password out of this project):
#     mysql_config_editor set --login-path=local --host=localhost --user=root --password
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"
[ -d /usr/local/mysql/bin ] && export PATH="/usr/local/mysql/bin:$PATH"
MYSQL_CMD="${MYSQL_CMD:-mysql --login-path=local}"
export MYSQL_CMD
step() { printf '\n========== %s ==========\n' "$1"; }
check() {   # stop if a results file reports a failed check
    if grep -qw FAIL "$1"; then echo "A check FAILED - see $1"; exit 1; fi
    echo "Saved $1 (all checks PASS)"
}
mkdir -p results

step "STEP 1  Legacy workbook"
if [ -f data/legacy/crescent_tails_legacy.xlsx ] && [ -f tests/injected_issues.json ]; then
    echo "data/legacy/crescent_tails_legacy.xlsx already exists; skipping (delete it to rebuild)."
else
    python3 python/generate_legacy_data.py
fi

step "STEP 2  Extract"
python3 python/extract_legacy.py

step "STEP 3  Build the database"
$MYSQL_CMD -e "SET GLOBAL local_infile = 1;"
$MYSQL_CMD < sql/01_schema.sql
$MYSQL_CMD < sql/02_staging_and_mapping.sql
$MYSQL_CMD --local-infile=1 --table < sql/03_load_staging.sql
$MYSQL_CMD < sql/04_cleaning_functions.sql > /dev/null
$MYSQL_CMD < sql/05_migration_procedures.sql
$MYSQL_CMD < sql/06_app_objects.sql
echo "Database petcare is ready (10 tables, 6 mapping tables, 10 functions, 11 procedures, 4 views, 1 trigger)."

step "STEP 4  Migrate"
$MYSQL_CMD --table < sql/07_run_migration.sql > results/migration_run.txt
head -5 results/migration_run.txt

step "STEP 5  Reconcile"
$MYSQL_CMD --table < sql/08_reconciliation.sql > results/reconciliation.txt
check results/reconciliation.txt

step "STEP 6  Procedure tests"
$MYSQL_CMD --table < sql/09_procedure_tests.sql > results/procedure_tests.txt
check results/procedure_tests.txt

step "STEP 7  Run the migration again"
$MYSQL_CMD --table < sql/07_run_migration.sql > /dev/null
$MYSQL_CMD --table < sql/08_reconciliation.sql > results/rerun_check.txt
check results/rerun_check.txt

step "STEP 8  Reports"
$MYSQL_CMD --table < sql/10_reports.sql > results/reports.txt
echo "Saved results/reports.txt"

step "STEP 9  Exception log"
python3 python/export_exception_log.py

step "STEP 10  Verify against the answer key"
python3 python/verify_against_truth.py | tee results/verify_against_truth.txt
step "Done"
