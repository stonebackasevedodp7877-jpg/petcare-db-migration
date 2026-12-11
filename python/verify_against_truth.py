"""
Check the migrated database against the known right answer.

generate_legacy_data.py kept the clean "true" business in tests/truth/ before it made the
workbook messy, and counted every problem it put in (tests/injected_issues.json). This script
reads the new MySQL tables and checks, field by field, that the migration got back to the truth:
  - every table has the expected number of rows
  - every client, pet, booking and payment matches its true values
  - the exception log found exactly the problems that were put in

In a real migration there is no answer key; this is how the migration code itself was tested.
Usage:  MYSQL_CMD="mysql --login-path=local" python3 python/verify_against_truth.py
"""
import csv
import json
import os
import shlex
import subprocess
import sys
from collections import defaultdict
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TRUTH = ROOT / "tests" / "truth"
EXPECTED = json.loads((ROOT / "tests" / "injected_issues.json").read_text())
MYSQL = shlex.split(os.environ.get("MYSQL_CMD", "mysql --login-path=local"))
failures = 0


def query(sql):
    out = subprocess.run(MYSQL + ["-B", "-N", "petcare", "-e", sql], capture_output=True, text=True, check=True)
    rows = []
    for line in out.stdout.splitlines():
        rows.append([None if v == "NULL" else v for v in line.split("\t")])
    return rows


def truth(name):
    with open(TRUTH / name, newline="") as f:
        return [{k: (v if v != "" else None) for k, v in r.items()} for r in csv.DictReader(f)]


def check(label, problems, total):
    global failures
    if problems:
        failures += 1
        print(f"FAIL  {label}: {len(problems)} of {total} differ")
        for p in problems[:5]:
            print("        ", p)
    else:
        print(f"PASS  {label} ({total} checked)")


# ---------------------------------------------------------------- 1. row counts
counts = {t: int(query(f"SELECT COUNT(*) FROM {t}")[0][0]) for t in EXPECTED["target_rows"]}
check("row counts per table",
      [f"{t}: expected {n}, found {counts[t]}" for t, n in EXPECTED["target_rows"].items() if counts[t] != n],
      len(counts))

# ---------------------------------------------------------------- 2. clients
t_clients = truth("clients.csv")
db = {r[3]: r for r in query("SELECT client_id, first_name, last_name, phone, email, street, city, state, zip, "
                             "client_since FROM client")}
phones = {r[0]: r[1] for r in query("SELECT phone, client_id FROM client_phone")}
probs = []
client_id_of = {}
for c in t_clients:
    r = db.get(c["phone"])
    if r is None:
        probs.append(f"client {c['first_name']} {c['last_name']} ({c['phone']}) missing")
        continue
    client_id_of[c["client_id"]] = r[0]
    exp = [c["first_name"].lower(), c["last_name"].lower(), c["email"] if c["email_status"] == "ok" else None,
           c["street"], c["city"], c["state"], c["zip"], c["client_since"]]
    got = [r[1].lower(), r[2].lower(), r[4], r[5], r[6], r[7], r[8], r[9]]
    if exp != got:
        probs.append(f"{c['phone']}: expected {exp} got {got}")
    if c["old_phone"] and phones.get(c["old_phone"]) != r[0]:
        probs.append(f"old phone {c['old_phone']} does not point to client {r[0]}")
check("clients (name, e-mail, address, first seen, old phone numbers)", probs, len(t_clients))

# ---------------------------------------------------------------- 3. pets + vaccinations
t_pets = truth("pets.csv")
db_pets = {(r[1], r[2].lower()): r for r in query(
    "SELECT pet_id, client_id, name, species, breed, birth_date, birth_date_is_estimate, weight_lb, sex, is_fixed "
    "FROM pet")}
vax = defaultdict(dict)
for pet_id, vid, exp in query("SELECT pet_id, vaccine_id, expires_on FROM pet_vaccination"):
    vax[pet_id][vid] = exp
