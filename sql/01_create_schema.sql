/* 01 - Schemas and tables.
   stg : raw text copies of the CSV files (no types, nothing rejected yet)
   dw  : typed star schema (dimensions + facts) loaded by dw.usp_load_warehouse
   dq  : data-quality rejects and control-check views
   rpt : reporting views and functions used by the dashboard / Power BI
   Re-runnable: drops and recreates everything. */
SET NOCOUNT ON;
GO
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = 'RegionFilter')
    DROP SECURITY POLICY dw.RegionFilter;
DROP FUNCTION IF EXISTS dw.fn_region_predicate;
GO
-- Drop views, functions and procedures first, then tables (the model has no foreign keys,
-- so table order does not matter).
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'DROP ' + CASE o.type WHEN 'V' THEN N'VIEW' WHEN 'P' THEN N'PROCEDURE'
                                      WHEN 'U' THEN N'TABLE' ELSE N'FUNCTION' END
             + N' ' + QUOTENAME(SCHEMA_NAME(o.schema_id)) + N'.' + QUOTENAME(o.name) + N';' + NCHAR(10)
FROM sys.objects o
WHERE SCHEMA_NAME(o.schema_id) IN ('stg', 'dw', 'dq', 'rpt')
  AND o.type IN ('V', 'P', 'U', 'IF', 'TF', 'FN')
ORDER BY CASE o.type WHEN 'U' THEN 2 ELSE 1 END;
EXEC sys.sp_executesql @sql;
GO
IF SCHEMA_ID('stg') IS NULL EXEC('CREATE SCHEMA stg');
IF SCHEMA_ID('dw')  IS NULL EXEC('CREATE SCHEMA dw');
IF SCHEMA_ID('dq')  IS NULL EXEC('CREATE SCHEMA dq');
IF SCHEMA_ID('rpt') IS NULL EXEC('CREATE SCHEMA rpt');
GO

/* ---------- staging (all text) ---------- */
CREATE TABLE stg.warehouses      (warehouse_code nvarchar(50), warehouse_name nvarchar(100), city nvarchar(50),
                                  region nvarchar(50), total_capacity_pallets nvarchar(50));
CREATE TABLE stg.warehouse_zones (warehouse_code nvarchar(50), zone_code nvarchar(50), zone_name nvarchar(50),
                                  capacity_pallets nvarchar(50));
CREATE TABLE stg.customers       (customer_code nvarchar(50), customer_name nvarchar(100), segment nvarchar(50),
                                  credit_days nvarchar(50));
CREATE TABLE stg.daily_occupancy (occupancy_date nvarchar(50), warehouse_code nvarchar(50), customer_code nvarchar(50),
                                  zone_code nvarchar(50), occupied_pallets nvarchar(50));
CREATE TABLE stg.movements       (movement_id nvarchar(50), movement_type nvarchar(50), warehouse_code nvarchar(50),
                                  customer_code nvarchar(50), vehicle_no nvarchar(50), pallets nvarchar(50),
                                  created_at nvarchar(50), gate_in_at nvarchar(50), dock_in_at nvarchar(50),
                                  dock_out_at nvarchar(50), posted_at nvarchar(50), gate_out_at nvarchar(50));
CREATE TABLE stg.invoices        (invoice_no nvarchar(50), customer_code nvarchar(50), warehouse_code nvarchar(50),
                                  invoice_date nvarchar(50), service_month nvarchar(50), storage_amount nvarchar(50),
                                  handling_amount nvarchar(50), invoice_amount nvarchar(50), due_date nvarchar(50));
CREATE TABLE stg.payments        (payment_id nvarchar(50), invoice_no nvarchar(50), payment_date nvarchar(50),
                                  amount nvarchar(50));
GO

