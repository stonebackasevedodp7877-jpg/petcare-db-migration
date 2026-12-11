"""
Build the made-up "legacy" Excel workbook that the migration starts from.

Crescent Tails Pet Care is a FICTIONAL New Orleans dog-walking and pet-sitting
business. Every name, phone number (555-01xx test range) and e-mail address
(example.com/.net/.org) below is invented.

How it works:
  1. Create a clean "true" business (clients, pets, sitters, bookings, payments).
  2. Write it into a messy Excel workbook the way a busy owner would have typed
     it over two years: mixed date formats, duplicate clients, pet names in one
     cell, typos, copy-pasted rows, test rows...
  3. Save the clean truth to tests/truth/ and the number of each injected
     problem to tests/injected_issues.json, so the migration can be checked
     against a known right answer.

Fixed random seed, so every run produces the same workbook.
Usage:  python3 python/generate_legacy_data.py
"""
import csv
import datetime as dt
import json
import random
from collections import Counter
from pathlib import Path

from openpyxl import Workbook
from openpyxl.styles import Font

SEED = 20261211
CUTOVER = dt.date(2026, 12, 1)           # the day the workbook was frozen
FIRST_BOOKING = dt.date(2025, 1, 2)
LAST_BOOKING = dt.date(2026, 12, 31)     # December 2026 = scheduled, not yet done

ROOT = Path(__file__).resolve().parent.parent
LEGACY_XLSX = ROOT / "data" / "legacy" / "crescent_tails_legacy.xlsx"
TRUTH_DIR = ROOT / "tests" / "truth"
ISSUES_JSON = ROOT / "tests" / "injected_issues.json"

rng = random.Random(SEED)
issues = Counter()

# --------------------------------------------------------------------------- reference data
SERVICES = {  # code: (price list name, price, unit, species allowed)
    "WALK30": ("30-Minute Walk", 25.00, "visit", {"Dog"}),
    "WALK60": ("60-Minute Walk", 40.00, "visit", {"Dog"}),
    "DROPIN": ("Drop-In Visit", 22.00, "visit", {"Dog", "Cat"}),
    "BOARD":  ("Overnight Boarding", 55.00, "night", {"Dog"}),
    "HOUSE":  ("House Sitting", 85.00, "night", {"Dog", "Cat"}),
}
SERVICE_SPELLINGS = {
    "WALK30": ["30 min walk", "Walk 30", "walk (30)", "30-Minute Walk", "30min", "30 MIN WALK"],
    "WALK60": ["60 min walk", "1 hr walk", "Walk 60", "hour walk", "60-Minute Walk"],
    "DROPIN": ["Drop-in", "drop in", "Drop In Visit", "DI", "Drop-In Visit"],
    "BOARD":  ["Boarding", "overnight boarding", "Board", "BOARDING", "Overnight Boarding"],
    "HOUSE":  ["House Sitting", "housesit", "House sit", "overnight sitting"],
}
STAFF = [  # initials, first, last, hired, left
    ("JD", "Jamie", "Dupre", dt.date(2022, 3, 1), None),
    ("MR", "Marisol", "Reyes", dt.date(2022, 6, 15), None),
    ("TL", "Tyler", "Landry", dt.date(2023, 1, 9), None),
    ("KB", "Keisha", "Brown", dt.date(2023, 8, 21), None),
    ("AN", "An", "Nguyen", dt.date(2024, 2, 5), None),
    ("RW", "Rob", "Walker", dt.date(2022, 3, 1), dt.date(2025, 6, 30)),
]
METHODS = {"Cash": ["cash", "Cash", "CASH"], "Card": ["card", "CC", "Credit", "Card"],
           "Venmo": ["Venmo", "venmo", "venmo "], "Zelle": ["Zelle", "zelle"],
           "Check": ["check", "chk", "Check"]}

FIRST = ["James", "Mary", "Robert", "Patricia", "John", "Jennifer", "Michael", "Linda", "David",
         "Elizabeth", "William", "Barbara", "Richard", "Susan", "Joseph", "Jessica", "Thomas",
         "Sarah", "Charles", "Karen", "Chris", "Lisa", "Daniel", "Nancy", "Matthew", "Betty",
         "Anthony", "Sandra", "Mark", "Ashley", "Paul", "Kimberly", "Steven", "Emily", "Andrew",
         "Donna", "Josh", "Michelle", "Kevin", "Carol", "Brian", "Amanda", "Ethan", "Melissa",
         "Tran", "Mai", "Luis", "Ana", "Andre", "Monique", "Darnell", "Tanya", "Remy", "Celeste",
         "Pierre", "Claire", "Jacques", "Nicole", "Marcus", "Renee", "Huy", "Linh", "Omar", "Leah"]
