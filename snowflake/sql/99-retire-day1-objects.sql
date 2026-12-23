-- One-time, for you to run in Snowsight as ACCOUNTADMIN, after 98-merge-day1-setup.sql.
-- Removes what the Day-1 setup made that the platform now replaces:
--   NORTHSTAR_DB        50,000 made-up customers and 500,000 made-up orders. The reports
--                       now run on the platform's real transactions (10-reporting.sql).
--   NORTHSTAR_ENGINEER, NORTHSTAR_ANALYST, NORTHSTAR_DATA_SCIENTIST
--                       replaced by DATA_ENGINEER, ANALYST and ML_ENGINEER.
-- The three warehouses and the cost-center tag stay: the platform uses them.
--
-- Not reversible except the database: UNDROP DATABASE NORTHSTAR_DB brings it back within
-- its Time Travel period, which is 1 day for this database (retention_time, checked 2026-12-11).

USE ROLE ACCOUNTADMIN;
SHOW DATABASES LIKE 'NORTHSTAR_DB';

-- Database first, so the roles below own nothing when they are dropped.
DROP DATABASE IF EXISTS NORTHSTAR_DB;

-- If these roles were granted to your user, dropping them removes that grant too.
DROP ROLE IF EXISTS NORTHSTAR_ENGINEER;
DROP ROLE IF EXISTS NORTHSTAR_ANALYST;
DROP ROLE IF EXISTS NORTHSTAR_DATA_SCIENTIST;

-- The CLI's default warehouse was the old pipeline warehouse (00-cli-user.sql).
ALTER USER NORTHSTAR_CLI SET DEFAULT_WAREHOUSE = NORTHSTAR_ELT_WH;

SHOW WAREHOUSES LIKE 'NORTHSTAR%';
SHOW ROLES LIKE 'NORTHSTAR%';
