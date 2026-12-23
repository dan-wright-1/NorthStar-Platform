-- Resource monitors: spending caps. Run in Snowsight as ACCOUNTADMIN (the CLI user can't).
-- Why this matters to a customer: resource monitors cap credit spend before
-- an invoice surprises anyone. The account monitor caps the whole account each
-- month. The warehouse monitor caps the BI workload each week.
--
-- Creating resource monitors needs ACCOUNTADMIN.
-- Idempotent: CREATE ... IF NOT EXISTS. Changing an existing monitor's
-- quota needs ALTER RESOURCE MONITOR, not a re-run of this script.
--
-- Monitors cap warehouses only. Serverless features (tasks without a warehouse, Snowpipe,
-- Cortex) and storage are not covered: a budget is (12-budget.sql).
--
-- An account has only one account-level monitor. The first account already had one,
-- NORTHSTAR_TRIAL_GUARD (80 credits for the whole trial, probes/01-resource-monitor.sql). In the
-- current account (IFYVIIU-XZB26474), NORTHSTAR_ACCOUNT_RM isn't attached: it waits on the
-- ALTER ACCOUNT line below.
--
-- A monitor does nothing until it is assigned. The warehouse monitor is
-- assigned below. The account monitor needs the ALTER ACCOUNT line,
-- which is commented out because it applies to the whole account.

USE ROLE ACCOUNTADMIN;

-- Account-level monitor: 20 credits per month.
--   75%  -> notify
--   100% -> suspend (running queries finish first)
--   110% -> suspend immediately (running queries are cancelled)
CREATE RESOURCE MONITOR IF NOT EXISTS NORTHSTAR_ACCOUNT_RM
  WITH CREDIT_QUOTA = 20
  FREQUENCY = MONTHLY
  START_TIMESTAMP = IMMEDIATELY
  TRIGGERS ON 75 PERCENT DO NOTIFY
           ON 100 PERCENT DO SUSPEND
           ON 110 PERCENT DO SUSPEND_IMMEDIATE;

-- Warehouse-level monitor for the BI workload: 5 credits per week.
--   80%  -> notify
--   100% -> suspend
CREATE RESOURCE MONITOR IF NOT EXISTS NORTHSTAR_BI_RM
  WITH CREDIT_QUOTA = 5
  FREQUENCY = WEEKLY
  START_TIMESTAMP = IMMEDIATELY
  TRIGGERS ON 80 PERCENT DO NOTIFY
           ON 100 PERCENT DO SUSPEND;

-- Attach the BI monitor to the BI warehouse only. This is a NORTHSTAR object.
-- In a new account the warehouse doesn't exist yet (01-foundation.sql makes it), so create
-- it here first, with the same settings and owned by SYSADMIN, as 01 would. 01 then finds
-- it and leaves it as it is.
USE ROLE SYSADMIN;
CREATE WAREHOUSE IF NOT EXISTS NORTHSTAR_BI_WH
  WAREHOUSE_SIZE = XSMALL AUTO_SUSPEND = 60 AUTO_RESUME = TRUE INITIALLY_SUSPENDED = TRUE;
USE ROLE ACCOUNTADMIN;
ALTER WAREHOUSE NORTHSTAR_BI_WH SET RESOURCE_MONITOR = NORTHSTAR_BI_RM;

-- ============================================================================
-- DO NOT RUN without Danny's OK. This line applies the account monitor to the
-- WHOLE account, including warehouses that are not NorthStar's.
-- ALTER ACCOUNT SET RESOURCE_MONITOR = NORTHSTAR_ACCOUNT_RM;
-- ============================================================================
