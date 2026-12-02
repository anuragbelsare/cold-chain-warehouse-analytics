# Power BI layer

The same SQL Server views feed a Power BI model. This folder holds the model design, the DAX
measures and the row-level security role, so the report can be rebuilt in Power BI Desktop
against `ColdChainDW`. (The `.pbix` is not committed; the web dashboard in `docs/` shows the
same KPIs without needing Power BI.)

## Model (star schema)

```mermaid
erDiagram
    dim_date ||--o{ fact_occupancy_daily : date_key
    dim_date ||--o{ fact_movement : created_date_key
    dim_date ||--o{ fact_invoice : service_month_key
    dim_warehouse ||--o{ fact_occupancy_daily : warehouse_key
    dim_warehouse ||--o{ fact_movement : warehouse_key
    dim_warehouse ||--o{ fact_invoice : warehouse_key
    dim_warehouse ||--o{ warehouse_zone_capacity : warehouse_key
    dim_zone ||--o{ fact_occupancy_daily : zone_key
    dim_zone ||--o{ warehouse_zone_capacity : zone_key
    dim_customer ||--o{ fact_occupancy_daily : customer_key
    dim_customer ||--o{ fact_movement : customer_key
    dim_customer ||--o{ fact_invoice : customer_key
    dim_warehouse ||--o{ ar_open_items : warehouse_code
    dim_warehouse ||--o{ exceptions : warehouse_code
```

| Table | Source | Notes |
|---|---|---|
| `dim_date` | `dw.dim_date` | Marked as the date table on `full_date`; Indian fiscal year (Apr–Mar) columns |
| `dim_warehouse`, `dim_zone`, `dim_customer` | `dw.*` | Single-direction filters from dimensions to facts |
| `fact_occupancy_daily` | `dw.fact_occupancy_daily` | Grain: day × warehouse × customer × zone |
| `warehouse_zone_capacity` | `dw.warehouse_zone_capacity` | Capacity per warehouse and zone |
| `fact_movement` | `dw.fact_movement` | One row per vehicle movement |
| `fact_invoice` | `dw.fact_invoice` | Related to `dim_date` on the service month |
| `ar_open_items` | `rpt.fn_ar_open_items(@as_of)` | Receivables snapshot at the as-of date (Power Query parameter) |
| `exceptions` | `dq.vw_movement_exceptions` + `dq.vw_billing_exceptions` | Control-check results, appended in Power Query |
| `user_region_access` | `dw.user_region_access` | Drives dynamic RLS; no relationships |

## Measures (DAX)

```dax
Occupied Pallet Days = SUM ( fact_occupancy_daily[occupied_pallets] )

Capacity Pallet Days =
VAR DaysWithData = DISTINCTCOUNT ( fact_occupancy_daily[date_key] )
RETURN DaysWithData * SUM ( warehouse_zone_capacity[capacity_pallets] )

Space Utilisation % = DIVIDE ( [Occupied Pallet Days], [Capacity Pallet Days] )

Movements = COUNTROWS ( fact_movement )

Pallets Handled = SUM ( fact_movement[pallets] )

Avg Turnaround (min) =
AVERAGEX (
    FILTER ( fact_movement, fact_movement[gate_out_at] > fact_movement[gate_in_at] ),
    DATEDIFF ( fact_movement[gate_in_at], fact_movement[gate_out_at], MINUTE )
)

Billed Revenue = SUM ( fact_invoice[invoice_amount] )

Billed Revenue FYTD = TOTALYTD ( [Billed Revenue], dim_date[full_date], "3/31" )

Billed Revenue PY = CALCULATE ( [Billed Revenue], SAMEPERIODLASTYEAR ( dim_date[full_date] ) )

Revenue YoY % = DIVIDE ( [Billed Revenue] - [Billed Revenue PY], [Billed Revenue PY] )

Storage Revenue per Pallet-Day =
DIVIDE ( SUM ( fact_invoice[storage_amount] ), [Occupied Pallet Days] )

Open Receivables = SUM ( ar_open_items[outstanding] )

Receivables Over 90 Days % =
DIVIDE (
    CALCULATE ( [Open Receivables], ar_open_items[ageing_bucket] = "Over 90 days" ),
    [Open Receivables]
)

High-Severity Exceptions =
CALCULATE ( COUNTROWS ( exceptions ), exceptions[severity] = "High" )

Exceptions per 1,000 Movements = DIVIDE ( [High-Severity Exceptions], [Movements] ) * 1000
```

## Row-level security (dynamic)

Role **Regional manager**, table filter on `dim_warehouse`:

```dax
[region]
    IN CALCULATETABLE (
        VALUES ( user_region_access[region] ),
        user_region_access[user_name] = USERPRINCIPALNAME ()
    )
```

Each signed-in user sees only the regions mapped to them in `user_region_access` (one user can
hold several regions). Test it with **Modeling → View as → Other user**. The SQL Server
equivalent, enforced in the database itself, is `sql/06_row_level_security.sql`.

## Refresh

In Power BI Service: publish to a workspace, bind the dataset to an on-premises data gateway
for the SQL Server source, and schedule refresh. `fact_occupancy_daily` and `fact_movement`
are candidates for incremental refresh on their date columns (`RangeStart` / `RangeEnd`).