LAST = ["Boudreaux", "Thibodeaux", "Guidry", "Hebert", "Fontenot", "Broussard", "Robichaux",
        "Arceneaux", "Melancon", "Comeaux", "Smith", "Johnson", "Williams", "Jones", "Garcia",
        "Miller", "Davis", "Martinez", "Nguyen", "Tran", "Washington", "Jackson", "Harris",
        "Lewis", "Hall", "Allen", "Young", "King", "Wright", "Scott", "Green", "Baker", "Adams",
        "Nelson", "Carter", "Mitchell", "Perez", "Roberts", "Turner", "Phillips", "Campbell",
        "Parker", "Evans", "Edwards", "Collins", "Stewart", "Morris", "Rogers", "Reed", "Cook",
        "Bell", "Murphy", "Bailey", "Rivera", "Cooper", "Richardson", "Cox", "Howard", "Ward",
        "Pham", "Le", "Batiste", "Charles", "Joseph", "Pierre", "Gauthier", "Simoneaux"]
STREETS = ["Magazine St", "Tchoupitoulas St", "Prytania St", "Esplanade Ave", "Carrollton Ave",
           "Freret St", "Napoleon Ave", "Elysian Fields Ave", "Jefferson Hwy", "Williams Blvd",
           "Veterans Memorial Blvd", "Harahan Ave", "Citrus Blvd", "Oak St", "Banks St",
           "Orleans Ave", "Louisiana Ave", "Belle Chasse Hwy", "Manhattan Blvd", "Severn Ave"]
CITIES = [("New Orleans", ["70115", "70118", "70119", "70122", "70124", "70130"]),
          ("Metairie", ["70001", "70002", "70005", "70006"]),
          ("Kenner", ["70062", "70065"]), ("Harahan", ["70123"]), ("River Ridge", ["70123"]),
          ("Gretna", ["70053", "70056"])]
DOG_NAMES = ["Max", "Bella", "Luna", "Charlie", "Lucy", "Cooper", "Daisy", "Bailey", "Sadie",
             "Rocky", "Molly", "Bear", "Tucker", "Zoe", "Duke", "Gumbo", "Beignet", "Rex", "Penny",
             "Murphy", "Ruby", "Jax", "Roux", "Biscuit", "Maggie", "Ziggy", "Remy", "Boudin",
             "Scout", "Hazel", "Oliver", "Winston", "Rosie", "Louie", "Pepper", "Ellie", "Toby",
             "Gus", "Nola", "Chloe", "Milo", "Teddy", "Koda", "Willow", "Ace", "Marley"]
CAT_NAMES = ["Oliver", "Leo", "Kitty", "Mochi", "Smokey", "Simba", "Cleo", "Nala", "Tiger",
             "Shadow", "Pumpkin", "Praline", "Muffin", "Boots", "Jasper", "Pepper", "Ginger",
             "Felix", "Sushi", "Olive", "Midnight", "Callie", "Jinx", "Bijou"]
DOG_BREEDS = ["Labrador Retriever", "Golden Retriever", "German Shepherd", "French Bulldog",
              "Beagle", "Boxer", "Dachshund", "Poodle", "Shih Tzu", "Catahoula Leopard Dog",
              "Pit Bull Mix", "Chihuahua", "Australian Shepherd", "Mixed"]
CAT_BREEDS = ["Domestic Shorthair", "Domestic Longhair", "Siamese", "Maine Coon", "Tabby Mix"]


def rand_date(a, b):
    return a + dt.timedelta(days=rng.randint(0, (b - a).days))


