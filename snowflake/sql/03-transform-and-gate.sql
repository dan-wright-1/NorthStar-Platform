-- Clean the raw transactions, check them against the data contract, publish.
--   snow sql -c northstar -f snowflake/sql/03-transform-and-gate.sql
-- Same rules as glue-scripts/transform.py in the course repo (cs401r-dwrigh63).
-- Contract: docs/lab_2/lab2-data-contract.md there.
--
-- Bad data never reaches consumers: rows land in a staging table, the contract is checked
-- there, and only then does one INSERT OVERWRITE replace the published table. That
-- statement is atomic, so readers see the old data or the new data, never half of each,
-- and a failed check leaves the published table untouched.
-- (PLAN.md proposed ALTER TABLE ... SWAP. INSERT OVERWRITE gives the same guarantee but keeps
-- the table itself, so its grants and the dynamic tables reading it are not disturbed.)

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.PROCESSED;

-- The published table. Types and NOT NULL are enforced by Snowflake on every write.
CREATE TABLE IF NOT EXISTS TRANSACTIONS (
  transaction_id   VARCHAR       NOT NULL,
  customer_id      VARCHAR       NOT NULL,
  purchase_date    DATE          NOT NULL,
  order_value      NUMBER(12, 2) NOT NULL,
  num_items        INTEGER       NOT NULL,
  payment_method   VARCHAR       NOT NULL,
  channel          VARCHAR       NOT NULL,
  store_id         VARCHAR       NOT NULL,
  product_category VARCHAR       NOT NULL
)
CHANGE_TRACKING = TRUE
COMMENT = 'Contract table: one row per transaction. See docs/lab_2/lab2-data-contract.md in the course repo';

-- The cleaning rules, as a view so they can be read and tested on their own.
CREATE OR REPLACE VIEW TRANSACTIONS_CLEAN_V AS
WITH trimmed AS (
  -- Trim every column, and turn blanks into real NULLs.
  SELECT
    NULLIF(TRIM(transaction_id), '')   AS transaction_id,
    NULLIF(TRIM(customer_id), '')      AS customer_id,
    NULLIF(TRIM(purchase_date), '')    AS purchase_date,
    NULLIF(TRIM(order_value), '')      AS order_value,
    NULLIF(TRIM(num_items), '')        AS num_items,
    NULLIF(TRIM(payment_method), '')   AS payment_method,
    NULLIF(TRIM(channel), '')          AS channel,
    NULLIF(TRIM(store_id), '')         AS store_id,
    NULLIF(TRIM(product_category), '') AS product_category
  FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW
),
typed AS (
  -- Dates arrive in two formats. Rows with no customer_id can't be attributed: drop them.
  SELECT
    transaction_id,
    customer_id,
    COALESCE(TRY_TO_DATE(purchase_date, 'YYYY-MM-DD'),
             TRY_TO_DATE(purchase_date, 'MM/DD/YYYY')) AS purchase_date,
    TRY_TO_NUMBER(order_value, 12, 2)                  AS order_value,
    TRY_TO_NUMBER(num_items)                           AS num_items,
    payment_method, channel, store_id, product_category
  FROM trimmed
  WHERE customer_id IS NOT NULL
),
medians AS (
  -- Median, not mean: a few large orders would drag a mean upward.
  SELECT
    PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY order_value) AS order_value,
    PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY num_items)   AS num_items
  FROM typed
),
filled AS (
  SELECT
    t.transaction_id,
    t.customer_id,
    t.purchase_date,
    COALESCE(t.order_value, m.order_value)   AS order_value,
    COALESCE(t.num_items, m.num_items)       AS num_items,
    COALESCE(t.payment_method, 'unknown')    AS payment_method,
    COALESCE(t.channel, 'unknown')           AS channel,
    COALESCE(t.store_id, 'unknown')          AS store_id,
    COALESCE(t.product_category, 'unknown')  AS product_category
  FROM typed t CROSS JOIN medians m
)
-- One row per transaction_id. The full ordering makes every run pick the same row.
SELECT *
FROM filled
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY transaction_id
  ORDER BY purchase_date DESC, order_value DESC,
           customer_id, num_items, payment_method, channel, store_id, product_category
) = 1;

-- One row per contract check per run, so a failure explains itself.
CREATE TABLE IF NOT EXISTS CONTRACT_RESULTS (
  run_at     TIMESTAMP_LTZ NOT NULL,
  check_name VARCHAR       NOT NULL,
  violations INTEGER       NOT NULL,
  passed     BOOLEAN       NOT NULL
);

