-- Review a candidate churn model before approving it. Read-only: promotes nothing.
-- In Snowsight: paste into a SQL worksheet and run one block at a time (Ctrl+Enter).
--   Or: snow sql -c northstar -f snowflake/sql/92-model-review.sql
-- To approve afterwards: 08-promote-model.sql.

USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DEV_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

-- 1. Did the newest candidate pass its gates? All measured on 3,000 customers it never saw.
--    Gates: precision >= 0.50, recall >= 0.25, and the whole lift interval above zero.
SELECT
  model_version,
  gates_passed,
  metrics:precision_top10::FLOAT AS precision_top10,   -- of the customers contacted, how many really left
  metrics:recall_top10::FLOAT    AS recall_top10,      -- of everyone who left, how many made the list
  metrics:auc_roc::FLOAT         AS auc,               -- ranking quality: 0.5 is a coin flip, 1.0 is perfect
  metrics:baseline_auc::FLOAT    AS recency_rule_auc,  -- the simple model it has to beat
  metrics:lift_ci_low::FLOAT     AS lift_low,
  metrics:lift_ci_high::FLOAT    AS lift_high,
  metrics:positive_rate_val::FLOAT AS churn_rate       -- precision you would get picking at random
FROM TRAINING_RUNS
QUALIFY ROW_NUMBER() OVER (ORDER BY run_at DESC) = 1;

-- 2. Who does it serve badly? One row per loyalty tier.
--    recall_one_list: churners caught when every tier competes for one top-10% list.
SELECT
  t.key                                   AS loyalty_tier,
  t.value:n::INT                          AS customers,
  t.value:n_pos::INT                      AS churners,
  t.value:auc::FLOAT                      AS auc,
  t.value:recall_top10_global::FLOAT      AS recall_one_list,
  t.value:recall_top10_within::FLOAT      AS recall_own_tier_list,
  t.value:too_small::BOOLEAN              AS too_few_to_judge
FROM (SELECT slices FROM TRAINING_RUNS QUALIFY ROW_NUMBER() OVER (ORDER BY run_at DESC) = 1) r,
     LATERAL FLATTEN(INPUT => r.slices:tiers) t
ORDER BY auc;

-- 3. Is it learning from the future? Both counts must be zero.
SELECT
  COUNT_IF(days_since_last_purchase < 0)       AS purchases_after_cutoff,
  COUNT(*) - COUNT(DISTINCT customer_id)       AS duplicate_customers,
  COUNT(*)                                     AS customers,
  ROUND(AVG(churn_label), 4)                   AS churn_rate
FROM CHURN_TRAINING_SET;

-- 4. Does today's data still look like the training data? PSI per feature:
--    under 0.1 is stable, 0.1 to 0.2 is worth a look, over 0.2 is drift.
WITH long AS (
  SELECT as_of_date, feature, value
  FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES
  UNPIVOT (value FOR feature IN (
    days_since_last_purchase, customer_tenure_days, purchase_frequency_30d, purchase_frequency_90d,
    purchase_frequency_180d, avg_order_value, total_spend_90d, total_lifetime_value,
    avg_basket_size_6m, category_diversity_score, online_to_store_ratio))
),
edges AS (   -- ten equal-sized buckets, cut on the training snapshot
  SELECT feature, ARRAY_AGG(DISTINCT edge) AS cuts
  FROM (
    SELECT feature, MAX(value) AS edge
    FROM (SELECT feature, value, NTILE(10) OVER (PARTITION BY feature ORDER BY value) AS b
          FROM long WHERE as_of_date = '2026-04-01')
    WHERE b < 10 GROUP BY feature, b)
  GROUP BY feature
),
shares AS (
  SELECT feature, bucket,
         COUNT_IF(as_of_date = '2026-04-01') / 9999 AS train_share,
         COUNT_IF(as_of_date > '2026-04-01') / NULLIF(SUM(COUNT_IF(as_of_date > '2026-04-01')) OVER (PARTITION BY feature), 0) AS now_share
  FROM (SELECT l.feature, l.as_of_date,
               ARRAY_SIZE(FILTER(e.cuts, c -> c::FLOAT < l.value)) AS bucket
        FROM long l JOIN edges e USING (feature))
  GROUP BY feature, bucket
)
SELECT feature,
       ROUND(SUM((GREATEST(now_share, 0.0001) - GREATEST(train_share, 0.0001))
                 * LN(GREATEST(now_share, 0.0001) / GREATEST(train_share, 0.0001))), 3) AS psi
FROM shares GROUP BY feature ORDER BY psi DESC;

-- 5. What would this week's list look like? A preview from the candidate: nothing is saved.
CREATE OR REPLACE TEMPORARY TABLE PREVIEW AS
SELECT customer_id, loyalty_tier, days_since_last_purchase, purchase_frequency_90d, total_lifetime_value,
       churn_risk_score AS recency_rule_score,
       MODEL(CHURN_MODEL, LAST)!PREDICT(
         days_since_last_purchase, customer_tenure_days, purchase_frequency_30d, purchase_frequency_90d,
         purchase_frequency_180d, avg_order_value, total_spend_90d, total_lifetime_value,
         avg_basket_size_6m, category_diversity_score, online_to_store_ratio):output_feature_0::FLOAT AS churn_score
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES
WHERE as_of_date = (SELECT MAX(as_of_date) FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES);

SELECT * FROM PREVIEW ORDER BY churn_score DESC LIMIT 20;

-- 6. How different is that list from just contacting whoever has been away longest?
SELECT COUNT(*) AS list_size,
       COUNT_IF(rule_rank <= 1000) AS also_on_the_recency_list,
       ROUND(MEDIAN(days_since_last_purchase)) AS median_days_away
FROM (SELECT *, ROW_NUMBER() OVER (ORDER BY churn_score DESC, customer_id) AS model_rank,
                ROW_NUMBER() OVER (ORDER BY recency_rule_score DESC, customer_id) AS rule_rank FROM PREVIEW)
WHERE model_rank <= 1000;

SELECT loyalty_tier, COUNT(*) AS customers, COUNT_IF(model_rank <= 1000) AS on_the_list,
       ROUND(100 * on_the_list / customers, 1) AS pct_contacted
FROM (SELECT *, ROW_NUMBER() OVER (ORDER BY churn_score DESC, customer_id) AS model_rank FROM PREVIEW)
GROUP BY loyalty_tier ORDER BY pct_contacted DESC;

-- 7. And if customers already gone more than 180 days were left off?
SELECT COUNT(*) AS list_size,
       COUNT_IF(rule_rank <= 1000) AS also_on_the_recency_list,
       ROUND(MEDIAN(days_since_last_purchase)) AS median_days_away
FROM (SELECT *, ROW_NUMBER() OVER (ORDER BY churn_score DESC, customer_id) AS model_rank,
                ROW_NUMBER() OVER (ORDER BY days_since_last_purchase DESC, customer_id) AS rule_rank
      FROM PREVIEW WHERE days_since_last_purchase <= 180)
WHERE model_rank <= 1000;
