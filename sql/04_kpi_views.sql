/* 04 - Reporting layer: KPI views and functions (what the dashboard and Power BI read). */
SET NOCOUNT ON;
GO

/* Space utilisation by month, warehouse and temperature zone.
   Utilisation = average daily occupied pallets / zone capacity. */
CREATE OR ALTER VIEW rpt.vw_utilisation_monthly AS
WITH daily AS (
    SELECT f.date_key, f.warehouse_key, f.zone_key, SUM(f.occupied_pallets) AS occupied
    FROM dw.fact_occupancy_daily f
    GROUP BY f.date_key, f.warehouse_key, f.zone_key
)
SELECT d.month_start, d.fiscal_year, w.warehouse_code, w.city, w.region, z.zone_code,
       cap.capacity_pallets,
       CAST(AVG(CAST(daily.occupied AS decimal(12,2))) AS decimal(12,1))                         AS avg_occupied_pallets,
       MAX(daily.occupied)                                                                      AS peak_occupied_pallets,
       CAST(AVG(CAST(daily.occupied AS decimal(12,4))) / cap.capacity_pallets AS decimal(6,4))  AS avg_utilisation,
       SUM(CASE WHEN daily.occupied >= 0.95 * cap.capacity_pallets THEN 1 ELSE 0 END)          AS days_at_95pct_or_more,
       SUM(daily.occupied)                                                                      AS pallet_days
FROM daily
JOIN dw.dim_date d       ON d.date_key = daily.date_key
JOIN dw.dim_warehouse w  ON w.warehouse_key = daily.warehouse_key
JOIN dw.dim_zone z       ON z.zone_key = daily.zone_key
JOIN dw.warehouse_zone_capacity cap ON cap.warehouse_key = daily.warehouse_key AND cap.zone_key = daily.zone_key
GROUP BY d.month_start, d.fiscal_year, w.warehouse_code, w.city, w.region, z.zone_code, cap.capacity_pallets;
GO

/* Throughput and vehicle turnaround (gate-in to gate-out) by month and warehouse. */
CREATE OR ALTER VIEW rpt.vw_throughput_monthly AS
SELECT d.month_start, d.fiscal_year, w.warehouse_code, w.region, m.movement_type,
       COUNT(*)                                                                    AS movements,
       SUM(m.pallets)                                                              AS pallets,
       CAST(AVG(CASE WHEN m.gate_out_at > m.gate_in_at
                     THEN DATEDIFF(minute, m.gate_in_at, m.gate_out_at) * 1.0 END) AS decimal(8,1)) AS avg_turnaround_min
FROM dw.fact_movement m
JOIN dw.dim_date d      ON d.date_key = m.created_date_key
JOIN dw.dim_warehouse w ON w.warehouse_key = m.warehouse_key
GROUP BY d.month_start, d.fiscal_year, w.warehouse_code, w.region, m.movement_type;
GO

/* Billed revenue by service month, warehouse and customer segment. */
CREATE OR ALTER VIEW rpt.vw_revenue_monthly AS
SELECT sm.full_date AS month_start, sm.fiscal_year, w.warehouse_code, w.region, c.segment,
       SUM(i.storage_amount)  AS storage_revenue,
       SUM(i.handling_amount) AS handling_revenue,
       SUM(i.invoice_amount)  AS total_revenue,
       COUNT(*)               AS invoices
FROM dw.fact_invoice i
JOIN dw.dim_date sm     ON sm.date_key = i.service_month_key
JOIN dw.dim_warehouse w ON w.warehouse_key = i.warehouse_key
JOIN dw.dim_customer c  ON c.customer_key = i.customer_key
GROUP BY sm.full_date, sm.fiscal_year, w.warehouse_code, w.region, c.segment;
GO

/* Open receivables at any as-of date, with ageing buckets on days past due. */
CREATE OR ALTER FUNCTION rpt.fn_ar_open_items (@as_of date)
RETURNS TABLE
AS RETURN
WITH paid AS (
    SELECT p.invoice_key, SUM(p.amount) AS paid
    FROM dw.fact_payment p
    JOIN dw.dim_date pd ON pd.date_key = p.payment_date_key
    WHERE pd.full_date <= @as_of
    GROUP BY p.invoice_key
)
SELECT i.invoice_no, c.customer_code, c.customer_name, c.segment, w.warehouse_code, w.region,
       idt.full_date AS invoice_date, ddt.full_date AS due_date, i.invoice_amount,
       CAST(i.invoice_amount - ISNULL(paid.paid, 0) AS decimal(14,2)) AS outstanding,
       DATEDIFF(day, ddt.full_date, @as_of) AS days_past_due,
       CASE WHEN DATEDIFF(day, ddt.full_date, @as_of) <= 0  THEN N'Not yet due'
            WHEN DATEDIFF(day, ddt.full_date, @as_of) <= 30 THEN N'1-30 days'
            WHEN DATEDIFF(day, ddt.full_date, @as_of) <= 60 THEN N'31-60 days'
            WHEN DATEDIFF(day, ddt.full_date, @as_of) <= 90 THEN N'61-90 days'
            ELSE N'Over 90 days' END AS ageing_bucket
FROM dw.fact_invoice i
JOIN dw.dim_date idt    ON idt.date_key = i.invoice_date_key
JOIN dw.dim_date ddt    ON ddt.date_key = i.due_date_key
JOIN dw.dim_customer c  ON c.customer_key = i.customer_key
JOIN dw.dim_warehouse w ON w.warehouse_key = i.warehouse_key
LEFT JOIN paid          ON paid.invoice_key = i.invoice_key
WHERE idt.full_date <= @as_of
  AND i.invoice_amount - ISNULL(paid.paid, 0) > 1.00;    -- ignore rounding residue; overpayments are a control check
GO

/* Days sales outstanding (count-back on the last 90 days of billing). */
CREATE OR ALTER FUNCTION rpt.fn_dso (@as_of date)
RETURNS TABLE
AS RETURN
SELECT CAST(ar.outstanding / NULLIF(rev.billed, 0) * 90 AS decimal(8,1)) AS dso_days,
       ar.outstanding AS open_receivables, rev.billed AS billed_last_90_days
FROM (SELECT SUM(outstanding) AS outstanding FROM rpt.fn_ar_open_items(@as_of)) ar
CROSS JOIN (
    SELECT SUM(i.invoice_amount) AS billed
    FROM dw.fact_invoice i
    JOIN dw.dim_date d ON d.date_key = i.invoice_date_key
    WHERE d.full_date > DATEADD(day, -90, @as_of) AND d.full_date <= @as_of
) rev;
GO
