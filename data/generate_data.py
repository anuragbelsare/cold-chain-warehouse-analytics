"""Synthetic data generator for a fictional cold-chain warehousing operator.

Everything here is invented: warehouse codes, customers, vehicles, volumes and
rates. No real company's data, names or prices are used.

Output: CSV files in data/raw/ (re-running with the same seed gives the same files).
Python standard library only.

    python data/generate_data.py
"""
import csv
import random
from datetime import date, datetime, timedelta
from pathlib import Path

SEED = 42
START, END = date(2024, 4, 1), date(2026, 3, 31)   # two Indian fiscal years
AS_OF = END
OUT = Path(__file__).resolve().parent / "raw"

# Illustrative rates in INR (invented, not any operator's tariff)
STORAGE_RATE = {"FRZ": 55.0, "CHL": 45.0, "AMB": 25.0}   # per pallet per day
HANDLING_RATE = 120.0                                    # per pallet moved (in or out)

ZONES = {"FRZ": "Frozen (-18 C)", "CHL": "Chilled (2-8 C)", "AMB": "Ambient"}
SEGMENTS = ["Frozen Foods", "Dairy", "Ice Cream", "Pharma", "Seafood", "QSR", "Confectionery", "Fresh Produce"]
# Seasonal demand index by calendar month (summer peak for frozen and ice cream)
SEASON = {1: .86, 2: .90, 3: 1.00, 4: 1.10, 5: 1.15, 6: 1.08, 7: .98, 8: .95, 9: .94, 10: .97, 11: .93, 12: .88}

WAREHOUSES = [
    # code, city, region, capacity by zone (pallets)
    ("WH-MUM-01", "Mumbai", "West", {"FRZ": 2600, "CHL": 1400, "AMB": 600}),
    ("WH-PUN-01", "Pune", "West", {"FRZ": 1500, "CHL": 900, "AMB": 400}),
    ("WH-AMD-01", "Ahmedabad", "West", {"FRZ": 1200, "CHL": 800, "AMB": 500}),
    ("WH-DEL-01", "Delhi NCR", "North", {"FRZ": 2800, "CHL": 1600, "AMB": 700}),
    ("WH-LKO-01", "Lucknow", "North", {"FRZ": 900, "CHL": 600, "AMB": 300}),
    ("WH-BLR-01", "Bengaluru", "South", {"FRZ": 2200, "CHL": 1300, "AMB": 500}),
    ("WH-CHE-01", "Chennai", "South", {"FRZ": 1800, "CHL": 1000, "AMB": 400}),
    ("WH-HYD-01", "Hyderabad", "South", {"FRZ": 1600, "CHL": 1000, "AMB": 400}),
    ("WH-KOL-01", "Kolkata", "East", {"FRZ": 1400, "CHL": 800, "AMB": 400}),
    ("WH-BBI-01", "Bhubaneswar", "East", {"FRZ": 700, "CHL": 500, "AMB": 300}),
]


def dt(d, hours):
    return datetime(d.year, d.month, d.day) + timedelta(hours=hours)


def fmt(x):
    return "" if x is None else x.strftime("%Y-%m-%d %H:%M:%S")


def daterange(a, b):
    for i in range((b - a).days + 1):
        yield a + timedelta(days=i)