/* ---------- dimensions ---------- */
CREATE TABLE dw.dim_date (
    date_key            int          NOT NULL PRIMARY KEY,     -- yyyymmdd
    full_date           date         NOT NULL UNIQUE,
    day_name            nvarchar(10) NOT NULL,
    month_start         date         NOT NULL,
    month_label         nvarchar(8)  NOT NULL,                  -- e.g. Apr-24
    calendar_year       smallint     NOT NULL,
    fiscal_year         nvarchar(9)  NOT NULL,                  -- Indian FY (Apr-Mar), e.g. FY2024-25
    fiscal_quarter      nvarchar(2)  NOT NULL,                  -- Q1 = Apr-Jun
    fiscal_month_no     tinyint      NOT NULL                   -- Apr = 1
);
CREATE TABLE dw.dim_warehouse (
    warehouse_key       int IDENTITY PRIMARY KEY,
    warehouse_code      nvarchar(20)  NOT NULL UNIQUE,
    warehouse_name      nvarchar(100) NOT NULL,
    city                nvarchar(50)  NOT NULL,
    region              nvarchar(20)  NOT NULL,
    total_capacity_pallets int        NOT NULL
);
CREATE TABLE dw.dim_zone (
    zone_key            int IDENTITY PRIMARY KEY,
    zone_code           nvarchar(5)   NOT NULL UNIQUE,
    zone_name           nvarchar(50)  NOT NULL
);
CREATE TABLE dw.dim_customer (
    customer_key        int IDENTITY PRIMARY KEY,
    customer_code       nvarchar(20)  NOT NULL UNIQUE,
    customer_name       nvarchar(100) NOT NULL,
    segment             nvarchar(50)  NOT NULL,
    credit_days         smallint      NOT NULL
);
/* capacity sits between warehouse and zone (one row per warehouse-zone) */
CREATE TABLE dw.warehouse_zone_capacity (
    warehouse_key       int NOT NULL,
    zone_key            int NOT NULL,
    capacity_pallets    int NOT NULL CHECK (capacity_pallets > 0),
    CONSTRAINT pk_wzc PRIMARY KEY (warehouse_key, zone_key)
);

/* ---------- facts ---------- */
CREATE TABLE dw.fact_occupancy_daily (
    date_key            int NOT NULL,
    warehouse_key       int NOT NULL,
    customer_key        int NOT NULL,
    zone_key            int NOT NULL,
    occupied_pallets    int NOT NULL CHECK (occupied_pallets >= 0),
    CONSTRAINT pk_occ PRIMARY KEY (date_key, warehouse_key, customer_key, zone_key)
);
CREATE TABLE dw.fact_movement (
    movement_id         nvarchar(20) NOT NULL PRIMARY KEY,
    movement_type       char(3)      NOT NULL CHECK (movement_type IN ('IN', 'OUT')),
    created_date_key    int          NOT NULL,
    warehouse_key       int          NOT NULL,
    customer_key        int          NOT NULL,
    vehicle_no          nvarchar(20) NOT NULL,
    pallets             int          NOT NULL CHECK (pallets > 0),
    created_at          datetime2(0) NOT NULL,
    gate_in_at          datetime2(0) NULL,
    dock_in_at          datetime2(0) NULL,
    dock_out_at         datetime2(0) NULL,
    posted_at           datetime2(0) NULL,     -- goods receipt (IN) or dispatch order (OUT)
    gate_out_at         datetime2(0) NULL
);
CREATE INDEX ix_movement_vehicle ON dw.fact_movement (vehicle_no, gate_in_at) INCLUDE (warehouse_key, gate_out_at);
CREATE TABLE dw.fact_invoice (
    invoice_key         int IDENTITY PRIMARY KEY,
    invoice_no          nvarchar(20)  NOT NULL UNIQUE,
    customer_key        int           NOT NULL,
    warehouse_key       int           NOT NULL,
    invoice_date_key    int           NOT NULL,
    due_date_key        int           NOT NULL,
    service_month_key   int           NOT NULL,   -- first day of the month billed
    storage_amount      decimal(14,2) NOT NULL,
    handling_amount     decimal(14,2) NOT NULL,
    invoice_amount      decimal(14,2) NOT NULL
);
CREATE TABLE dw.fact_payment (
    payment_id          nvarchar(20)  NOT NULL PRIMARY KEY,
    invoice_key         int           NOT NULL,
    payment_date_key    int           NOT NULL,
    amount              decimal(14,2) NOT NULL
);
CREATE INDEX ix_payment_invoice ON dw.fact_payment (invoice_key) INCLUDE (amount, payment_date_key);

/* ---------- data quality ---------- */
CREATE TABLE dq.load_rejects (
    reject_id           int IDENTITY PRIMARY KEY,
    source_table        sysname       NOT NULL,
    business_key        nvarchar(50)  NULL,
    reason              nvarchar(200) NOT NULL,
    loaded_at           datetime2(0)  NOT NULL DEFAULT SYSDATETIME()
);
GO
