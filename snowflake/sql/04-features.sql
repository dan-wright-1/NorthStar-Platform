-- Customer features and churn labels.
--   snow sql -c northstar -f snowflake/sql/04-features.sql
-- Same logic as glue-scripts/feature_engineer.py in the course repo (cs401r-dwrigh63).
--
-- The rule that matters: a feature may only use purchases on or before its as-of date,
-- and a label may only use purchases after it. Mixing the two leaks the answer into the
-- model. Here they are separate objects, so a feature can't read the outcome window.

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.FEATURES;

-- The dates we take a snapshot of every customer. One feature definition serves both
-- training and weekly scoring, so the two can't drift apart.
CREATE TABLE IF NOT EXISTS AS_OF_DATES (
  as_of_date  DATE    NOT NULL,
  outcome_end DATE,             -- NULL until the 90-day outcome window has finished
  purpose     VARCHAR NOT NULL
)
CHANGE_TRACKING = TRUE
COMMENT = 'Snapshot dates for CUSTOMER_FEATURES and CHURN_LABELS';

MERGE INTO AS_OF_DATES t
USING (
  SELECT '2026-04-01'::DATE AS as_of_date, '2026-06-30'::DATE AS outcome_end, 'train' AS purpose
  UNION ALL
  SELECT '2026-06-30'::DATE, NULL, 'score'   -- the last day in the sample data
) s
ON t.as_of_date = s.as_of_date
WHEN NOT MATCHED THEN INSERT (as_of_date, outcome_end, purpose)
  VALUES (s.as_of_date, s.outcome_end, s.purpose);

-- One row per customer per as-of date. A dynamic table: we declare the result, and
-- Snowflake refreshes it when the transactions change. No job to schedule.
CREATE OR REPLACE DYNAMIC TABLE CUSTOMER_FEATURES
  TARGET_LAG = '1 day'
  REFRESH_MODE = FULL            -- DISTINCT counts across two snapshot dates: Snowflake's own choice
  WAREHOUSE = NORTHSTAR_ELT_WH
  COMMENT = 'Customer features as of each snapshot date. Uses only purchases on or before it.'
AS
WITH history AS (
  SELECT
    d.as_of_date, t.customer_id, t.purchase_date, t.order_value, t.num_items,
    t.channel, t.product_category,
    DATEDIFF('day', t.purchase_date, d.as_of_date) AS days_before   -- 0 = the as-of date itself
  FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS t
  JOIN AS_OF_DATES d ON t.purchase_date <= d.as_of_date             -- the leakage guard
),
rfm AS (
  SELECT
    customer_id,
    as_of_date,
    MIN(days_before)                                          AS days_since_last_purchase,
    MAX(days_before)                                          AS customer_tenure_days,
    COUNT_IF(days_before < 30)                                AS purchase_frequency_30d,
    COUNT_IF(days_before < 90)                                AS purchase_frequency_90d,
    COUNT_IF(days_before < 180)                               AS purchase_frequency_180d,
    ROUND(SUM(order_value) / COUNT(*), 4)                     AS avg_order_value,
    SUM(IFF(days_before < 90, order_value, 0))                AS total_spend_90d,
    SUM(order_value)                                          AS total_lifetime_value,
    -- GREATEST(..., 1): a customer with no recent orders gets 0, not a divide-by-zero.
    ROUND(SUM(IFF(days_before < 180, num_items, 0))
          / GREATEST(COUNT_IF(days_before < 180), 1), 4)      AS avg_basket_size_6m,
    -- 'unknown' is our own placeholder, not a ninth category.
    ROUND(COUNT(DISTINCT NULLIF(product_category, 'unknown')) / 8, 4) AS category_diversity_score,
    ROUND(COUNT_IF(channel = 'online') / COUNT(*), 4)         AS online_to_store_ratio
  FROM history
  GROUP BY customer_id, as_of_date
)
SELECT
  customer_id,
  as_of_date,
  days_since_last_purchase::FLOAT AS days_since_last_purchase,
  customer_tenure_days::FLOAT     AS customer_tenure_days,
  purchase_frequency_30d::FLOAT   AS purchase_frequency_30d,
  purchase_frequency_90d::FLOAT   AS purchase_frequency_90d,
  purchase_frequency_180d::FLOAT  AS purchase_frequency_180d,
  avg_order_value::FLOAT          AS avg_order_value,
  total_spend_90d::FLOAT          AS total_spend_90d,
  total_lifetime_value::FLOAT     AS total_lifetime_value,
  avg_basket_size_6m::FLOAT       AS avg_basket_size_6m,
  category_diversity_score::FLOAT AS category_diversity_score,
  online_to_store_ratio::FLOAT    AS online_to_store_ratio,
  CASE WHEN total_lifetime_value < 500  THEN 'Bronze'
       WHEN total_lifetime_value < 2000 THEN 'Silver'
       WHEN total_lifetime_value < 5000 THEN 'Gold'
       ELSE 'Platinum' END        AS loyalty_tier,
  -- Rule-based risk score: the recency rule the model has to beat. Not a model input.
  (CASE
     WHEN days_since_last_purchase > 60 AND purchase_frequency_30d = 0
       THEN 0.7 + 0.3 * LEAST((days_since_last_purchase - 60) / 305, 1)
     WHEN days_since_last_purchase > 30
       THEN 0.4 + 0.3 * LEAST((days_since_last_purchase - 30) / 30, 1)
     ELSE 0.4 * days_since_last_purchase / 30
   END)::FLOAT                    AS churn_risk_score
FROM rfm;

-- 1 = no purchase in the 90 days after the as-of date. Only dates whose outcome window
-- has finished get labels, so an unfinished window can't be mistaken for churn.
CREATE OR REPLACE VIEW CHURN_LABELS AS
SELECT
  f.customer_id,
  f.as_of_date,
  IFF(COUNT(t.transaction_id) = 0, 1, 0) AS churn_label
FROM CUSTOMER_FEATURES f
JOIN AS_OF_DATES d
  ON d.as_of_date = f.as_of_date AND d.outcome_end IS NOT NULL
LEFT JOIN NORTHSTAR_DEV.PROCESSED.TRANSACTIONS t
  ON t.customer_id = f.customer_id
 AND t.purchase_date > d.as_of_date
 AND t.purchase_date <= d.outcome_end
GROUP BY f.customer_id, f.as_of_date;

-- Expect 9,999 customers and a 22.0% churn rate at 2026-04-01 (the AWS run).
SELECT f.as_of_date, COUNT(*) AS customers, ROUND(AVG(l.churn_label), 4) AS churn_rate,
       COUNT(DISTINCT f.loyalty_tier) AS tiers
FROM CUSTOMER_FEATURES f
LEFT JOIN CHURN_LABELS l USING (customer_id, as_of_date)
GROUP BY f.as_of_date
ORDER BY f.as_of_date;