# --------------------------------------------------------------------------- 1. the true business
phones_pool = [f"{ac}555{n:04d}" for ac in ("504", "985", "225", "337") for n in range(100, 200)]
rng.shuffle(phones_pool)
used_names = set()
clients = []
N_CLIENTS = 300
for cid in range(1, N_CLIENTS + 1):
    while True:
        first, last = rng.choice(FIRST), rng.choice(LAST)
        if (first, last) not in used_names:
            used_names.add((first, last))
            break
    city, zips = rng.choice(CITIES)
    r = rng.random()
    email_status = "ok" if r < 0.92 else ("missing" if r < 0.98 else "invalid")
    clients.append({
        "client_id": cid, "first_name": first, "last_name": last,
        "phone": phones_pool.pop(), "old_phone": None,
        "email": f"{first.lower()}.{last.lower()}{rng.randint(1, 99)}@{rng.choice(['example.com', 'example.net', 'example.org'])}",
        "email_status": email_status,
        "street": f"{rng.randint(100, 9899)} {rng.choice(STREETS)}", "city": city, "state": "LA",
        "zip": rng.choice(zips), "client_since": rand_date(dt.date(2023, 3, 1), dt.date(2026, 10, 31)),
    })
    if email_status != "ok":
        clients[-1]["email"] = None if email_status == "missing" else clients[-1]["email"]

pets = []
pid = 0
for c in clients:
    n = rng.choices([1, 2, 3], [60, 30, 10])[0]
    names = set()
    for _ in range(n):
        species = "Dog" if rng.random() < 0.78 else "Cat"
        pool = DOG_NAMES if species == "Dog" else CAT_NAMES
        name = rng.choice([x for x in pool if x not in names])
        names.add(name)
        pid += 1
        r = rng.random()
        if r < 0.75:
            birth, precision = rand_date(dt.date(2010, 1, 1), dt.date(2025, 6, 30)), "day"
        elif r < 0.88:
            birth, precision = rand_date(dt.date(2010, 1, 1), dt.date(2025, 6, 30)).replace(day=1), "month"
        else:
            birth, precision = None, None
        weight = None if rng.random() < 0.08 else (
            round(rng.uniform(8, 95), 1) if species == "Dog" else round(rng.uniform(6, 16), 1))
        fixed = None if rng.random() < 0.05 else (rng.random() < 0.86)

        def exp_date():
            r = rng.random()
            if r < 0.04:
                return None                                              # no record
            if r < 0.14:
                return rand_date(dt.date(2025, 4, 1), dt.date(2026, 10, 31))  # already expired
            return rand_date(dt.date(2026, 12, 15), dt.date(2029, 6, 30))
        pets.append({
            "pet_id": pid, "client_id": c["client_id"], "name": name, "species": species,
            "breed": rng.choice(DOG_BREEDS if species == "Dog" else CAT_BREEDS),
            "birth_date": birth, "birth_precision": precision, "weight_lb": weight,
            "sex": rng.choice(["M", "F"]), "fixed": fixed,
            "rabies_exp": exp_date(), "distemper_exp": exp_date(),
            "bordetella_exp": exp_date() if species == "Dog" else None,
        })
pets_by_client = {}
for p in pets:
    pets_by_client.setdefault(p["client_id"], []).append(p)

# 6 clients changed phone number (second row typed later with the new number)
for c in rng.sample([c for c in clients if c["email_status"] == "ok"], 6):
    c["old_phone"] = c["phone"]
    c["phone"] = phones_pool.pop()

bookings = []
seen_keys = set()


def staff_on(day):
    return [s for s in STAFF if s[3] <= day and (s[4] is None or day <= s[4])]


def add_booking(c, code, start, nights, pet_list):
    if start < FIRST_BOOKING or start > LAST_BOOKING or start < c["client_since"]:
        return
    end = start + dt.timedelta(days=nights) if SERVICES[code][2] == "night" else start
    if end > LAST_BOOKING:
        return
    key = (c["client_id"], start, code)
    if key in seen_keys:
        return
    seen_keys.add(key)
    qty = nights if SERVICES[code][2] == "night" else 1
    price = SERVICES[code][1]
    if rng.random() < 0.06:                       # loyalty discount
        price = round(price * 0.9)
    if start >= CUTOVER:
        status = "Scheduled"
    else:
        status = "Cancelled" if rng.random() < 0.04 else "Completed"
    paid_on, method = None, None
    if status == "Completed":
        p = rng.randint(0, 10)
        candidate = end + dt.timedelta(days=p)
        late = start >= dt.date(2026, 10, 15)
        if candidate < CUTOVER and rng.random() < (0.80 if late else 0.985):
            paid_on = candidate
            method = rng.choices(list(METHODS), [20, 30, 30, 15, 5])[0]
    bookings.append({
        "client_id": c["client_id"], "service": code, "staff": rng.choice(staff_on(start))[0],
        "start": start, "end": end, "qty": qty, "unit_price": float(price),
        "status": status, "pet_ids": [p["pet_id"] for p in pet_list],
        "paid_on": paid_on, "method": method,
    })


