-- One-time seed of RAW.TRANSACTIONS_RAW from snowflake/data/northstar-raw-sample.csv (decision D12).
-- How data reaches Snowflake is out of scope; this stands in for NorthStar's existing
-- warehouse table until there is a data generator.
--
-- Run from the repo root:
--   snow sql -c northstar -f snowflake/sql/02-seed-raw.sql -D "csv_path=$(pwd -W)/snowflake/data/northstar-raw-sample.csv"
--
-- Re-runnable: objects use IF NOT EXISTS, and COPY skips a file it has already loaded
-- into this table (load metadata is kept 64 days), so a second run loads 0 rows.

-- Needs 01-foundation.sql first (role, warehouse, database, schema).

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.RAW;

-- As delivered: every column a string, no constraints. Cleaning, typing and dedup are
-- step 5's job, as on AWS.
CREATE TABLE IF NOT EXISTS TRANSACTIONS_RAW (
  transaction_id   VARCHAR,
  customer_id      VARCHAR,
  purchase_date    VARCHAR,
  order_value      VARCHAR,
  num_items        VARCHAR,
  payment_method   VARCHAR,
  channel          VARCHAR,
  store_id         VARCHAR,
  product_category VARCHAR
)
COMMENT = 'Raw transactions as delivered (dirty, all strings). Seeded once from northstar-raw-sample.csv (D12).';

-- Temporary: dropped when this session ends, so the seed leaves no stage behind.
CREATE TEMPORARY STAGE seed_stage;

PUT 'file://<% csv_path %>' @seed_stage AUTO_COMPRESS = TRUE OVERWRITE = TRUE;

-- Snowflake's CSV defaults would turn empty fields into NULL. Keep them as delivered:
-- blanks stay '', padding stays, nothing is read as NULL.
COPY INTO TRANSACTIONS_RAW
  FROM @seed_stage
  FILE_FORMAT = (
    TYPE = CSV
    SKIP_HEADER = 1
    EMPTY_FIELD_AS_NULL = FALSE
    NULL_IF = ()
    TRIM_SPACE = FALSE
  )
  ON_ERROR = ABORT_STATEMENT;

-- Checks against the file as profiled locally (2026-10-23). Every column should read
-- "expected = actual".
SELECT
  163255 AS rows_expected,             COUNT(*) AS rows_actual,
  3265   AS blank_customer_expected,   COUNT_IF(customer_id = '') AS blank_customer_actual,
  1601   AS padded_customer_expected,  COUNT_IF(customer_id <> '' AND customer_id <> TRIM(customer_id)) AS padded_customer_actual,
  6537   AS blank_order_value_expected, COUNT_IF(order_value = '') AS blank_order_value_actual,
  3261   AS blank_category_expected,   COUNT_IF(product_category = '') AS blank_category_actual,
  160843 AS distinct_txn_expected,     COUNT(DISTINCT transaction_id) AS distinct_txn_actual,
  0      AS stray_cr_expected,         COUNT_IF(CONTAINS(product_category, '\r')) AS stray_cr_actual
FROM TRANSACTIONS_RAW;
