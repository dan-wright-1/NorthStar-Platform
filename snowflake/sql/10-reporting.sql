-- BI workload: monthly reports for analysts, built from the clean transactions.
--   snow sql -c northstar -f snowflake/sql/10-reporting.sql
--
-- Analysts see totals only. They can't see any one customer's rows, the churn scores or
-- the marketing list, and they run on the BI warehouse, never the pipeline's.
-- Views, so the totals are always current. Re-runnable: the future grants in
-- 01-foundation.sql give ANALYST access to each view again when it is replaced.

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.REPORTING;

CREATE OR REPLACE VIEW MONTHLY_REVENUE
  COMMENT = 'Orders, customers and revenue per month'
AS
SELECT
  DATE_TRUNC('MONTH', purchase_date)        AS revenue_month,
  COUNT(*)                                  AS orders,
  COUNT(DISTINCT customer_id)               AS customers,
  SUM(order_value)                          AS revenue,
  ROUND(SUM(order_value) / COUNT(*), 2)     AS avg_order_value
FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS
GROUP BY 1;

CREATE OR REPLACE VIEW REVENUE_BY_CHANNEL
  COMMENT = 'Revenue per month and sales channel'
AS
SELECT
  DATE_TRUNC('MONTH', purchase_date)        AS revenue_month,
  channel,
  COUNT(*)                                  AS orders,
  SUM(order_value)                          AS revenue
FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS
GROUP BY 1, 2;

-- The analyst's report, as the analyst, on the BI warehouse.
USE SECONDARY ROLES NONE;
USE ROLE ANALYST;
USE WAREHOUSE NORTHSTAR_BI_WH;
SELECT * FROM NORTHSTAR_DEV.REPORTING.MONTHLY_REVENUE ORDER BY revenue_month;