def write(name, header, rows):
    OUT.mkdir(parents=True, exist_ok=True)
    with open(OUT / name, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    print(f"{name:28s} {len(rows):>7,d} rows")


def main():
    rnd = random.Random(SEED)

    # ---- dimensions ------------------------------------------------------
    wh_rows, cap_rows = [], []
    for code, city, region, cap in WAREHOUSES:
        wh_rows.append([code, f"{city} Cold Store", city, region, sum(cap.values())])
        for z, c in cap.items():
            cap_rows.append([code, z, ZONES[z], c])

    customers = []
    for i in range(1, 49):
        seg = SEGMENTS[(i - 1) % len(SEGMENTS)]
        credit = rnd.choice([30, 30, 45, 45, 60])
        payer = rnd.choices(["prompt", "normal", "slow", "very_slow"], [3, 5, 3, 1])[0]
        zone_mix = {"Pharma": {"CHL": .8, "AMB": .2}, "Fresh Produce": {"CHL": .7, "AMB": .3},
                    "Dairy": {"CHL": .6, "FRZ": .4}, "Confectionery": {"AMB": .5, "CHL": .5}}.get(seg, {"FRZ": .85, "CHL": .15})
        customers.append({"code": f"C{i:03d}", "name": f"Customer {i:03d}", "segment": seg,
                          "credit": credit, "payer": payer, "mix": zone_mix})
    cust_rows = [[c["code"], c["name"], c["segment"], c["credit"]] for c in customers]

    # Assign 4-7 customers to each warehouse, each taking a share of zone capacity
    contracts = []   # (wh, cust, zone, share_of_zone_capacity)
    for code, _, _, cap in WAREHOUSES:
        for c in rnd.sample(customers, rnd.randint(4, 7)):
            for z, w in c["mix"].items():
                contracts.append((code, c["code"], z, w * rnd.uniform(.10, .28)))

    # ---- daily occupancy (date x warehouse x customer x zone) ------------
    occ_rows = []
    pallet_days = {}   # (wh, cust, yyyymm, zone) -> pallet-days
    base_level = {k: rnd.uniform(.62, .80) for k in {(w, z) for w, _, z, _ in contracts}}
    caps = {(code, z): c for code, _, _, cap in WAREHOUSES for z, c in cap.items()}
    noise = {}
    for d in daterange(START, END):
        growth = 1 + 0.06 * ((d - START).days / 365)        # ~6% volume growth a year
        for wh, cu, z, share in contracts:
            key = (wh, cu, z)
            noise[key] = 0.85 * noise.get(key, 0) + rnd.gauss(0, .025)   # autocorrelated noise
            level = base_level[(wh, z)] * SEASON[d.month] * growth + noise[key]
            occ = max(0, round(caps[(wh, z)] * share * level / 0.30))
            occ_rows.append([d.isoformat(), wh, cu, z, occ])
            pk = (wh, cu, d.strftime("%Y%m"), z)
            pallet_days[pk] = pallet_days.get(pk, 0) + occ
    # Clip so a zone never exceeds 100% (a full store turns business away)
    tot = {}
    for r in occ_rows:
        tot[(r[0], r[1], r[3])] = tot.get((r[0], r[1], r[3]), 0) + r[4]
    for r in occ_rows:
        t, c = tot[(r[0], r[1], r[3])], caps[(r[1], r[3])]
        if t > c:
            r[4] = int(r[4] * c / t)

    # ---- movements with gate / dock / posting timestamps -----------------
    vehicles = {code: [f"VH-{i:04d}" for i in range(n * 40 + 1, n * 40 + 41)] for n, (code, *_) in enumerate(WAREHOUSES)}
    wh_customers = {}
    for wh, cu, _, _ in contracts:
        wh_customers.setdefault(wh, set()).add(cu)
    mv_rows, mv_id = [], 0
    handled = {}   # (wh, cust, yyyymm) -> pallets handled
    for d in daterange(START, END):
        for code, _, _, cap in WAREHOUSES:
            n_moves = max(1, round(rnd.gauss(sum(cap.values()) / 1100 * SEASON[d.month], 1.2)))
            for _ in range(n_moves):
                mv_id += 1
                mtype = "IN" if rnd.random() < .5 else "OUT"
                cu = rnd.choice(sorted(wh_customers[code]))
                pallets = max(1, int(rnd.triangular(4, 34, 18)))
                created = dt(d, rnd.uniform(5, 20))
                gate_in = created + timedelta(minutes=rnd.uniform(10, 180))
                dock_in = gate_in + timedelta(minutes=rnd.expovariate(1 / 45))
                dock_out = dock_in + timedelta(minutes=pallets * rnd.uniform(2.5, 5.5))
                posted = dock_out + timedelta(minutes=rnd.uniform(5, 50))           # GRN (IN) / dispatch order (OUT)
                gate_out = posted + timedelta(minutes=rnd.uniform(10, 40))
                if rnd.random() < .02:                                               # long-tail dwell
                    gate_out += timedelta(hours=rnd.uniform(6, 20))
                rec = {"created": created, "gate_in": gate_in, "dock_in": dock_in, "dock_out": dock_out,
                       "posted": posted, "gate_out": gate_out}
                # Injected control exceptions (~3% of movements)
                u = rnd.random()
                if u < .006:
                    rec["dock_in"] = None                                            # missing dock-in
                elif u < .010:
                    rec["dock_out"] = None                                           # missing dock-out
                elif u < .013:
                    rec["gate_out"] = rec["dock_out"] - timedelta(minutes=rnd.uniform(5, 40))  # gate-out before dock-out
                elif u < .021:
                    rec["posted"] = rec["gate_out"] + timedelta(hours=rnd.uniform(1, 30))      # posted after gate-out
                elif u < .024:
                    rec["posted"] = None                                             # never posted
                elif u < .027:
                    rec["gate_in"] = rec["created"] - timedelta(hours=rnd.uniform(26, 96))     # backdated gate entry
                veh = rnd.choice(vehicles[code])
                mv_rows.append([f"MV{mv_id:07d}", mtype, code, cu, veh, pallets, fmt(rec["created"]),
                                fmt(rec["gate_in"]), fmt(rec["dock_in"]), fmt(rec["dock_out"]),
                                fmt(rec["posted"]), fmt(rec["gate_out"])])
                hk = (code, cu, d.strftime("%Y%m"))
                handled[hk] = handled.get(hk, 0) + pallets

    # Vehicle seen at two warehouses at overlapping times (~40 injected cases)
    codes = [w[0] for w in WAREHOUSES]
    for row in rnd.sample(mv_rows, 40):
        other = rnd.choice([c for c in codes if c != row[2]])
        mv_id += 1
        gi = datetime.fromisoformat(row[7]) + timedelta(minutes=rnd.uniform(5, 30))
        mv_rows.append([f"MV{mv_id:07d}", "IN", other, rnd.choice(sorted(wh_customers[other])), row[4], 10,
                        fmt(gi - timedelta(minutes=20)), fmt(gi), fmt(gi + timedelta(minutes=30)),
                        fmt(gi + timedelta(minutes=80)), fmt(gi + timedelta(minutes=95)), fmt(gi + timedelta(minutes=120))])

    # A few dirty rows that the load step must reject (data-quality demo)
    dirty = [
        ["MV9900001", "IN", "WH-XXX-99", "C001", "VH-0001", 12, "2025-06-01 08:00:00", "2025-06-01 08:30:00", "", "", "", ""],
        ["MV9900002", "OUT", "WH-PUN-01", "C999", "VH-0045", 8, "2025-07-11 09:00:00", "2025-07-11 09:20:00", "", "", "", ""],
        ["MV9900003", "IN", "WH-DEL-01", "C010", "VH-0130", -5, "2025-08-02 10:00:00", "2025-08-02 10:15:00", "", "", "", ""],
        ["MV9900004", "IN", "WH-BLR-01", "C020", "VH-0210", 14, "2025-13-45 10:00:00", "2025-09-02 10:15:00", "", "", "", ""],
        ["MV9900005", "XFER", "WH-CHE-01", "C021", "VH-0250", 6, "2025-10-05 07:00:00", "2025-10-05 07:30:00", "", "", "", ""],
    ]
    mv_rows.extend(dirty)

    # ---- monthly invoices and payments -----------------------------------
    inv_rows, pay_rows, inv_no, pay_no = [], [], 0, 0
    cust_by_code = {c["code"]: c for c in customers}
    months = sorted({k[2] for k in pallet_days})
    for m in months:
        y, mo = int(m[:4]), int(m[4:])
        inv_date = date(y + (mo == 12), mo % 12 + 1, 1) - timedelta(days=1)   # month-end billing
        if inv_date > AS_OF:
            continue
        for wh in codes:
            for cu in sorted(wh_customers.get(wh, [])):
                storage = sum(pallet_days.get((wh, cu, m, z), 0) * STORAGE_RATE[z] for z in ZONES)
                handling = handled.get((wh, cu, m), 0) * HANDLING_RATE
                if storage + handling == 0:
                    continue
                inv_no += 1
                c = cust_by_code[cu]
                total = round(storage + handling, 2)
                due = inv_date + timedelta(days=c["credit"])
                inv_rows.append([f"INV{inv_no:06d}", cu, wh, inv_date.isoformat(), m, round(storage, 2),
                                 round(handling, 2), total, due.isoformat()])
                delay = {"prompt": rnd.randint(-10, 3), "normal": rnd.randint(-3, 12),
                         "slow": rnd.randint(10, 45), "very_slow": rnd.randint(35, 120)}[c["payer"]]
                pay_date = due + timedelta(days=delay)
                if pay_date > AS_OF:
                    continue                                                        # still open at the as-of date
                amount = total
                if rnd.random() < .04:                                              # short payment
                    amount = round(total * rnd.uniform(.5, .9), 2)
                pay_no += 1
                pay_rows.append([f"PAY{pay_no:06d}", f"INV{inv_no:06d}", pay_date.isoformat(), amount])
    # Billing-control exceptions: duplicate payments and overpayments
    for p in rnd.sample(pay_rows, 6):
        pay_no += 1
        pay_rows.append([f"PAY{pay_no:06d}", p[1], p[2], p[3]])                     # duplicate
    for p in rnd.sample(pay_rows[:-6], 4):
        p[3] = round(p[3] * 1.18, 2)                                                # overpayment

    # ---- write -----------------------------------------------------------
    write("warehouses.csv", ["warehouse_code", "warehouse_name", "city", "region", "total_capacity_pallets"], wh_rows)
    write("warehouse_zones.csv", ["warehouse_code", "zone_code", "zone_name", "capacity_pallets"], cap_rows)
    write("customers.csv", ["customer_code", "customer_name", "segment", "credit_days"], cust_rows)
    write("daily_occupancy.csv", ["occupancy_date", "warehouse_code", "customer_code", "zone_code", "occupied_pallets"], occ_rows)
    write("movements.csv", ["movement_id", "movement_type", "warehouse_code", "customer_code", "vehicle_no", "pallets",
                            "created_at", "gate_in_at", "dock_in_at", "dock_out_at", "posted_at", "gate_out_at"], mv_rows)
    write("invoices.csv", ["invoice_no", "customer_code", "warehouse_code", "invoice_date", "service_month",
                           "storage_amount", "handling_amount", "invoice_amount", "due_date"], inv_rows)
    write("payments.csv", ["payment_id", "invoice_no", "payment_date", "amount"], pay_rows)


if __name__ == "__main__":
    main()
