/* 02 - Bulk-load the CSV files into staging (text only, no validation yet).
   Run with sqlcmd and pass the folder that holds the CSVs, with no trailing backslash:
       sqlcmd ... -v DataPath="C:\coldchain-bi-portfolio\data\raw" -i sql\02_load_staging.sql
   The SQL Server service account must be able to read that folder. */
SET NOCOUNT ON;
TRUNCATE TABLE stg.warehouses;
TRUNCATE TABLE stg.warehouse_zones;
TRUNCATE TABLE stg.customers;
TRUNCATE TABLE stg.daily_occupancy;
TRUNCATE TABLE stg.movements;
TRUNCATE TABLE stg.invoices;
TRUNCATE TABLE stg.payments;

BULK INSERT stg.warehouses      FROM '$(DataPath)\warehouses.csv'      WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.warehouse_zones FROM '$(DataPath)\warehouse_zones.csv' WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.customers       FROM '$(DataPath)\customers.csv'       WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.daily_occupancy FROM '$(DataPath)\daily_occupancy.csv' WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.movements       FROM '$(DataPath)\movements.csv'       WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.invoices        FROM '$(DataPath)\invoices.csv'        WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);
BULK INSERT stg.payments        FROM '$(DataPath)\payments.csv'        WITH (FORMAT = 'CSV', FIRSTROW = 2, CODEPAGE = '65001', TABLOCK);

SELECT 'warehouses' AS staged, COUNT(*) AS row_count FROM stg.warehouses
UNION ALL SELECT 'warehouse_zones', COUNT(*) FROM stg.warehouse_zones
UNION ALL SELECT 'customers', COUNT(*) FROM stg.customers
UNION ALL SELECT 'daily_occupancy', COUNT(*) FROM stg.daily_occupancy
UNION ALL SELECT 'movements', COUNT(*) FROM stg.movements
UNION ALL SELECT 'invoices', COUNT(*) FROM stg.invoices
UNION ALL SELECT 'payments', COUNT(*) FROM stg.payments;
GO
