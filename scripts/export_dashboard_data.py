"""Export the reporting views from SQL Server to docs/data/dashboard.json.

The web dashboard (docs/) reads only this file, so it can be hosted as a static
site. Requires sqlcmd on PATH and the database built by sql/00-06.

    python scripts/export_dashboard_data.py                 # server .\\SQLEXPRESS
    python scripts/export_dashboard_data.py MYSERVER\\SQL01  # another server
"""
import json
import subprocess
import sys
from datetime import date
from pathlib import Path

SERVER = sys.argv[1] if len(sys.argv) > 1 else r".\SQLEXPRESS"
DB = "ColdChainDW"
AS_OF = "2026-03-31"
OUT = Path(__file__).resolve().parents[1] / "docs" / "data" / "dashboard.json"

QUERIES = {
    "warehouses": """SELECT warehouse_code, city, region, total_capacity_pallets FROM dw.dim_warehouse ORDER BY warehouse_code""",
    "utilisation": """SELECT CONVERT(char(7), month_start, 120), fiscal_year, warehouse_code, region, zone_code,
                             capacity_pallets, pallet_days, DAY(EOMONTH(month_start)), days_at_95pct_or_more
                      FROM rpt.vw_utilisation_monthly""",
    "throughput": """SELECT CONVERT(char(7), month_start, 120), warehouse_code, movement_type, movements, pallets,
                            ISNULL(avg_turnaround_min, 0)
                     FROM rpt.vw_throughput_monthly""",
    "revenue": """SELECT CONVERT(char(7), month_start, 120), warehouse_code, segment, storage_revenue, handling_revenue
                  FROM rpt.vw_revenue_monthly""",
    "ar": f"""SELECT invoice_no, customer_name, segment, warehouse_code, outstanding, days_past_due, ageing_bucket
              FROM rpt.fn_ar_open_items('{AS_OF}')""",
    "exceptions": """SELECT CONVERT(char(7), month_start, 120), rule_code, rule_name, severity, warehouse_code, exceptions
                     FROM dq.vw_exception_summary""",
    "exception_items": """SELECT TOP (300) rule_code, severity, movement_id, warehouse_code, CONVERT(char(10), event_date, 120), detail
                          FROM dq.vw_movement_exceptions
                          WHERE severity = 'High' ORDER BY event_date DESC, movement_id""",
}
NUMERIC = {"warehouses": {3}, "utilisation": {5, 6, 7, 8}, "throughput": {3, 4, 5}, "revenue": {3, 4},
           "ar": {4, 5}, "exceptions": {5}, "exception_items": set()}


def run(sql):
    cmd = ["sqlcmd", "-S", SERVER, "-E", "-C", "-b", "-d", DB, "-W", "-h", "-1", "-s", "\t",
           "-Q", "SET NOCOUNT ON; " + " ".join(sql.split())]
    out = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", check=True).stdout
    return [line.split("\t") for line in out.splitlines() if line.strip()]


def num(v):
    f = float(v)
    return int(f) if f.is_integer() else round(f, 2)


def main():
    data = {"as_of": AS_OF, "generated": date.today().isoformat(),
            "note": "Synthetic data for a fictional cold-chain operator. Not real figures."}
    for name, sql in QUERIES.items():
        rows = run(sql)
        data[name] = [[num(v) if i in NUMERIC[name] else v for i, v in enumerate(r)] for r in rows]
        print(f"{name:16s} {len(rows):>5d} rows")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
    print(f"wrote {OUT.relative_to(OUT.parents[2])} ({OUT.stat().st_size / 1024:.0f} KB)")


if __name__ == "__main__":
    main()
