/* 03 - Staging -> star schema.
   dw.usp_load_warehouse validates staged rows, logs rejects to dq.load_rejects,
   upserts dimensions (MERGE, type 1) and reloads the facts. Re-runnable. */
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE dw.usp_build_dim_date @from date, @to date
AS
BEGIN
    SET NOCOUNT ON;
    WITH n AS (
        SELECT TOP (DATEDIFF(day, @from, @to) + 1)
               ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS i
        FROM sys.all_objects a CROSS JOIN sys.all_objects b
    ), d AS (
        SELECT DATEADD(day, i, @from) AS dt FROM n
    )
    MERGE dw.dim_date AS t
    USING (
        SELECT CONVERT(int, CONVERT(char(8), dt, 112))                              AS date_key,
               dt                                                                AS full_date,
               DATENAME(weekday, dt)                                             AS day_name,
               DATEFROMPARTS(YEAR(dt), MONTH(dt), 1)                             AS month_start,
               FORMAT(dt, 'MMM-yy')                                              AS month_label,
               YEAR(dt)                                                          AS calendar_year,
               CONCAT('FY', fy, '-', RIGHT(fy + 1, 2))                           AS fiscal_year,
               CONCAT('Q', (fm - 1) / 3 + 1)                                     AS fiscal_quarter,
               fm                                                                AS fiscal_month_no
        FROM d
        CROSS APPLY (SELECT CASE WHEN MONTH(dt) >= 4 THEN YEAR(dt) ELSE YEAR(dt) - 1 END AS fy,
                            (MONTH(dt) + 8) % 12 + 1 AS fm) x
    ) AS s
    ON t.date_key = s.date_key
    WHEN NOT MATCHED THEN
        INSERT (date_key, full_date, day_name, month_start, month_label, calendar_year, fiscal_year, fiscal_quarter, fiscal_month_no)
        VALUES (s.date_key, s.full_date, s.day_name, s.month_start, s.month_label, s.calendar_year, s.fiscal_year, s.fiscal_quarter, s.fiscal_month_no);
END
GO

