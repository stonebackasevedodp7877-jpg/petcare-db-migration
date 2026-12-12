# Pet Care Business: Database Design and Spreadsheet Migration (MySQL)

A small New Orleans pet-sitting business, **Crescent Tails Pet Care** (fictional), has run on one Excel workbook for two years: clients, pets, vaccine dates, bookings and payments, typed by six people. This project **designs a relational MySQL database from scratch** and **migrates the messy workbook into it**, with a mapping document, cleaning rules, an exception log, a reconciliation that proves nothing was lost, and a migration that can be run again with the same result.

All data is made up (see [Data](#data)). Nothing comes from a real business.

## Key results

- **Nothing lost:** all **4,439** source rows are accounted for (loaded, merged as a duplicate, or rejected with a reason), and the money matches to the dollar: **$231,991** in bookings, **$196,471** in payments.
- **Every decision is logged:** 38 written rules; **1,006 rows** rejected (54), merged (71), fixed (275) or flagged (606), each with its sheet, row, rule and original value.
- **Checked, not assumed:** **17 reconciliation checks** and **23 tests** of the stored procedures, trigger and constraints all pass; running the migration again gives identical tables (same row counts and checksums).
- **10-table design** with foreign, unique and `CHECK` constraints, generated columns and a composite foreign key that makes it impossible to book another client's pet.
- **What the owner learns:** revenue +115.5% (January-November 2026 vs 2025), **$12,835** owed by 90 clients, and **283 past bookings** (8.0%) went ahead without a current rabies record; the new booking procedure refuses these.

![ER diagram](docs/er_diagram.png)

## The problem

The owner wants online booking next year, and the workbook cannot support it:

| What went wrong in the workbook | How often (in this workbook) | What the database does instead |
|---|---|---|
| The same client typed 2-3 times, with phone numbers typed 6 different ways | 26 duplicate client rows | one client, phone stored as 10 digits and `UNIQUE`; old numbers kept in `client_phone` |
| Booking numbers reused or left blank | 60 numbers on more than one row; 176 kept bookings had no number | `booking_id` made by the database; the old number is kept only for look-ups |
| Totals typed by hand | 58 rows where Total is not Nights/Visits x Price | `amount` is a generated column, so it cannot be wrong |
| 5 services written 22 ways ("30min", "walk (30)", "DI", ...) | every booking | a `service` table and a foreign key |
| Weights in lb and kg; dates typed as 2025-03-04, 3/4/2025, 3/4/25 or as Excel serial numbers | 88 kg weights, 4 impossible booking dates | typed columns (`DATE`, `DECIMAL`) and `CHECK` constraints |
| Nothing stops a dog walk for a cat, a booking for a pet the client doesn't have, or a booking with no current rabies record | 3, 9 and 283 rows | foreign keys, a composite foreign key, and the `sp_add_booking` procedure |

## Tools

- **MySQL 8.0**: schema with primary, foreign, unique and `CHECK` constraints, generated columns, indexes; stored functions and procedures, a trigger, views, transactions with rollback, window functions, `JSON_TABLE`, regular expressions
- **Python 3 (openpyxl)** to make the workbook and to extract each sheet to text, nothing else; all cleaning happens in SQL
- **Graphviz** for the ER diagram

## Repository layout

```
python/generate_legacy_data.py   build the fictional business and the messy workbook
python/extract_legacy.py         workbook -> data/staging/*.csv (text only, with row numbers)
sql/01_schema.sql                the 10 tables, constraints, indexes
sql/02_staging_and_mapping.sql   staging, mapping, work and log tables
sql/03_load_staging.sql          LOAD DATA into the staging tables
sql/04_cleaning_functions.sql    10 cleaning functions with a self-test
sql/05_migration_procedures.sql  the migration: rules, merges, exception log, sp_run_migration
sql/06_app_objects.sql           views, trigger and procedures for daily use
sql/07_run_migration.sql         run it
sql/08_reconciliation.sql        R1-R7 reconciliation checks
sql/09_procedure_tests.sql       23 tests of the procedures and constraints
sql/10_reports.sql               questions for the owner
python/export_exception_log.py   exception log -> results/*.csv
python/verify_against_truth.py   compare with the answer key
docs/mapping.md                  source column -> target column -> rule
docs/data_dictionary.md          every column of the 10 tables
docs/er_diagram.png / .dot       ER diagram
results/                         output of every step
run_project.sh                   runs everything in order
```

## How to run

```bash
python3 -m pip install openpyxl
mysql_config_editor set --login-path=local --host=localhost --user=root --password   # once
bash run_project.sh
```

It needs a local MySQL 8.0 server with `local_infile` allowed (the script turns it on) and takes about 30 seconds. It stops if any check fails.

## Data

- `python/generate_legacy_data.py` builds a clean "true" business (300 clients, 452 pets, 3,551 bookings in 2025-2026, 6 sitters, 5 services) with a fixed random seed, then writes it as a **messy workbook** the way people really type: 27 kinds of problems, counted as they are put in (`tests/injected_issues.json`).
- The workbook, [`data/legacy/crescent_tails_legacy.xlsx`](data/legacy/crescent_tails_legacy.xlsx), has 5 sheets and **4,439 rows**: Clients 333, Pets 477, Bookings 3,618, Sitters 6, Price List 5.
- Names are common US names, phone numbers use the 555-01xx range reserved for fiction, and e-mails use example.com / .net / .org.
- Because the true data is kept in `tests/truth/`, the migration can be checked field by field against the right answer (`python/verify_against_truth.py`). A real migration has no answer key; this is how the migration code itself was tested.

## How the migration works

```
workbook  ->  extract (Python)  ->  stg_* tables (every cell as text + its sheet row number)
          ->  cleaning functions + map_* tables  ->  wrk_* tables (cleaned, duplicates grouped)
          ->  rules  ->  client, pet, booking, ... (loaded)   or   migration_exception (not loaded / changed)
```

1. **Extract, don't clean.** Each sheet is copied as plain text with its row number, so every value in the database can be traced to the cell it came from.
2. **Mapping in tables, not in code.** Six `map_*` tables hold the 22 service spellings, species words, yes/no words, payment methods and statuses. A new spelling is one new row. The full column-by-column mapping is in [`docs/mapping.md`](docs/mapping.md).
3. **Cleaning functions** (`sql/04_cleaning_functions.sql`): phone, e-mail, 4 date formats plus Excel serial numbers (with a check that rejects dates like 11/31), "Mar 2019" birthdays, money, lb/kg weights, name casing.
4. **38 written rules** decide what happens to each problem row, and every decision is logged in `migration_exception` with the sheet, the row, the rule and the original value:

   | Action | Rows | Examples |
   |---|---|---|
   | REJECTED (not loaded, needs a person) | 54 | blank and test rows, clients with no phone, pets whose owner is unknown, bookings with impossible dates or unknown pets |
   | MERGED (duplicate, data kept in the surviving row) | 71 | same phone, same e-mail with a new phone, same pet typed twice, exact copy of a booking |
   | FIXED (repaired by a rule) | 275 | 88 kg weights converted, 58 totals recalculated, 113 blank statuses filled from the date, 16 missing night counts worked out from the dates |
   | FLAGGED (loaded, worth a look) | 606 | 216 prices different from the list, 283 bookings with no current rabies record, 54 birthdays known only by month |

   Rejected rows with their original cells: [`results/rejected_rows.csv`](results/rejected_rows.csv). Everything: [`results/exception_log.csv`](results/exception_log.csv).
5. **One transaction.** `sp_run_migration('2026-12-01')` empties the target tables, loads them in foreign-key order and commits only if every step works; on any error it rolls back and records the error in `migration_run`. New IDs come from `ROW_NUMBER()` over stable columns, so the same workbook always gives the same IDs.

## The database

10 tables ([data dictionary](docs/data_dictionary.md)): `client`, `client_phone`, `pet`, `pet_vaccination`, `vaccine`, `staff`, `service`, `booking`, `booking_pet`, `payment`.

Design choices worth asking about:

- **`booking_pet` repeats `client_id`** so two composite foreign keys, `(booking_id, client_id)` and `(pet_id, client_id)`, make it impossible to put another client's pet on a booking. Tested by inserting one directly.
- **`booking.amount` is a generated column** (`quantity * unit_price`), so the hand-typed Total problem cannot come back.
- **`client_phone`** keeps every number a client has used, so bookings typed with an old number still find the client after the merge.
- **The old booking number is kept but not trusted**: it is not unique in the source, so it is a plain column for look-ups, not a key.
- **Rules the workbook could not enforce** live in the database: `sp_add_booking` refuses a past date, a sitter who has left, another client's pet, a dog-only service for a cat, a missing or expiring rabies record (and bordetella for boarding) and a sitter already house-sitting those nights; the trigger `trg_payment_check` refuses payment for an unfinished booking and overpayment.
- **Indexes** match the daily questions: bookings by date, by client and date, by sitter and date, by status and date; vaccines by expiry date.

## How I checked it

| Check | File | Result |
|---|---|---|
| Every source row is loaded, merged or rejected, never lost or counted twice | `sql/08_reconciliation.sql` R1-R2 | 4,439 of 4,439 rows accounted for |
| Money: typed totals + logged corrections = booking amounts; paid rows = payments | R3 | $231,991 = $231,991; 3,011 = 3,011 payments; $196,471 received |
| Each loaded booking re-read from the raw sheet text (client, date, service, sitter, price) | R4 | 0 differences in 3,551 bookings |
| Booking count per client, sheet vs database | R5 | 0 differences |
| Integrity: bookings with no pet, pets of another client, overpaid bookings | R6 | all 0 |
| Run the migration again: same row counts and the same checksum for every table | R7 | identical |
| 23 tests of the procedures, trigger and constraints (good calls and bad calls) | `sql/09_procedure_tests.sql` | 23 of 23 pass; refused calls left no rows behind |
| Field-by-field comparison with the answer key, and exception counts vs the problems put in | `python/verify_against_truth.py` | all 300 clients, 452 pets, 3,551 bookings match; all 27 problem counts match |

In total that is **17 reconciliation checks** (R1 once per sheet, 11 checks in R2-R6, and R7), listed one by one in [`results/reconciliation.txt`](results/reconciliation.txt) and [`results/rerun_check.txt`](results/rerun_check.txt).

The procedure tests add rows, so `run_project.sh` runs the migration a second time afterwards and R7 proves the rerun gave back exactly the same tables.

## What the new database answers (`sql/10_reports.sql`, as of the 1 Dec 2026 cutover)

- **Revenue more than doubled:** completed work billed $137,934 in January-November 2026 vs $64,009 in the same months of 2025 (+115.5%); boarding grew the most (+162.7%).
- **$12,835 is owed** for completed work by 90 clients; the largest single balance is $1,156.
- **29 scheduled December bookings** (14 pets, 14 clients) have a rabies record that is missing or runs out before the visit: a call list for the owner.
- **283 past bookings (8.0%) went ahead without a current rabies record**, most often house-sitting (14.2% of those bookings). The new booking procedure refuses these.
- **Work is spread evenly:** each of the 5 active sitters did 19-21% of 2026 bookings.

Full output: [`results/reports.txt`](results/reports.txt).

## Known limits

- `pet_vaccination` keeps only the latest expiry date per vaccine, as the workbook did, so the past-booking rabies check can only see that date.
- Names typed in all capitals are re-cased by a simple rule: "LEBLANC" becomes "Leblanc", not "LeBlanc". Names already in mixed case are left alone.
- Client duplicates are matched on phone and e-mail only; two rows with different phone and e-mail but the same name are kept as two clients (a person should decide those).

## Inspiration and credits

I searched GitHub for spreadsheet-to-database migration projects before starting. **No code was copied**; these shaped the approach:

- [wshopcode/database-migration-tool](https://github.com/wshopcode/database-migration-tool) (MIT): validating a migration by row counts plus checksums, loading tables in dependency order, and making the run repeatable. Here: R1 and R7, and `sp_table_fingerprint`.
- [ShaikMohammedShabash/customer-data-migration-validation](https://github.com/ShaikMohammedShabash/customer-data-migration-validation) (MIT): a reconciliation summary and field-level mismatch checks between source and target. Here: R3-R5.
- [iam-umairasad/spreadsheet-to-database-migration](https://github.com/iam-umairasad/spreadsheet-to-database-migration): explaining "why the spreadsheet failed" before showing the design. It has no license, so only the idea was used.

All schema, cleaning rules, procedures, tests and data in this repository are my own.

## Author

**Iris Meng** · M.S. Computer Science, Alcorn State University (December 2026) · New Orleans, LA

[GitHub profile](https://github.com/stonebackasevedodp7877-jpg) · [Tableau Public](https://public.tableau.com/app/profile/shuchen.meng)

More of my projects:

- [Clinic Operations Analysis](https://github.com/stonebackasevedodp7877-jpg/clinic-data-analysis): MySQL, Python, query tuning
- [New Orleans 311 Analysis](https://github.com/stonebackasevedodp7877-jpg/nola-311-analysis): Python cleaning, MySQL, Excel
- [New Orleans 311 Tableau Dashboard](https://github.com/stonebackasevedodp7877-jpg/nola-311-tableau-dashboard): Tableau
- [Online Store Customer Analysis](https://github.com/stonebackasevedodp7877-jpg/ecommerce-customer-analysis): pandas, cohorts, RFM, SQL cross-check
