"""
EXTRACT step: copy every sheet of the legacy workbook into plain CSV files, exactly as typed.

Nothing is cleaned here. Every cell becomes text (real Excel dates become YYYY-MM-DD), and each
row keeps its sheet row number, so every rejected or fixed row can be traced back to the
workbook. All cleaning happens later, in SQL.

Usage:  python3 python/extract_legacy.py [path/to/workbook.xlsx]
Output: data/staging/<sheet>.csv
"""
import csv
import datetime as dt
import sys
from pathlib import Path

from openpyxl import load_workbook

ROOT = Path(__file__).resolve().parent.parent
SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "data" / "legacy" / "crescent_tails_legacy.xlsx"
OUT = ROOT / "data" / "staging"
SHEETS = {"Clients": "clients.csv", "Pets": "pets.csv", "Bookings": "bookings.csv",
          "Sitters": "sitters.csv", "Price List": "price_list.csv"}


def as_text(v):
    if v is None:
        return ""
    if isinstance(v, dt.datetime):
        return v.date().isoformat()
    if isinstance(v, dt.date):
        return v.isoformat()
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    return str(v)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    wb = load_workbook(SRC, read_only=True, data_only=True)
    for sheet, fname in SHEETS.items():
        ws = wb[sheet]
        rows = ws.iter_rows(values_only=True)
        header = next(rows)
        n = 0
        with open(OUT / fname, "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f, quoting=csv.QUOTE_ALL, lineterminator="\n")
            w.writerow(["source_row"] + [h for h in header])
            for i, r in enumerate(rows, start=2):           # sheet row 1 is the header
                cells = [as_text(v) for v in r][: len(header)]
                cells += [""] * (len(header) - len(cells))
                w.writerow([i] + cells)
                n += 1
        print(f"{sheet:<11} {n:>5} rows -> data/staging/{fname}")


if __name__ == "__main__":
    main()