CREATE OR ALTER PROCEDURE dw.usp_load_warehouse
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;

    TRUNCATE TABLE dq.load_rejects;

    /* ---- date dimension covers every date in the source ---- */
    DECLARE @from date = (SELECT MIN(TRY_CONVERT(date, occupancy_date)) FROM stg.daily_occupancy);
    DECLARE @to   date = (SELECT MAX(d) FROM (
                            SELECT MAX(TRY_CONVERT(date, due_date)) FROM stg.invoices
                            UNION ALL SELECT MAX(TRY_CONVERT(date, payment_date)) FROM stg.payments
                            UNION ALL SELECT MAX(TRY_CONVERT(date, occupancy_date)) FROM stg.daily_occupancy) x(d));
    EXEC dw.usp_build_dim_date @from, @to;

    /* ---- dimensions (type 1 upsert) ---- */
    MERGE dw.dim_warehouse AS t
    USING (SELECT TRIM(warehouse_code) AS warehouse_code, TRIM(warehouse_name) AS warehouse_name, TRIM(city) AS city,
                  TRIM(region) AS region, TRY_CONVERT(int, total_capacity_pallets) AS cap
           FROM stg.warehouses WHERE TRY_CONVERT(int, total_capacity_pallets) > 0) AS s
    ON t.warehouse_code = s.warehouse_code
    WHEN MATCHED THEN UPDATE SET warehouse_name = s.warehouse_name, city = s.city, region = s.region, total_capacity_pallets = s.cap
    WHEN NOT MATCHED THEN INSERT (warehouse_code, warehouse_name, city, region, total_capacity_pallets)
                          VALUES (s.warehouse_code, s.warehouse_name, s.city, s.region, s.cap);

    MERGE dw.dim_zone AS t
    USING (SELECT DISTINCT TRIM(zone_code) AS zone_code, TRIM(zone_name) AS zone_name FROM stg.warehouse_zones) AS s
    ON t.zone_code = s.zone_code
    WHEN MATCHED THEN UPDATE SET zone_name = s.zone_name
    WHEN NOT MATCHED THEN INSERT (zone_code, zone_name) VALUES (s.zone_code, s.zone_name);

    MERGE dw.dim_customer AS t
    USING (SELECT TRIM(customer_code) AS customer_code, TRIM(customer_name) AS customer_name, TRIM(segment) AS segment,
                  TRY_CONVERT(smallint, credit_days) AS credit_days
           FROM stg.customers WHERE TRY_CONVERT(smallint, credit_days) IS NOT NULL) AS s
    ON t.customer_code = s.customer_code
    WHEN MATCHED THEN UPDATE SET customer_name = s.customer_name, segment = s.segment, credit_days = s.credit_days
    WHEN NOT MATCHED THEN INSERT (customer_code, customer_name, segment, credit_days)
                          VALUES (s.customer_code, s.customer_name, s.segment, s.credit_days);

    TRUNCATE TABLE dw.warehouse_zone_capacity;
    INSERT dw.warehouse_zone_capacity (warehouse_key, zone_key, capacity_pallets)
    SELECT w.warehouse_key, z.zone_key, TRY_CONVERT(int, s.capacity_pallets)
    FROM stg.warehouse_zones s
    JOIN dw.dim_warehouse w ON w.warehouse_code = TRIM(s.warehouse_code)
    JOIN dw.dim_zone z      ON z.zone_code = TRIM(s.zone_code)
    WHERE TRY_CONVERT(int, s.capacity_pallets) > 0;

    /* ---- occupancy ---- */
    TRUNCATE TABLE dw.fact_occupancy_daily;
    WITH s AS (
        SELECT TRY_CONVERT(date, o.occupancy_date) AS d, o.warehouse_code, o.customer_code, o.zone_code,
               TRY_CONVERT(int, o.occupied_pallets) AS occ, w.warehouse_key, c.customer_key, z.zone_key
        FROM stg.daily_occupancy o
        LEFT JOIN dw.dim_warehouse w ON w.warehouse_code = TRIM(o.warehouse_code)
        LEFT JOIN dw.dim_customer c  ON c.customer_code = TRIM(o.customer_code)
        LEFT JOIN dw.dim_zone z      ON z.zone_code = TRIM(o.zone_code)
    )
    INSERT dw.fact_occupancy_daily (date_key, warehouse_key, customer_key, zone_key, occupied_pallets)
    SELECT CONVERT(int, CONVERT(char(8), d, 112)), warehouse_key, customer_key, zone_key, occ
    FROM s
    WHERE d IS NOT NULL AND warehouse_key IS NOT NULL AND customer_key IS NOT NULL AND zone_key IS NOT NULL AND occ >= 0;

    INSERT dq.load_rejects (source_table, business_key, reason)
    SELECT 'daily_occupancy', CONCAT(o.occupancy_date, '|', o.warehouse_code, '|', o.customer_code, '|', o.zone_code),
           'Invalid date, unknown key or negative pallets'
    FROM stg.daily_occupancy o
    WHERE TRY_CONVERT(date, o.occupancy_date) IS NULL OR ISNULL(TRY_CONVERT(int, o.occupied_pallets), -1) < 0
       OR NOT EXISTS (SELECT 1 FROM dw.dim_warehouse w WHERE w.warehouse_code = TRIM(o.warehouse_code))
       OR NOT EXISTS (SELECT 1 FROM dw.dim_customer c WHERE c.customer_code = TRIM(o.customer_code))
       OR NOT EXISTS (SELECT 1 FROM dw.dim_zone z WHERE z.zone_code = TRIM(o.zone_code));

    /* ---- movements: validate every row, reject with a reason ---- */
    TRUNCATE TABLE dw.fact_movement;
    DROP TABLE IF EXISTS #mv;
    SELECT m.movement_id, UPPER(TRIM(m.movement_type)) AS movement_type, m.warehouse_code, m.customer_code, m.vehicle_no,
           TRY_CONVERT(int, m.pallets) AS pallets,
           TRY_CONVERT(datetime2(0), m.created_at)  AS created_at,
           TRY_CONVERT(datetime2(0), NULLIF(m.gate_in_at, ''))  AS gate_in_at,
           TRY_CONVERT(datetime2(0), NULLIF(m.dock_in_at, ''))  AS dock_in_at,
           TRY_CONVERT(datetime2(0), NULLIF(m.dock_out_at, '')) AS dock_out_at,
           TRY_CONVERT(datetime2(0), NULLIF(m.posted_at, ''))   AS posted_at,
           TRY_CONVERT(datetime2(0), NULLIF(m.gate_out_at, '')) AS gate_out_at,
           w.warehouse_key, c.customer_key,
           CASE
               WHEN w.warehouse_key IS NULL THEN 'Unknown warehouse code'
               WHEN c.customer_key IS NULL THEN 'Unknown customer code'
               WHEN UPPER(TRIM(m.movement_type)) NOT IN ('IN', 'OUT') THEN 'Invalid movement type'
               WHEN ISNULL(TRY_CONVERT(int, m.pallets), 0) <= 0 THEN 'Pallets must be a positive whole number'
               WHEN TRY_CONVERT(datetime2(0), m.created_at) IS NULL THEN 'Invalid created timestamp'
               WHEN (NULLIF(m.gate_in_at, '') IS NOT NULL AND TRY_CONVERT(datetime2(0), m.gate_in_at) IS NULL)
                 OR (NULLIF(m.gate_out_at, '') IS NOT NULL AND TRY_CONVERT(datetime2(0), m.gate_out_at) IS NULL)
                   THEN 'Invalid gate timestamp'
           END AS reject_reason
    INTO #mv
    FROM stg.movements m
    LEFT JOIN dw.dim_warehouse w ON w.warehouse_code = TRIM(m.warehouse_code)
    LEFT JOIN dw.dim_customer c  ON c.customer_code = TRIM(m.customer_code);

    INSERT dw.fact_movement (movement_id, movement_type, created_date_key, warehouse_key, customer_key, vehicle_no, pallets,
                             created_at, gate_in_at, dock_in_at, dock_out_at, posted_at, gate_out_at)
    SELECT movement_id, movement_type, CONVERT(int, CONVERT(char(8), created_at, 112)), warehouse_key, customer_key, vehicle_no,
           pallets, created_at, gate_in_at, dock_in_at, dock_out_at, posted_at, gate_out_at
    FROM #mv WHERE reject_reason IS NULL;

    INSERT dq.load_rejects (source_table, business_key, reason)
    SELECT 'movements', movement_id, reject_reason FROM #mv WHERE reject_reason IS NOT NULL;

    /* ---- invoices and payments ---- */
    TRUNCATE TABLE dw.fact_payment;
    DELETE dw.fact_invoice;
    DBCC CHECKIDENT ('dw.fact_invoice', RESEED, 0) WITH NO_INFOMSGS;

    INSERT dw.fact_invoice (invoice_no, customer_key, warehouse_key, invoice_date_key, due_date_key, service_month_key,
                            storage_amount, handling_amount, invoice_amount)
    SELECT i.invoice_no, c.customer_key, w.warehouse_key,
           CONVERT(int, CONVERT(char(8), TRY_CONVERT(date, i.invoice_date), 112)),
           CONVERT(int, CONVERT(char(8), TRY_CONVERT(date, i.due_date), 112)),
           CONVERT(int, i.service_month + '01'),
           TRY_CONVERT(decimal(14,2), i.storage_amount), TRY_CONVERT(decimal(14,2), i.handling_amount),
           TRY_CONVERT(decimal(14,2), i.invoice_amount)
    FROM stg.invoices i
    JOIN dw.dim_customer c  ON c.customer_code = TRIM(i.customer_code)
    JOIN dw.dim_warehouse w ON w.warehouse_code = TRIM(i.warehouse_code)
    WHERE TRY_CONVERT(date, i.invoice_date) IS NOT NULL AND TRY_CONVERT(date, i.due_date) IS NOT NULL
      AND TRY_CONVERT(decimal(14,2), i.invoice_amount) IS NOT NULL;

    INSERT dq.load_rejects (source_table, business_key, reason)
    SELECT 'invoices', i.invoice_no, 'Unknown key, invalid date or invalid amount'
    FROM stg.invoices i
    WHERE NOT EXISTS (SELECT 1 FROM dw.fact_invoice f WHERE f.invoice_no = i.invoice_no);

    INSERT dw.fact_payment (payment_id, invoice_key, payment_date_key, amount)
    SELECT p.payment_id, f.invoice_key, CONVERT(int, CONVERT(char(8), TRY_CONVERT(date, p.payment_date), 112)),
           TRY_CONVERT(decimal(14,2), p.amount)
    FROM stg.payments p
    JOIN dw.fact_invoice f ON f.invoice_no = TRIM(p.invoice_no)
    WHERE TRY_CONVERT(date, p.payment_date) IS NOT NULL AND TRY_CONVERT(decimal(14,2), p.amount) > 0;

    INSERT dq.load_rejects (source_table, business_key, reason)
    SELECT 'payments', p.payment_id, 'Unknown invoice, invalid date or non-positive amount'
    FROM stg.payments p
    WHERE NOT EXISTS (SELECT 1 FROM dw.fact_payment f WHERE f.payment_id = p.payment_id);

    COMMIT;

    SELECT 'fact_occupancy_daily' AS loaded, COUNT(*) AS row_count FROM dw.fact_occupancy_daily
    UNION ALL SELECT 'fact_movement', COUNT(*) FROM dw.fact_movement
    UNION ALL SELECT 'fact_invoice', COUNT(*) FROM dw.fact_invoice
    UNION ALL SELECT 'fact_payment', COUNT(*) FROM dw.fact_payment
    UNION ALL SELECT 'dq.load_rejects', COUNT(*) FROM dq.load_rejects;
END
GO

EXEC dw.usp_load_warehouse;
GO
