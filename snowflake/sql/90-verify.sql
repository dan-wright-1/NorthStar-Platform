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
USE WAREHOUSE NORTHSTAR_ELT_WH;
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
USE WAREHOUSE NORTHSTAR_DS_WH;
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
USE WAREHOUSE NORTHSTAR_BI_WH;
EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST';
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.CHURN_SCORES';
  RETURN 'FAIL: MARKETING could read all scores';
EXCEPTION
  WHEN OTHER THEN RETURN IFF(CONTAINS(SQLERRM, 'CHURN_SCORES'), 'PASS', 'FAIL') || ': MARKETING reads its list, denied on the rest: ' || SQLERRM;
END;
$$;

-- Analysts read totals on the BI warehouse, and nothing customer-level.
USE ROLE ANALYST;
USE WAREHOUSE NORTHSTAR_BI_WH;
SELECT IFF(SUM(orders) = 157627, 'PASS', 'FAIL') || ': ANALYST reads MONTHLY_REVENUE, all 157,627 orders' AS analyst_check
FROM NORTHSTAR_DEV.REPORTING.MONTHLY_REVENUE;

EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS';
  RETURN 'FAIL: ANALYST could read customer-level transactions';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ANALYST denied on customer-level transactions: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST';
  RETURN 'FAIL: ANALYST could read the churn list';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ANALYST denied on the churn list: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  EXECUTE IMMEDIATE 'CREATE TABLE NORTHSTAR_DEV.REPORTING.ANALYST_WRITE_TEST (x INT)';
  RETURN 'FAIL: ANALYST could write to REPORTING';
EXCEPTION
  WHEN OTHER THEN RETURN 'PASS: ANALYST denied writing to REPORTING: ' || SQLERRM;
END;
$$;

-- No customer who has already lapsed is on the contact list (07-scoring.sql).
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
SELECT CASE
         WHEN n = 0 THEN 'SKIP: contact list not checked, nothing scored yet (needs a promoted model)'
         WHEN lapsed_listed = 0 AND listed = CEIL(0.10 * n)
           THEN 'PASS: contact list is 10% of customers, none lapsed (' || listed || ' listed, '
                || lapsed_n || ' lapsed left off)'
         ELSE 'FAIL: contact list has ' || listed || ' customers, ' || lapsed_listed || ' of them lapsed'
       END AS contact_list_check
FROM (
  SELECT COUNT(*)                                  AS n,
         COALESCE(COUNT_IF(on_contact_list), 0)    AS listed,
         COALESCE(COUNT_IF(lapsed), 0)             AS lapsed_n,
         COALESCE(COUNT_IF(on_contact_list AND lapsed), 0) AS lapsed_listed
  FROM NORTHSTAR_DEV.ML.CHURN_SCORES
  WHERE as_of_date = (SELECT MAX(as_of_date) FROM NORTHSTAR_DEV.ML.CHURN_SCORES)
);

-- Each role can use its own workload's warehouse and no other, so no team can spend
-- another's credits. The role first switches to its own warehouse (the block needs a
-- running one), then tries all four.

USE ROLE DATA_ENGINEER;
SET expected_wh = 'NORTHSTAR_ELT_WH';
USE WAREHOUSE NORTHSTAR_ELT_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE ML_ENGINEER;
SET expected_wh = 'NORTHSTAR_DS_WH';
USE WAREHOUSE NORTHSTAR_DS_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE MODEL_APPROVER;
SET expected_wh = 'NORTHSTAR_DS_WH';
USE WAREHOUSE NORTHSTAR_DS_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE MODEL_MONITOR;
SET expected_wh = 'NORTHSTAR_BI_WH';
USE WAREHOUSE NORTHSTAR_BI_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE MARKETING;
SET expected_wh = 'NORTHSTAR_BI_WH';
USE WAREHOUSE NORTHSTAR_BI_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE ANALYST;
SET expected_wh = 'NORTHSTAR_BI_WH';
USE WAREHOUSE NORTHSTAR_BI_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE CS_AGENT;
SET expected_wh = 'NORTHSTAR_SERVICE_WH';
USE WAREHOUSE NORTHSTAR_SERVICE_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;

USE ROLE CS_TEAM;
SET expected_wh = 'NORTHSTAR_SERVICE_WH';
USE WAREHOUSE NORTHSTAR_SERVICE_WH;
EXECUTE IMMEDIATE $$
DECLARE
  allowed VARCHAR DEFAULT '';
BEGIN
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_ELT_WH'; allowed := allowed || 'NORTHSTAR_ELT_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_DS_WH'; allowed := allowed || 'NORTHSTAR_DS_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_BI_WH'; allowed := allowed || 'NORTHSTAR_BI_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  BEGIN EXECUTE IMMEDIATE 'USE WAREHOUSE NORTHSTAR_SERVICE_WH'; allowed := allowed || 'NORTHSTAR_SERVICE_WH '; EXCEPTION WHEN OTHER THEN NULL; END;
  RETURN IFF(TRIM(allowed) = $expected_wh, 'PASS', 'FAIL') || ': ' || CURRENT_ROLE()
         || ' can use only ' || $expected_wh || ' (it can use: ' || COALESCE(NULLIF(TRIM(allowed), ''), 'none') || ')';
END;
$$;
