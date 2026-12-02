/* 05 - Operational and billing control checks.
   Each rule returns one row per exception so the list can be worked and closed.
   Rules are deliberately simple and explainable; thresholds sit in the SQL. */
SET NOCOUNT ON;
GO

CREATE OR ALTER VIEW dq.vw_movement_exceptions AS
WITH m AS (
    SELECT f.movement_id, f.movement_type, w.warehouse_code, w.region, f.vehicle_no, f.created_at,
           f.gate_in_at, f.dock_in_at, f.dock_out_at, f.posted_at, f.gate_out_at,
           CASE WHEN f.gate_out_at > f.gate_in_at THEN DATEDIFF(minute, f.gate_in_at, f.gate_out_at) END AS turnaround_min,
           CASE f.movement_type WHEN 'IN' THEN N'goods receipt' ELSE N'dispatch order' END AS posting_doc
    FROM dw.fact_movement f
    JOIN dw.dim_warehouse w ON w.warehouse_key = f.warehouse_key
),
vehicle_seq AS (           -- previous visit of the same vehicle, any warehouse
    SELECT m.*,
           LAG(warehouse_code) OVER (PARTITION BY vehicle_no ORDER BY gate_in_at, movement_id) AS prev_warehouse,
           LAG(gate_out_at)    OVER (PARTITION BY vehicle_no ORDER BY gate_in_at, movement_id) AS prev_gate_out,
           LAG(movement_id)    OVER (PARTITION BY vehicle_no ORDER BY gate_in_at, movement_id) AS prev_movement
    FROM m
    WHERE gate_in_at IS NOT NULL
),
dwell AS (                 -- 99th percentile turnaround per warehouse
    SELECT m.*, PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY turnaround_min) OVER (PARTITION BY warehouse_code) AS p99_min
    FROM m
    WHERE turnaround_min IS NOT NULL
)
SELECT 'DOCK_IN_MISSING' AS rule_code, N'Vehicle left without a dock-in record' AS rule_name, N'High' AS severity,
       movement_id, warehouse_code, region, CAST(created_at AS date) AS event_date,
       CONCAT(N'Gate-out ', FORMAT(gate_out_at, 'dd-MMM HH:mm'), N' with no dock-in') AS detail
FROM m WHERE dock_in_at IS NULL AND gate_out_at IS NOT NULL
UNION ALL
SELECT 'DOCK_OUT_MISSING', N'Vehicle left without a dock-out record', N'High',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(N'Dock-in ', FORMAT(dock_in_at, 'dd-MMM HH:mm'), N', gate-out with no dock-out')
FROM m WHERE dock_out_at IS NULL AND dock_in_at IS NOT NULL AND gate_out_at IS NOT NULL
UNION ALL
SELECT 'GATE_OUT_BEFORE_DOCK_OUT', N'Gate-out recorded before dock-out', N'High',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(N'Gate-out ', DATEDIFF(minute, gate_out_at, dock_out_at), N' min before dock-out')
FROM m WHERE gate_out_at < dock_out_at
UNION ALL
SELECT 'POSTED_AFTER_GATE_OUT', N'Document posted after the vehicle left', N'Medium',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(UPPER(LEFT(posting_doc, 1)), SUBSTRING(posting_doc, 2, 50), N' posted ',
              DATEDIFF(minute, gate_out_at, posted_at) / 60, N' h after gate-out')
FROM m WHERE posted_at > gate_out_at
UNION ALL
SELECT 'NOT_POSTED', N'Vehicle left with no document posted', N'High',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(N'No ', posting_doc, N' against ', movement_type, N' movement')
FROM m WHERE posted_at IS NULL AND gate_out_at IS NOT NULL
UNION ALL
SELECT 'GATE_IN_BACKDATED', N'Gate entry dated well before the record was created', N'Medium',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(N'Gate-in ', DATEDIFF(hour, gate_in_at, created_at), N' h before record creation')
FROM m WHERE gate_in_at < DATEADD(hour, -24, created_at)
UNION ALL
SELECT 'VEHICLE_OVERLAP', N'Same vehicle inside two warehouses at once', N'High',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(vehicle_no, N' still inside ', prev_warehouse, N' (', prev_movement, N')')
FROM vehicle_seq WHERE prev_warehouse <> warehouse_code AND prev_gate_out > gate_in_at
UNION ALL
SELECT 'LONG_TURNAROUND', N'Turnaround above the warehouse 99th percentile', N'Low',
       movement_id, warehouse_code, region, CAST(created_at AS date),
       CONCAT(turnaround_min / 60, N' h ', turnaround_min % 60, N' min (P99 ', CAST(p99_min / 60 AS int), N' h)')
FROM dwell WHERE turnaround_min > p99_min;
GO

CREATE OR ALTER VIEW dq.vw_billing_exceptions AS
WITH pay AS (
    SELECT p.payment_id, p.invoice_key, p.payment_date_key, p.amount,
           ROW_NUMBER() OVER (PARTITION BY p.invoice_key, p.payment_date_key, p.amount ORDER BY p.payment_id) AS rn
    FROM dw.fact_payment p
),
net AS (                   -- payments after removing exact duplicates
    SELECT invoice_key, SUM(amount) AS paid FROM pay WHERE rn = 1 GROUP BY invoice_key
)
SELECT 'DUPLICATE_PAYMENT' AS rule_code, N'Same amount received twice on the same day' AS rule_name, N'High' AS severity,
       i.invoice_no, w.warehouse_code, w.region, d.full_date AS event_date,
       CONCAT(pay.payment_id, N' duplicates an earlier receipt of ', FORMAT(pay.amount, 'N2')) AS detail
FROM pay
JOIN dw.fact_invoice i  ON i.invoice_key = pay.invoice_key
JOIN dw.dim_warehouse w ON w.warehouse_key = i.warehouse_key
JOIN dw.dim_date d      ON d.date_key = pay.payment_date_key
WHERE pay.rn > 1
UNION ALL
SELECT 'OVERPAID', N'Receipts exceed the invoice amount', N'Medium',
       i.invoice_no, w.warehouse_code, w.region, d.full_date,
       CONCAT(N'Received ', FORMAT(net.paid, 'N2'), N' against ', FORMAT(i.invoice_amount, 'N2'))
FROM net
JOIN dw.fact_invoice i  ON i.invoice_key = net.invoice_key
JOIN dw.dim_warehouse w ON w.warehouse_key = i.warehouse_key
JOIN dw.dim_date d      ON d.date_key = i.invoice_date_key
WHERE net.paid > i.invoice_amount + 1.00;
GO

/* One list for the dashboard: rule counts by month. */
CREATE OR ALTER VIEW dq.vw_exception_summary AS
SELECT DATEFROMPARTS(YEAR(event_date), MONTH(event_date), 1) AS month_start, rule_code, rule_name, severity,
       warehouse_code, region, COUNT(*) AS exceptions
FROM dq.vw_movement_exceptions
GROUP BY DATEFROMPARTS(YEAR(event_date), MONTH(event_date), 1), rule_code, rule_name, severity, warehouse_code, region
UNION ALL
SELECT DATEFROMPARTS(YEAR(event_date), MONTH(event_date), 1), rule_code, rule_name, severity,
       warehouse_code, region, COUNT(*)
FROM dq.vw_billing_exceptions
GROUP BY DATEFROMPARTS(YEAR(event_date), MONTH(event_date), 1), rule_code, rule_name, severity, warehouse_code, region;
GO
