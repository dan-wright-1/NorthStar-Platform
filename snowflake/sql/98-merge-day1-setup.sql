-- One-time: fold the Day-1 setup (made 2026-12-10) into the platform. Run once, 2026-12-11.
--   snow sql -c northstar -f snowflake/sql/98-merge-day1-setup.sql
-- Afterwards run 01-foundation.sql, which grants each role its workload's warehouse.
--
-- Before: the platform ran on two warehouses of its own, and the Day-1 setup had three more,
-- a separate database of made-up data, and three roles that duplicated the platform's.
-- After: one set. The platform's workloads run on the Day-1 warehouses (ELT, DS, BI) plus a
-- fourth for customer service. Removing the Day-1 database and roles is in
-- 99-retire-day1-objects.sql, for an admin to run.

USE ROLE SYSADMIN;

-- The shared warehouse becomes customer service's. Grants and history move with the rename.
ALTER WAREHOUSE IF EXISTS NORTHSTAR_DEV_WH RENAME TO NORTHSTAR_SERVICE_WH;

-- It was everyone's warehouse; now only the agent and the service team use it.
REVOKE USAGE ON WAREHOUSE NORTHSTAR_SERVICE_WH FROM ROLE DATA_ENGINEER;
REVOKE USAGE ON WAREHOUSE NORTHSTAR_SERVICE_WH FROM ROLE ML_ENGINEER;
REVOKE USAGE ON WAREHOUSE NORTHSTAR_SERVICE_WH FROM ROLE MODEL_APPROVER;
REVOKE USAGE ON WAREHOUSE NORTHSTAR_SERVICE_WH FROM ROLE MODEL_MONITOR;
REVOKE USAGE ON WAREHOUSE NORTHSTAR_SERVICE_WH FROM ROLE MARKETING;

-- The pipeline moves to the ELT warehouse. Both tasks are suspended, which ALTER TASK needs.
GRANT USAGE ON WAREHOUSE NORTHSTAR_ELT_WH TO ROLE DATA_ENGINEER;
ALTER TASK NORTHSTAR_DEV.PROCESSED.TRANSFORM_AND_GATE_TASK SET WAREHOUSE = NORTHSTAR_ELT_WH;
ALTER TASK NORTHSTAR_DEV.ML.SCORE_CUSTOMERS_TASK SET WAREHOUSE = NORTHSTAR_ELT_WH;

USE ROLE DATA_ENGINEER;
ALTER DYNAMIC TABLE NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES SET WAREHOUSE = NORTHSTAR_ELT_WH;

-- Nothing runs on the old pipeline warehouse any more. A warehouse holds no data.
USE ROLE SYSADMIN;
DROP WAREHOUSE IF EXISTS NORTHSTAR_PIPELINE_WH;

-- The cost-center tag gains a value for the service warehouse.
ALTER TAG NORTHSTAR_ADMIN.GOVERNANCE.COST_CENTER ADD ALLOWED_VALUES 'SERVICE';

SHOW WAREHOUSES LIKE 'NORTHSTAR%';