for c in clients:
    my = pets_by_client[c["client_id"]]
    dogs = [p for p in my if p["species"] == "Dog"]
    cats = [p for p in my if p["species"] == "Cat"]
    start_window = max(FIRST_BOOKING, c["client_since"])
    if start_window > LAST_BOOKING:
        continue
    span = (LAST_BOOKING - start_window).days
    if dogs and rng.random() < 0.30:                          # regular walker
        walks = rng.randint(10, 45)
        code = "WALK30" if rng.random() < 0.7 else "WALK60"
        for _ in range(walks):
            pl = dogs if (len(dogs) > 1 and rng.random() < 0.5) else [rng.choice(dogs)]
            add_booking(c, code, start_window + dt.timedelta(days=rng.randint(0, span)), 0, pl)
    if dogs and rng.random() < 0.40:                          # boarding trips
        for _ in range(rng.randint(1, 5)):
            add_booking(c, "BOARD", start_window + dt.timedelta(days=rng.randint(0, span)),
                        rng.randint(2, 9), dogs)
    if cats and rng.random() < 0.75:                          # cat drop-in trips (one row per day)
        for _ in range(rng.randint(1, 4)):
            s = start_window + dt.timedelta(days=rng.randint(0, span))
            for d in range(rng.randint(2, 6)):
                add_booking(c, "DROPIN", s + dt.timedelta(days=d), 0, cats)
    if rng.random() < 0.20:                                   # house sitting
        for _ in range(rng.randint(1, 3)):
            add_booking(c, "HOUSE", start_window + dt.timedelta(days=rng.randint(0, span)),
                        rng.randint(3, 10), my)
    if dogs and rng.random() < 0.35:                          # the odd drop-in for a dog
        for _ in range(rng.randint(1, 6)):
            add_booking(c, "DROPIN", start_window + dt.timedelta(days=rng.randint(0, span)), 0,
                        [rng.choice(dogs)])

pet_by_id_truth = {p["pet_id"]: p for p in pets}
bookings.sort(key=lambda b: (b["start"], b["client_id"], b["service"]))
for i, b in enumerate(bookings, 1):
    b["booking_id"] = i
    b["legacy_no"] = f"B-{1000 + i}"

# bookings where a pet had no current rabies record on the first day (expected finding)
for b in bookings:
    if b["status"] != "Cancelled" and any(
            pet_by_id_truth[i]["rabies_exp"] is None or pet_by_id_truth[i]["rabies_exp"] < b["start"]
            for i in b["pet_ids"]):
        issues["B_RABIES_NOT_CURRENT"] += 1

# --------------------------------------------------------------------------- 2. messy rendering
def fmt_phone(d):
    a, b, c = d[:3], d[3:6], d[6:]
    return rng.choice([f"({a}) {b}-{c}", f"{a}-{b}-{c}", f"{a}.{b}.{c}", d, f"+1 {a} {b} {c}",
                       f"{a} {b} {c}"])


def fmt_name(first, last):
    r = rng.random()
    if r < 0.40:
        return f"{first} {last}"
    if r < 0.65:
        return f"{last}, {first}"
    if r < 0.80:
        return f"{first} {last}".upper()
    if r < 0.90:
        return f"{first} {last}".lower()
    return f"  {first}  {last} "


def fmt_date(d, allow_cell=True):
    """Return a value for a cell: a real date, or text in one of several formats."""
    r = rng.random()
    if allow_cell and r < 0.55:
        return d                                     # real Excel date
    if r < 0.75:
        return f"{d.month}/{d.day}/{d.year}"
    if r < 0.88:
        return d.isoformat()
    if r < 0.95:
        return f"{d.month}/{d.day}/{d.year % 100:02d}"
    return (d - dt.date(1899, 12, 30)).days             # Excel serial number typed as a number


