/* 00 - Create the demo database (SQL Server 2017+; tested on SQL Server 2022 Express). */
IF DB_ID(N'ColdChainDW') IS NULL
    CREATE DATABASE ColdChainDW;
GO
