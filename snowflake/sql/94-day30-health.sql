-- Day-30 health check. Read-only. Run in Snowsight as ACCOUNTADMIN.
-- Why this matters to a customer: at day 30 the account owner needs to know
-- whether the setup is working. Three questions: is anything wasting credits,
-- is anything queuing, and is anything missing a monitor?
--
-- Written on day 1 (2026-12-11). The queries run now, but the answers only mean something
-- once the account has a month of history.

USE ROLE ACCOUNTADMIN;

-- ---------------------------------------------------------------------------
-- A. Idle credits: hours where a NORTHSTAR warehouse billed credits but
--    ran no queries. Usually auto-suspend is too long, or a session left a warehouse on.
-- ---------------------------------------------------------------------------
WITH hourly_credits AS (
    SELECT
        WAREHOUSE_NAME,
        DATE_TRUNC('HOUR', START_TIME) AS USAGE_HOUR,
        SUM(CREDITS_USED)              AS CREDITS
    FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
    WHERE STARTSWITH(WAREHOUSE_NAME, 'NORTHSTAR_')
      AND START_TIME >= DATEADD('day', -30, CURRENT_TIMESTAMP())
    GROUP BY WAREHOUSE_NAME, USAGE_HOUR
),
hourly_queries AS (
    SELECT
        WAREHOUSE_NAME,
        DATE_TRUNC('HOUR', START_TIME) AS USAGE_HOUR,
        COUNT(*)                       AS QUERIES
    FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
    WHERE STARTSWITH(WAREHOUSE_NAME, 'NORTHSTAR_')
      AND START_TIME >= DATEADD('day', -30, CURRENT_TIMESTAMP())
    GROUP BY WAREHOUSE_NAME, USAGE_HOUR
)
SELECT
    c.WAREHOUSE_NAME,
    COUNT(*)                   AS IDLE_HOURS,
    ROUND(SUM(c.CREDITS), 3)   AS IDLE_CREDITS
FROM hourly_credits c
LEFT JOIN hourly_queries q
       ON q.WAREHOUSE_NAME = c.WAREHOUSE_NAME
      AND q.USAGE_HOUR = c.USAGE_HOUR
WHERE q.QUERIES IS NULL
GROUP BY c.WAREHOUSE_NAME
ORDER BY IDLE_CREDITS DESC;

-- ---------------------------------------------------------------------------
-- B. Queued time: average and worst queue wait per warehouse, last 30 days.
-- Sustained queuing means the warehouse is too small or too busy.
-- ---------------------------------------------------------------------------
SELECT
    WAREHOUSE_NAME,
    COUNT(*)                                                AS QUERY_COUNT,
    ROUND(AVG(QUEUED_OVERLOAD_TIME) / 1000, 2)              AS AVG_QUEUED_SECONDS,
    ROUND(MAX(QUEUED_OVERLOAD_TIME) / 1000, 2)              AS MAX_QUEUED_SECONDS
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE STARTSWITH(WAREHOUSE_NAME, 'NORTHSTAR_')
  AND START_TIME >= DATEADD('day', -30, CURRENT_TIMESTAMP())
GROUP BY WAREHOUSE_NAME
ORDER BY AVG_QUEUED_SECONDS DESC;

-- ---------------------------------------------------------------------------
-- C. Warehouses with no resource monitor. Run SHOW first, then query its output.
-- ---------------------------------------------------------------------------
SHOW WAREHOUSES;

SELECT "name" AS WAREHOUSE_NAME
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "resource_monitor" IS NULL
   OR "resource_monitor" = 'null';