def fmt_money(x):
    return rng.choice([f"${x:,.2f}", f"{x:g}", f"${x:g}", f"{x:.1f}", x])


def fmt_email(e):
    r = rng.random()
    if r < 0.12:
        return e.upper()
    if r < 0.20:
        return f" {e} "
    return e


def bad_email(e):
    user = e.split("@")[0]
    return rng.choice([f"{user}@example", f"{user}.example.com", f"{user}@@example.com"])


# ---- Clients sheet
client_rows = []   # (sort_key, row list)
for c in clients:
    email_cell = "" if c["email_status"] == "missing" else (
        bad_email(c["email"]) if c["email_status"] == "invalid" else fmt_email(c["email"]))
    if c["email_status"] == "invalid":
        issues["C_BAD_EMAIL"] += 1
    state = rng.choice(["LA", "LA", "La", "Louisiana", "la"])
    zipv = c["zip"] if rng.random() < 0.6 else (int(c["zip"]) if rng.random() < 0.6 else f"{c['zip']}-{rng.randint(1000, 9999)}")
    if c["old_phone"]:
        # first row: older entry with the OLD phone; second row added later with the new phone
        client_rows.append([fmt_name(c["first_name"], c["last_name"]), fmt_phone(c["old_phone"]),
                            fmt_email(c["email"]), c["street"], c["city"], state, zipv,
                            fmt_date(c["client_since"]), ""])
        later = rand_date(c["client_since"] + dt.timedelta(days=30), CUTOVER - dt.timedelta(days=5))
        client_rows.append([fmt_name(c["first_name"], c["last_name"]), fmt_phone(c["phone"]),
                            fmt_email(c["email"]), c["street"], c["city"], state, zipv,
                            fmt_date(later), "new cell #"])
        issues["C_DUP_EMAIL"] += 1
        continue
    client_rows.append([fmt_name(c["first_name"], c["last_name"]), fmt_phone(c["phone"]), email_cell,
                        c["street"], c["city"], state, zipv, fmt_date(c["client_since"]), ""])
# 20 clients typed in twice with the same phone (different formatting, sometimes no e-mail)
for c in rng.sample([c for c in clients if not c["old_phone"]], 20):
    later = rand_date(c["client_since"], CUTOVER - dt.timedelta(days=1))
    email_cell = "" if (c["email_status"] != "ok" or rng.random() < 0.5) else fmt_email(c["email"])
    client_rows.append([fmt_name(c["first_name"], c["last_name"]), fmt_phone(c["phone"]), email_cell,
                        c["street"], c["city"], "LA", c["zip"], fmt_date(later), "dup?"])
    issues["C_DUP_PHONE"] += 1
# junk rows
for _ in range(2):
    client_rows.append([""] * 9)
    issues["C_BLANK"] += 1
client_rows.append(["Test Client", "504-555-0000", "test@example.com", "123 Test St", "New Orleans",
                    "LA", "70115", "1/1/2025", "delete me"])
client_rows.append(["TEST", "", "", "", "", "", "", "", "testing xlookup"])
issues["C_TEST"] += 2
for nm in ["Mrs. Theriot (neighbor of Hebert)", "walk-in lady w/ poodle", "Dana ??"]:
    client_rows.append([nm, "", "", "", "New Orleans", "LA", "", fmt_date(rand_date(dt.date(2025, 1, 1), CUTOVER)), "call back"])
    issues["C_NO_CONTACT"] += 1
rng.shuffle(client_rows)

# ---- Pets sheet
SPECIES_SPELLINGS = {"Dog": ["Dog", "dog", "DOG", "Dog ", "canine", "K9", "pup"],
                     "Cat": ["Cat", "cat", "CAT", "feline", "kitty"]}


def fmt_vax(d):
    if d is None:
        v = rng.choice(["", "", "N/A", "?", "unknown"])
        if v in ("?", "unknown"):
            issues["P_BAD_VAX_DATE"] += 1
        return v
    return fmt_date(d)


def fmt_birth(p):
    if p["birth_date"] is None:
        r = rng.random()
        if r < 0.5:
            return ""
        issues["P_BAD_DATE"] += 1
        return rng.choice(["?", "unknown", "rescue - not sure"])
    if p["birth_precision"] == "month":
        issues["P_APPROX_BIRTH"] += 1
        return p["birth_date"].strftime("%b %Y")
    return fmt_date(p["birth_date"])


