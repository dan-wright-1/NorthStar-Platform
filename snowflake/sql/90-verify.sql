-- Acceptance checks for data access, features and the model gate. Read-only. Every row should start with PASS.
--   snow sql -c northstar -f snowflake/sql/90-verify.sql
--
-- USE SECONDARY ROLES NONE matters: by default a session can also use every other role the
-- user holds, so a denial test would be run with SYSADMIN's access and prove nothing.
--
-- Snowflake says "does not exist or not authorized" for both cases on purpose. The control
-- check (DATA_ENGINEER can read the same tables) shows the denials are real.

USE SECONDARY ROLES NONE;

-- Control: the tables exist and their owner can read them.
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_PIPELINE_WH;
SELECT IFF((SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW) = 163255
       AND (SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS) = 157627,
           'PASS', 'FAIL') || ': DATA_ENGINEER reads RAW (163,255) and PROCESSED (157,627)' AS control_check;

-- Features match the AWS run on customers and churn rate, with no future data.
SELECT IFF(COUNT(*) = 9999 AND ROUND(AVG(l.churn_label), 3) = 0.220
           AND MIN(f.days_since_last_purchase) >= 0 AND COUNT(DISTINCT f.loyalty_tier) = 4,
           'PASS', 'FAIL') || ': 9,999 customers, 22.0% churn, 4 tiers, nothing after the cutoff' AS features_check
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f
JOIN NORTHSTAR_DEV.FEATURES.CHURN_LABELS l USING (customer_id, as_of_date)
WHERE f.as_of_date = '2026-04-01';

-- ML_ENGINEER can read features...
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DEV_WH;
SELECT IFF(COUNT(*) > 0, 'PASS', 'FAIL') || ': ML_ENGINEER reads FEATURES' AS ml_features_check
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES;

-- ...but not the customer-level purchase history behind them.
EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW';
  RETURN 'FAIL: ML_ENGINEER could read RAW';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ML_ENGINEER denied on RAW: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS';
  RETURN 'FAIL: ML_ENGINEER could read PROCESSED';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ML_ENGINEER denied on PROCESSED: ' || SQLERRM;
END;
$$;

-- The trainer cannot change what runs in production. (Only meaningful once a model is promoted.)
EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'ALTER MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION SET COMMENT = ''changed by trainer''';
  RETURN 'FAIL: ML_ENGINEER changed the production model';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ML_ENGINEER denied on the production model: ' || SQLERRM;
END;
$$;

-- Marketing sees its list and nothing behind it.
USE ROLE MARKETING;
EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST';
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.CHURN_SCORES';
  RETURN 'FAIL: MARKETING could read all scores';
EXCEPTION
  WHEN OTHER THEN RETURN IFF(CONTAINS(SQLERRM, 'CHURN_SCORES'), 'PASS', 'FAIL') || ': MARKETING reads its list, denied on the rest: ' || SQLERRM;
END;
$$;
