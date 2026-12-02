/* 06 - Row-level security in SQL Server: regional managers see only their region.
   (The Power BI version of the same rule is in powerbi/rls_roles.md.) */
SET NOCOUNT ON;
GO
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = 'RegionFilter')
    DROP SECURITY POLICY dw.RegionFilter;
DROP FUNCTION IF EXISTS dw.fn_region_predicate;
DROP TABLE IF EXISTS dw.user_region_access;
GO
CREATE TABLE dw.user_region_access (
    user_name sysname      NOT NULL,
    region    nvarchar(20) NOT NULL,
    CONSTRAINT pk_user_region PRIMARY KEY (user_name, region)
);
GO
CREATE FUNCTION dw.fn_region_predicate (@warehouse_key int)
RETURNS TABLE
WITH SCHEMABINDING
AS RETURN
SELECT 1 AS allowed
FROM dw.dim_warehouse AS w
WHERE w.warehouse_key = @warehouse_key
  AND (IS_MEMBER('db_owner') = 1
       OR EXISTS (SELECT 1 FROM dw.user_region_access AS a
                  WHERE a.region = w.region AND a.user_name = USER_NAME()));
GO
CREATE SECURITY POLICY dw.RegionFilter
    ADD FILTER PREDICATE dw.fn_region_predicate(warehouse_key) ON dw.fact_movement,
    ADD FILTER PREDICATE dw.fn_region_predicate(warehouse_key) ON dw.fact_occupancy_daily,
    ADD FILTER PREDICATE dw.fn_region_predicate(warehouse_key) ON dw.fact_invoice
WITH (STATE = ON);
GO

/* Demo users without logins, mapped to one region each. */
IF USER_ID('north_manager') IS NULL CREATE USER north_manager WITHOUT LOGIN;
IF USER_ID('south_manager') IS NULL CREATE USER south_manager WITHOUT LOGIN;
GRANT SELECT ON SCHEMA::rpt TO north_manager, south_manager;
GRANT SELECT ON SCHEMA::dw  TO north_manager, south_manager;
INSERT dw.user_region_access (user_name, region) VALUES (N'north_manager', N'North'), (N'south_manager', N'South');
GO

/* Test: each manager sees only their own region. */
EXECUTE AS USER = 'north_manager';
SELECT USER_NAME() AS viewing_as, region, COUNT(DISTINCT warehouse_code) AS warehouses, SUM(movements) AS movements
FROM rpt.vw_throughput_monthly GROUP BY region;
REVERT;
EXECUTE AS USER = 'south_manager';
SELECT USER_NAME() AS viewing_as, region, COUNT(DISTINCT warehouse_code) AS warehouses, SUM(movements) AS movements
FROM rpt.vw_throughput_monthly GROUP BY region;
REVERT;
GO