def fmt_weight(w):
    if w is None:
        return ""
    r = rng.random()
    if r < 0.35:
        return w
    if r < 0.60:
        return f"{w:g} lbs"
    if r < 0.80:
        return f"{w:g}lb"
    issues["P_KG_CONVERTED"] += 1
    return f"{round(w / 2.20462, 1):g} kg"


def fmt_fixed(f, species):
    if f is None:
        return rng.choice(["", "?"])
    if f:
        return rng.choice(["Y", "yes", "Yes", "spayed" if rng.random() < 0.5 else "neutered"])
    return rng.choice(["N", "no", "No"])


def pet_row(p, owner_phone):
    name = rng.choice([p["name"], p["name"], p["name"].upper(), p["name"].lower(), f" {p['name']}"])
    row = [fmt_phone(owner_phone), name, rng.choice(SPECIES_SPELLINGS[p["species"]]), p["breed"],
           fmt_birth(p), fmt_weight(p["weight_lb"]), p["sex"] if rng.random() < 0.8 else p["sex"].lower(),
           fmt_fixed(p["fixed"], p["species"])]
    for k in ("rabies_exp", "distemper_exp"):
        row.append(fmt_vax(p[k]))
    row.append(fmt_vax(p["bordetella_exp"]) if p["species"] == "Dog" else rng.choice(["N/A", ""]))
    row.append("")
    return row


cl_by_id = {c["client_id"]: c for c in clients}
pet_rows = []
row_of_pet = {}
for p in pets:
    c = cl_by_id[p["client_id"]]
    phone = c["old_phone"] if (c["old_phone"] and rng.random() < 0.6) else c["phone"]
    row_of_pet[p["pet_id"]] = pet_row(p, phone)
    pet_rows.append(row_of_pet[p["pet_id"]])
# 15 pets typed twice: same values, but a different phone format and name case, and the copy
# sometimes leaves breed or weight blank (the merge fills them from the other row)
for p in rng.sample(pets, 15):
    c = cl_by_id[p["client_id"]]
    copy = list(row_of_pet[p["pet_id"]])
    copy[0] = fmt_phone(c["phone"])
    copy[1] = rng.choice([p["name"].upper(), p["name"].lower(), p["name"] + " "])
    copy[3 if rng.random() < 0.5 else 5] = ""
    pet_rows.append(copy)
    issues["P_DUP"] += 1
# pets whose owner is not in the Clients sheet
for _ in range(8):
    fake = {"name": rng.choice(DOG_NAMES), "species": "Dog", "breed": "Mixed", "birth_date": None,
            "birth_precision": None, "weight_lb": round(rng.uniform(10, 60), 1), "sex": "M",
            "fixed": True, "rabies_exp": None, "distemper_exp": None, "bordetella_exp": None}
    before = issues.copy()
    pet_rows.append(pet_row(fake, phones_pool.pop()))
    issues = before
    issues["P_NO_OWNER"] += 1
# species the business does not serve
for nm, sp in [("Kiwi", "Bird (parakeet)"), ("Thumper", "rabbit")]:
    c = rng.choice(clients)
    pet_rows.append([fmt_phone(c["phone"]), nm, sp, "", "", "", "", "", "", "", "", "asked about care"])
    issues["P_BAD_SPECIES"] += 1
rng.shuffle(pet_rows)

# ---- Bookings sheet
pet_by_id = {p["pet_id"]: p for p in pets}
STATUS_SPELLINGS = {"Completed": ["Done", "done", "Completed", "complete", "DONE"],
                    "Cancelled": ["Cancelled", "canceled", "canc", "CANCELLED"],
                    "Scheduled": ["Scheduled", "sched", "booked"]}
SEPARATORS = [", ", " & ", " and ", "/", ",", " + "]


def fmt_pets(names):
    names = [rng.choice([n, n.lower(), n.upper()]) if rng.random() < 0.2 else n for n in names]
    return rng.choice(SEPARATORS).join(names) if len(names) > 1 else names[0]


def fmt_sitter(i):
    return rng.choice([i, i, i, i.lower(), f"{i[0]}.{i[1]}.", f"{i} "])