CREATE OR REPLACE PROCEDURE TRANSFORM_AND_GATE()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  started_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP();
  failures   INTEGER;
  published  INTEGER;
  contract_failed EXCEPTION (-20001, 'Data contract failed. Nothing was published. See PROCESSED.CONTRACT_RESULTS.');
BEGIN
  CREATE OR REPLACE TEMPORARY TABLE TRANSACTIONS_STAGING AS
    SELECT * FROM TRANSACTIONS_CLEAN_V;

  INSERT INTO CONTRACT_RESULTS (run_at, check_name, violations, passed)
    WITH checks AS (
      SELECT '01 no nulls in any column' AS check_name,
             COUNT_IF(transaction_id IS NULL OR customer_id IS NULL OR purchase_date IS NULL
                   OR order_value IS NULL OR num_items IS NULL OR payment_method IS NULL
                   OR channel IS NULL OR store_id IS NULL OR product_category IS NULL) AS violations
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '02 transaction_id is unique', COUNT(*) - COUNT(DISTINCT transaction_id)
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '03 purchase_date inside the extract window',
             COUNT_IF(purchase_date NOT BETWEEN '2025-04-01' AND '2026-06-30')
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '04 order_value in (0, 10000]', COUNT_IF(order_value <= 0 OR order_value > 10000)
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '05 num_items in [1, 50]', COUNT_IF(num_items NOT BETWEEN 1 AND 50)
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '06 key formats are valid',
             COUNT_IF(NOT REGEXP_LIKE(transaction_id, 'TXN-[A-Z0-9]{12}')
                   OR NOT REGEXP_LIKE(customer_id, 'CUST-[0-9]{8}'))
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '07 only known categories',
             COUNT_IF(payment_method NOT IN ('credit_card', 'debit_card', 'gift_card', 'cash', 'unknown')
                   OR channel NOT IN ('online', 'store', 'unknown')
                   OR product_category NOT IN ('Apparel', 'Beauty', 'Electronics', 'Footwear',
                                               'Grocery', 'Home', 'Outdoor', 'Toys', 'unknown'))
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '08 channel and store_id agree',
             COUNT_IF(channel <> 'unknown' AND store_id <> 'unknown'
                  AND (channel = 'online') <> (store_id = 'ONLINE'))
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '09 many transactions per customer', IFF(COUNT(*) > COUNT(DISTINCT customer_id), 0, 1)
        FROM TRANSACTIONS_STAGING
      UNION ALL
      SELECT '10 at least 95% of raw rows survive',
             IFF((SELECT COUNT(*) FROM TRANSACTIONS_STAGING)
                 >= 0.95 * (SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW), 0, 1)
    )
    SELECT :started_at, check_name, violations, violations = 0 FROM checks;

  SELECT COUNT_IF(NOT passed) INTO :failures FROM CONTRACT_RESULTS WHERE run_at = :started_at;
  IF (failures > 0) THEN
    RAISE contract_failed;
  END IF;

  INSERT OVERWRITE INTO TRANSACTIONS
    SELECT transaction_id, customer_id, purchase_date, order_value, num_items,
           payment_method, channel, store_id, product_category
    FROM TRANSACTIONS_STAGING;

  SELECT COUNT(*) INTO :published FROM TRANSACTIONS;
  RETURN 'Published ' || published || ' transactions; all contract checks passed.';
END;
$$;

CALL TRANSFORM_AND_GATE();

SELECT check_name, violations, passed
FROM CONTRACT_RESULTS
QUALIFY run_at = MAX(run_at) OVER ()
ORDER BY check_name;

-- The schedule: Sunday night, ahead of Monday's 6 AM scoring. Created suspended and left
-- that way: the sample data never changes, so each run would spend credits for nothing.
-- Turn it on with ALTER TASK ... RESUME once new data arrives.
-- SYSADMIN owns the task because it holds EXECUTE TASK (00-cli-user.sql). The procedure it
-- calls still runs with DATA_ENGINEER's rights, so the job itself gains no extra access.
USE ROLE SYSADMIN;
CREATE TASK IF NOT EXISTS TRANSFORM_AND_GATE_TASK
  WAREHOUSE = NORTHSTAR_ELT_WH
  SCHEDULE = 'USING CRON 0 22 * * SUN America/New_York'
  COMMENT = 'Weekly clean + contract gate'
AS
  CALL NORTHSTAR_DEV.PROCESSED.TRANSFORM_AND_GATE();
