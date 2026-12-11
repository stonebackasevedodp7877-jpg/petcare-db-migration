"""
Write the migration's exception log to CSV files the business owner can open in Excel.

  results/exception_log.csv  every row the migration rejected, merged, fixed or flagged
  results/rejected_rows.csv  only the rejected rows, with the original cells from the workbook,
                             so someone can fix them by hand and add them later

Usage:  MYSQL_CMD="mysql --login-path=local" python3 python/export_exception_log.py
"""
import csv
import os
import shlex
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESULTS = ROOT / "results"
STAGING = ROOT / "data" / "staging"
MYSQL = shlex.split(os.environ.get("MYSQL_CMD", "mysql --login-path=local"))
SHEET_FILES = {"Clients": "clients.csv", "Pets": "pets.csv", "Bookings": "bookings.csv"}

SQL = """
SELECT e.sheet, e.source_row, e.action, e.rule_code, COALESCE(e.detail, ''), COALESCE(e.merged_into_row, '')
FROM migration_exception e
WHERE e.run_id = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded')
ORDER BY FIELD(e.sheet, 'Clients', 'Pets', 'Bookings'), e.source_row, e.rule_code
"""


def main():
    out = subprocess.run(MYSQL + ["-B", "-N", "petcare", "-e", SQL], capture_output=True, text=True, check=True)
    rows = [line.split("\t") for line in out.stdout.splitlines()]
    RESULTS.mkdir(exist_ok=True)

    header = ["sheet", "source_row", "action", "rule_code", "detail", "merged_into_row"]
    with open(RESULTS / "exception_log.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)

    # original cells for each rejected row
    raw = {}
    for sheet, name in SHEET_FILES.items():
        with open(STAGING / name, newline="") as f:
            reader = csv.reader(f)
            cols = next(reader)[1:]
            for r in reader:
                cells = [f"{c}={v}" for c, v in zip(cols, r[1:]) if v.strip()]
                raw[(sheet, r[0])] = " | ".join(cells) if cells else "(blank row)"

    rejected = [r for r in rows if r[2] == "REJECTED"]
    with open(RESULTS / "rejected_rows.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["sheet", "source_row", "rule_code", "detail", "original_cells"])
        for r in rejected:
            w.writerow([r[0], r[1], r[3], r[4], raw.get((r[0], r[1]), "")])

    print(f"Saved results/exception_log.csv ({len(rows)} rows) and results/rejected_rows.csv ({len(rejected)} rows)")


if __name__ == "__main__":
    main()