booking_rows = []
for b in bookings:
    c = cl_by_id[b["client_id"]]
    phone = c["old_phone"] if (c["old_phone"] and rng.random() < 0.5) else c["phone"]
    total = b["unit_price"] * b["qty"]
    nights_cell = b["qty"]
    if SERVICES[b["service"]][2] == "night" and rng.random() < 0.05:
        nights_cell = ""
        issues["B_QTY_DERIVED"] += 1
    total_cell = fmt_money(total)
    if rng.random() < 0.02:
        total_cell = fmt_money(total + rng.choice([-10, 5, 10, 20, total]))    # typed over
        issues["B_TOTAL_RECALC"] += 1
    status_cell = rng.choice(STATUS_SPELLINGS[b["status"]])
    if b["status"] != "Cancelled" and rng.random() < 0.03:
        status_cell = ""
        issues["B_STATUS_INFERRED"] += 1
    if b["unit_price"] != SERVICES[b["service"]][1]:
        issues["B_PRICE_NOT_LIST"] += 1
    paid_cell = rng.choice(["Y", "yes", "Paid", "PAID "]) if b["paid_on"] else (
        rng.choice(["N", "no", ""]) if b["status"] != "Cancelled" else rng.choice(["", "n/a"]))
    row = [
        "" if rng.random() < 0.05 else b["legacy_no"],
        fmt_date(b["start"]),
        fmt_date(b["end"]) if SERVICES[b["service"]][2] == "night" else "",
        fmt_name(c["first_name"], c["last_name"]),
        fmt_phone(phone),
        fmt_pets([pet_by_id[i]["name"] for i in b["pet_ids"]]),
        rng.choice(SERVICE_SPELLINGS[b["service"]]),
        fmt_sitter(b["staff"]),
        nights_cell,
        fmt_money(b["unit_price"]),
        total_cell,
        paid_cell,
        fmt_date(b["paid_on"]) if b["paid_on"] else "",
        rng.choice(METHODS[b["method"]]) if b["method"] else "",
        status_cell,
        "",
    ]
    booking_rows.append(row)

# a few booking numbers reused by mistake
for i in rng.sample(range(len(booking_rows)), 4):
    booking_rows[i][0] = booking_rows[i - 1][0] or "B-1500"

clean_rows = list(booking_rows)


def corrupt(rule, n, fn):
    for _ in range(n):
        row = list(rng.choice(clean_rows))
        fn(row)
        booking_rows.append(row)
        issues[rule] += 1


def end_before(row):
    d = rand_date(dt.date(2025, 3, 1), dt.date(2026, 9, 1))
    row[1], row[2] = d.isoformat(), (d - dt.timedelta(days=rng.randint(2, 6))).isoformat()
    row[6], row[8] = "Boarding", 3
    row[0] = ""


def far_year(row):
    row[1] = rng.choice(["3/14/2062", "2205-06-01", "11/31/2025", "13/02/2026"])


def unknown_client(row):
    row[4] = fmt_phone(phones_pool.pop())


def unknown_pet(row):
    row[5] = rng.choice(["Sparky", "Fluffy", "Brutus", "Bandit", "the new puppy"])


def unknown_sitter(row):
    row[7] = rng.choice(["ZZ", "?", "Sam (temp)"])


def cat_walk(row):
    c = rng.choice([c for c in clients if any(p["species"] == "Cat" for p in pets_by_client[c["client_id"]])])
    cat = next(p for p in pets_by_client[c["client_id"]] if p["species"] == "Cat")
    row[4], row[5] = fmt_phone(c["phone"]), cat["name"]
    row[6] = rng.choice(["30 min walk", "Boarding"])
    row[2] = ""
    row[8] = 1


def bad_price(row):
    row[9] = rng.choice(["free?", "TBD", "see notes"])


def test_row(row):
    row[3], row[5], row[15] = "TEST", "test", "testing formulas"


corrupt("B_END_BEFORE_START", 6, end_before)
corrupt("B_BAD_DATE", 4, far_year)
corrupt("B_UNKNOWN_CLIENT", 7, unknown_client)
corrupt("B_UNKNOWN_PET", 9, unknown_pet)
corrupt("B_UNKNOWN_SITTER", 3, unknown_sitter)
corrupt("B_SPECIES_SERVICE", 3, cat_walk)
corrupt("B_BAD_PRICE", 3, bad_price)
corrupt("B_TEST", 2, test_row)
# copy-pasted rows: exact duplicates of real bookings
for row in rng.sample(clean_rows, 30):
    booking_rows.append(list(row))
    issues["B_DUP_ROW"] += 1
