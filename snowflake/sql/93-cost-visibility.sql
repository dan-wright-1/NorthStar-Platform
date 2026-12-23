-- Cost per workload. Read-only. Run in Snowsight as ACCOUNTADMIN.
-- Why this matters to a customer: finance and engineering both need to see
-- which workload spends credits, and whether it is doing useful work.
--
-- ACCOUNT_USAGE views can lag by up to a few hours. An empty result soon after
-- step 04 does not mean the workloads did not run. Re-run later, or use the
-- INFORMATION_SCHEMA version at the bottom, which is near real time.
--
-- Needs access to the SNOWFLAKE database. ACCOUNTADMIN has it by default.
-- Warehouses that no longer exist (NORTHSTAR_PIPELINE_WH, renamed NORTHSTAR_DEV_WH) still
-- appear under their old names for the days they ran.

USE ROLE ACCOUNTADMIN;

-- ---------------------------------------------------------------------------
-- A. Credits per NORTHSTAR warehouse per day, last 7 days (ACCOUNT_USAGE)
-- ---------------------------------------------------------------------------
SELECT
    WAREHOUSE_NAME,
    DATE_TRUNC('DAY', START_TIME) AS USAGE_DAY,
    SUM(CREDITS_USED)             AS CREDITS_USED
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
WHERE STARTSWITH(WAREHOUSE_NAME, 'NORTHSTAR_')
  AND START_TIME >= DATEADD('day', -7, CURRENT_TIMESTAMP())
GROUP BY WAREHOUSE_NAME, USAGE_DAY
ORDER BY WAREHOUSE_NAME, USAGE_DAY;

-- ---------------------------------------------------------------------------
-- B. Query count and queued time per NORTHSTAR warehouse, last 7 days
-- Queued time (overload) in seconds. High numbers mean the warehouse is too small.
-- ---------------------------------------------------------------------------
SELECT
    WAREHOUSE_NAME,
    COUNT(*)                                        AS QUERY_COUNT,
    SUM(IFF(EXECUTION_STATUS = 'FAIL', 1, 0))       AS FAILED_QUERIES,
    ROUND(SUM(QUEUED_OVERLOAD_TIME) / 1000, 1)      AS QUEUED_SECONDS
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE STARTSWITH(WAREHOUSE_NAME, 'NORTHSTAR_')
  AND START_TIME >= DATEADD('day', -7, CURRENT_TIMESTAMP())
GROUP BY WAREHOUSE_NAME
ORDER BY WAREHOUSE_NAME;

-- ---------------------------------------------------------------------------
-- B2. Credits per cost center, last 7 days: what the COST_CENTER tags are for.
-- TAG_REFERENCES lags too, by up to about two hours.
-- ---------------------------------------------------------------------------
SELECT
    t.TAG_VALUE                    AS COST_CENTER,
    ROUND(SUM(m.CREDITS_USED), 3)  AS CREDITS_USED
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY m
JOIN SNOWFLAKE.ACCOUNT_USAGE.TAG_REFERENCES t
  ON t.DOMAIN = 'WAREHOUSE'
 AND t.OBJECT_NAME = m.WAREHOUSE_NAME
 AND t.TAG_NAME = 'COST_CENTER'
 AND t.OBJECT_DELETED IS NULL
WHERE m.START_TIME >= DATEADD('day', -7, CURRENT_TIMESTAMP())
GROUP BY t.TAG_VALUE
ORDER BY CREDITS_USED DESC;

-- ---------------------------------------------------------------------------
-- C. Near-real-time alternative: INFORMATION_SCHEMA table function.
-- Covers the last 24 hours for the BI warehouse. Use this if section A is empty.
-- Verify the argument names against the current docs on the first run.
-- ---------------------------------------------------------------------------
SELECT *
FROM TABLE(NORTHSTAR_DEV.INFORMATION_SCHEMA.WAREHOUSE_METERING_HISTORY(
    DATE_RANGE_START => DATEADD('hour', -24, CURRENT_TIMESTAMP()),
    WAREHOUSE_NAME   => 'NORTHSTAR_BI_WH'));
