-- Weekly churn scoring: every customer, every Monday, into a table marketing can read.
--   snow sql -c northstar -f snowflake/sql/07-scoring.sql
--
-- Scoring runs as DATA_ENGINEER and only ever calls CHURN_MODEL_PRODUCTION, which only
-- MODEL_APPROVER can change (08-promote-model.sql). The role that trains models can't
-- change what gets scored, and until something is promoted the procedure refuses to run.

USE ROLE SYSADMIN;
GRANT USAGE, CREATE TABLE, CREATE VIEW, CREATE PROCEDURE
  ON SCHEMA NORTHSTAR_DEV.ML TO ROLE DATA_ENGINEER;

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_PIPELINE_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

CREATE TABLE IF NOT EXISTS CHURN_SCORES (
  as_of_date    DATE          NOT NULL,   -- scored on purchases up to and including this day
  customer_id   VARCHAR       NOT NULL,
  loyalty_tier  VARCHAR       NOT NULL,
  churn_score   FLOAT         NOT NULL,   -- for ranking. Not a probability: training reweights churners
  risk_rank     INTEGER       NOT NULL,   -- 1 = most likely to leave
  in_top_10_pct BOOLEAN       NOT NULL,   -- the contact list the model was evaluated on
  model_version VARCHAR       NOT NULL,
  scored_at     TIMESTAMP_LTZ NOT NULL
)
COMMENT = 'One row per customer per weekly scoring run';

CREATE OR REPLACE PROCEDURE SCORE_CUSTOMERS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  latest   DATE;
  version  VARCHAR;
  scored   INTEGER;
  no_model EXCEPTION (-20002, 'No approved model: ML.CHURN_MODEL_PRODUCTION does not exist. Promote a version first (08-promote-model.sql).');
BEGIN
  SHOW MODELS LIKE 'CHURN_MODEL_PRODUCTION' IN SCHEMA NORTHSTAR_DEV.ML;
  SELECT MAX("default_version_name") INTO :version FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (version IS NULL) THEN
    RAISE no_model;
  END IF;

  -- Take the newest snapshot the data supports, and compute its features.
  SELECT MAX(purchase_date) INTO :latest FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS;
  MERGE INTO NORTHSTAR_DEV.FEATURES.AS_OF_DATES t
    USING (SELECT :latest AS as_of_date) s ON t.as_of_date = s.as_of_date
    WHEN NOT MATCHED THEN INSERT (as_of_date, outcome_end, purpose) VALUES (s.as_of_date, NULL, 'score');
  ALTER DYNAMIC TABLE NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES REFRESH;

  -- Re-running a week replaces it rather than doubling it.
  BEGIN TRANSACTION;
  DELETE FROM CHURN_SCORES WHERE as_of_date = :latest;
  INSERT INTO CHURN_SCORES
    WITH scored AS (
      SELECT
        as_of_date, customer_id, loyalty_tier,
        MODEL(NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION)!PREDICT(
          days_since_last_purchase, customer_tenure_days,
          purchase_frequency_30d, purchase_frequency_90d, purchase_frequency_180d,
          avg_order_value, total_spend_90d, total_lifetime_value,
          avg_basket_size_6m, category_diversity_score, online_to_store_ratio
        ):output_feature_0::FLOAT AS churn_score
      FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES
      WHERE as_of_date = :latest
    )
    SELECT
      as_of_date, customer_id, loyalty_tier, churn_score,
      ROW_NUMBER() OVER (ORDER BY churn_score DESC, customer_id) AS risk_rank,
      risk_rank <= CEIL(0.10 * COUNT(*) OVER ())                 AS in_top_10_pct,
      :version, CURRENT_TIMESTAMP()
    FROM scored;
  COMMIT;

  SELECT COUNT(*) INTO :scored FROM CHURN_SCORES WHERE as_of_date = :latest;
  RETURN 'Scored ' || scored || ' customers as of ' || latest || ' with ' || version;
EXCEPTION
  WHEN OTHER THEN
    ROLLBACK;
    RAISE;
END;
$$;

-- What marketing sees: the latest week's contact list, and nothing else.
CREATE OR REPLACE SECURE VIEW WEEKLY_CHURN_LIST
  COMMENT = 'Customers to contact this week: the top 10% by churn risk'
AS
SELECT risk_rank, customer_id, loyalty_tier, ROUND(churn_score, 4) AS churn_score, as_of_date
FROM CHURN_SCORES
WHERE in_top_10_pct
  AND as_of_date = (SELECT MAX(as_of_date) FROM CHURN_SCORES);

-- Monday 6 AM Eastern. Created suspended: the sample data never changes, so every run
-- would give the same list. Turn it on with ALTER TASK ... RESUME.
-- SYSADMIN owns the task because it holds EXECUTE TASK (00-cli-user.sql). The procedure it
-- calls still runs with DATA_ENGINEER's rights, so the job itself gains no extra access.
USE ROLE SYSADMIN;
CREATE TASK IF NOT EXISTS SCORE_CUSTOMERS_TASK
  WAREHOUSE = NORTHSTAR_PIPELINE_WH
  SCHEDULE = 'USING CRON 0 6 * * MON America/New_York'
  COMMENT = 'Weekly churn scoring'
AS
  CALL NORTHSTAR_DEV.ML.SCORE_CUSTOMERS();

GRANT SELECT ON VIEW NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST TO ROLE MARKETING;