rng.shuffle(booking_rows)

# --------------------------------------------------------------------------- 3. write workbook
LEGACY_XLSX.parent.mkdir(parents=True, exist_ok=True)
wb = Workbook()
sheets = {
    "Clients": (["Client Name", "Phone", "Email", "Address", "City", "State", "Zip", "Date Added", "Notes"], client_rows),
    "Pets": (["Owner Phone", "Pet Name", "Type", "Breed", "Birthday", "Weight", "Sex", "Fixed?",
              "Rabies Exp", "Distemper Exp", "Bordetella Exp", "Notes"], pet_rows),
    "Bookings": (["Booking #", "Date", "End Date", "Client", "Client Phone", "Pet(s)", "Service", "Sitter",
                  "Nights/Visits", "Price", "Total", "Paid?", "Paid Date", "Method", "Status", "Notes"], booking_rows),
    "Sitters": (["Initials", "Name", "Start Date", "Active", "Last Day"],
                [[s[0], f"{s[1]} {s[2]}", fmt_date(s[3]), "N" if s[4] else "Y", fmt_date(s[4]) if s[4] else ""]
                 for s in STAFF]),
    "Price List": (["Service", "Price", "Per"],
                   [[v[0], fmt_money(v[1]), v[2]] for v in SERVICES.values()]),
}
first = True
for title, (header, rows) in sheets.items():
    ws = wb.active if first else wb.create_sheet()
    first = False
    ws.title = title
    ws.append(header)
    for cell in ws[1]:
        cell.font = Font(bold=True)
    for r in rows:
        ws.append(r)
        for cell in ws[ws.max_row]:
            if isinstance(cell.value, dt.date):
                cell.number_format = "m/d/yyyy"
wb.save(LEGACY_XLSX)

# --------------------------------------------------------------------------- 4. truth + expected issues
TRUTH_DIR.mkdir(parents=True, exist_ok=True)


def dump(name, rows, cols):
    with open(TRUTH_DIR / name, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        for r in rows:
            w.writerow(["" if r.get(k) is None else r.get(k) for k in cols])


dump("clients.csv", clients, ["client_id", "first_name", "last_name", "phone", "old_phone", "email",
                              "email_status", "street", "city", "state", "zip", "client_since"])
dump("pets.csv", [{**p, "fixed": "" if p["fixed"] is None else int(p["fixed"])} for p in pets],
     ["pet_id", "client_id", "name", "species", "breed", "birth_date", "birth_precision", "weight_lb",
      "sex", "fixed", "rabies_exp", "distemper_exp", "bordetella_exp"])
dump("bookings.csv", [{**b, "pet_ids": " ".join(map(str, b["pet_ids"]))} for b in bookings],
     ["booking_id", "legacy_no", "client_id", "service", "staff", "start", "end", "qty", "unit_price",
      "status", "pet_ids", "paid_on", "method"])

expected = {
    "source_rows": {k: len(v[1]) for k, v in sheets.items()},
    "target_rows": {"client": len(clients), "pet": len(pets), "staff": len(STAFF),
                    "service": len(SERVICES), "booking": len(bookings),
                    "booking_pet": sum(len(b["pet_ids"]) for b in bookings),
                    "payment": sum(1 for b in bookings if b["paid_on"]),
                    "client_phone": len(clients) + sum(1 for c in clients if c["old_phone"]),
                    "pet_vaccination": sum(1 for p in pets for k in ("rabies_exp", "distemper_exp", "bordetella_exp") if p[k])},
    "money": {"booked_completed": round(sum(b["unit_price"] * b["qty"] for b in bookings if b["status"] == "Completed"), 2),
              "paid": round(sum(b["unit_price"] * b["qty"] for b in bookings if b["paid_on"]), 2)},
    "issues": dict(sorted(issues.items())),
}
ISSUES_JSON.write_text(json.dumps(expected, indent=2) + "\n")
print(json.dumps(expected, indent=2))