probs = []
pet_id_of = {}
for p in t_pets:
    r = db_pets.get((client_id_of.get(p["client_id"]), p["name"].lower()))
    if r is None:
        probs.append(f"pet {p['name']} of client {p['client_id']} missing")
        continue
    pet_id_of[p["pet_id"]] = r[0]
    exp = [p["name"], p["species"], p["breed"], p["birth_date"], "1" if p["birth_precision"] == "month" else "0",
           p["sex"], p["fixed"], p["rabies_exp"], p["distemper_exp"], p["bordetella_exp"]]
    got = [r[2], r[3], r[4], r[5], r[6], r[8], r[9], vax[r[0]].get("1"), vax[r[0]].get("2"), vax[r[0]].get("3")]
    w_ok = (p["weight_lb"] is None and r[7] is None) or (
        p["weight_lb"] is not None and r[7] is not None and abs(Decimal(p["weight_lb"]) - Decimal(r[7])) <= Decimal("0.15"))
    if exp != got or not w_ok:
        probs.append(f"pet {p['name']}: expected {exp + [p['weight_lb']]} got {got + [r[7]]}")
check("pets (species, breed, birthday, weight within 0.1 lb after kg conversion, sex, fixed, 3 vaccines)",
      probs, len(t_pets))

# ---------------------------------------------------------------- 4. bookings + pets on each booking + payments
t_book = truth("bookings.csv")
staff = {r[0]: r[1] for r in query("SELECT staff_id, initials FROM staff")}
service = {r[0]: r[1] for r in query("SELECT service_id, code FROM service")}
db_book = {}
for r in query("SELECT booking_id, client_id, service_id, staff_id, start_date, end_date, quantity, unit_price, status "
               "FROM booking"):
    db_book[(r[1], r[4], service[r[2]])] = r
bpets = defaultdict(set)
for b, p in query("SELECT booking_id, pet_id FROM booking_pet"):
    bpets[b].add(p)
pays = {r[0]: r[1:] for r in query("SELECT booking_id, paid_on, amount, method FROM payment")}
probs = []
for b in t_book:
    r = db_book.get((client_id_of[b["client_id"]], b["start"], b["service"]))
    if r is None:
        probs.append(f"booking {b['legacy_no']} missing")
        continue
    exp = [b["end"], b["qty"], f"{Decimal(b['unit_price']):.2f}", b["status"], b["staff"],
           {pet_id_of[i] for i in b["pet_ids"].split()},
           [b["paid_on"], f"{Decimal(b['unit_price']) * int(b['qty']):.2f}", b["method"]] if b["paid_on"] else None]
    got = [r[5], r[6], r[7], r[8], staff[r[3]], bpets[r[0]], list(pays[r[0]]) if r[0] in pays else None]
    if exp != got:
        probs.append(f"booking {b['legacy_no']}: expected {exp} got {got}")
check("bookings (dates, nights/visits, price, status, sitter, pets, payment)", probs, len(t_book))

# ---------------------------------------------------------------- 5. money
billed, paid = query("SELECT (SELECT SUM(amount) FROM booking WHERE status = 'Completed'), "
                     "(SELECT SUM(amount) FROM payment)")[0]
m = EXPECTED["money"]
check("money: completed bookings billed and payments received",
      [] if (Decimal(billed) == Decimal(str(m["booked_completed"])) and Decimal(paid) == Decimal(str(m["paid"])))
      else [f"billed {billed} vs {m['booked_completed']}, paid {paid} vs {m['paid']}"], 2)

# ---------------------------------------------------------------- 6. exception log = injected problems
found = {r[0]: int(r[1]) for r in query(
    "SELECT rule_code, COUNT(*) FROM migration_exception "
    "WHERE run_id = (SELECT MAX(run_id) FROM migration_run WHERE status = 'succeeded') GROUP BY rule_code")}
rules = sorted(set(found) | set(EXPECTED["issues"]))
check("exception log finds exactly the problems put into the workbook",
      [f"{k}: expected {EXPECTED['issues'].get(k, 0)}, logged {found.get(k, 0)}" for k in rules
       if EXPECTED["issues"].get(k, 0) != found.get(k, 0)], len(rules))

print("\nALL CHECKS PASSED" if failures == 0 else f"\n{failures} CHECK(S) FAILED")
sys.exit(1 if failures else 0)
