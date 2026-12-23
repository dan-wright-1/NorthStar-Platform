-- The queries from docs/checking-guide.md, in the same order, with the result each one
-- should give. Read-only up to step 8, which is commented out because it promotes the model.
--
-- How to run, in Snowsight, as ACCOUNTADMIN:
--   Run one step at a time: select its lines and press Ctrl+Enter. Run All shows only the
--   last result, so it would hide every check but one.
-- Step 1 needs ACCOUNTADMIN. Every other step switches to the role it checks.
-- Steps 4, 5 and 6 also use 92, 90 and 91; open those scripts when you get there.
--
-- USE SECONDARY ROLES NONE limits the session to the role you switched to, so a denial
-- is real. The last line turns your other roles back on.


------------------------------------------------------------------------------
-- 1. Cost guardrails (11-resource-monitors.sql)
------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;

-- Expect NORTHSTAR_ACCOUNT_RM (20, MONTHLY, level empty: not attached)
-- and NORTHSTAR_BI_RM (5, WEEKLY, level WAREHOUSE).
-- Any other monitor came from the badge labs. If its level is ACCOUNT, tell Claude.
SHOW RESOURCE MONITORS;

-- Expect BI, DS, ELT and SERVICE: X-Small, suspended, auto_suspend 60.
-- NORTHSTAR_BI_WH shows resource_monitor = NORTHSTAR_BI_RM.
SHOW WAREHOUSES LIKE 'NORTHSTAR%';


------------------------------------------------------------------------------
-- 2. Raw data and the contract gate (02, 03)
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;

-- Expect 163,255 raw rows, 157,627 clean rows, 96.6% kept.
SELECT (SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW)   AS raw_rows,
       (SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS) AS clean_rows,
       ROUND(100 * clean_rows / raw_rows, 1)                        AS pct_kept;

-- Expect 10 checks, each with 0 violations and passed = TRUE.
SELECT check_name, violations, passed
FROM NORTHSTAR_DEV.PROCESSED.CONTRACT_RESULTS
QUALIFY run_at = MAX(run_at) OVER ()
ORDER BY check_name;

-- Compare the two: raw is all strings with blanks and stray spaces; clean has real
-- dates and numbers.
SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 10;
SELECT * FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS LIMIT 10;

-- Tasks are owned by SYSADMIN, so list them as that role.
-- Expect TRANSFORM_AND_GATE_TASK and SCORE_CUSTOMERS_TASK, on NORTHSTAR_ELT_WH, suspended.
USE ROLE SYSADMIN;
SHOW TASKS IN DATABASE NORTHSTAR_DEV;


------------------------------------------------------------------------------
-- 3. Features (04, 05)
------------------------------------------------------------------------------
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;

-- Expect 2026-04-01: 9,999 customers, churn 0.220.
--        2026-06-30: 9,999 customers, churn empty (that outcome isn't known yet).
SELECT f.as_of_date, COUNT(*) AS customers, ROUND(AVG(l.churn_label), 3) AS churn_rate
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f
LEFT JOIN NORTHSTAR_DEV.FEATURES.CHURN_LABELS l USING (customer_id, as_of_date)
GROUP BY f.as_of_date
ORDER BY f.as_of_date;


------------------------------------------------------------------------------
-- 4. The model (06). For the full review, run 92-model-review.sql block by block.
------------------------------------------------------------------------------
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;

-- Expect V20261223_224142, gates passed, precision 0.71, recall 0.3227, AUC 0.7806,
-- recency rule AUC 0.7203.
SELECT model_version,
       gates_passed,
       metrics:precision_top10::FLOAT AS precision_top10,
       metrics:recall_top10::FLOAT    AS recall_top10,
       metrics:auc_roc::FLOAT         AS auc,
       metrics:baseline_auc::FLOAT    AS recency_rule_auc
FROM NORTHSTAR_DEV.ML.TRAINING_RUNS
QUALIFY ROW_NUMBER() OVER (ORDER BY run_at DESC) = 1;

-- Expect one version, V20261223_224142, with its metrics in the metadata column.
SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL;


------------------------------------------------------------------------------
-- 5. Who can see what (01). For the full set, run 90-verify.sql block by block:
--    expect 19 PASS and 1 SKIP.
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;

-- Expect an ERROR: Schema 'NORTHSTAR_DEV.RAW' does not exist or not authorized.
-- The trainer sees features only, never raw transactions. Step 2 showed the table exists.
SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 1;


------------------------------------------------------------------------------
-- 6. Service tools (09). For the full set, open 91-verify-service.sql and run from the
--    top through the $$; that ends its big block: expect 10 PASS lines. Then run its
--    three DELETE lines.
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE CS_AGENT;
USE WAREHOUSE NORTHSTAR_SERVICE_WH;

-- Expect JSON: status Shipped, carrier UPS, two items, total 179.97.
CALL NORTHSTAR_DEV.SERVICE.LOOKUP_ORDER('ORD-1234567');


------------------------------------------------------------------------------
-- 7. Reports for analysts (10)
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE ANALYST;
USE WAREHOUSE NORTHSTAR_BI_WH;

-- Expect 15 months, 2025-04 to 2026-06, adding up to 157,627 orders.
-- The first row is 2025-04: 9,835 orders and 1,675,892.60 in revenue.
SELECT * FROM NORTHSTAR_DEV.REPORTING.MONTHLY_REVENUE ORDER BY revenue_month;


------------------------------------------------------------------------------
-- 8. Approve the model, then score. This changes things, so it's commented out.
--    First run 08-promote-model.sql (check that SET version says V20261223_224142).
--    Then remove the -- at the start of the lines below and run them.
------------------------------------------------------------------------------
-- USE ROLE DATA_ENGINEER;
-- USE WAREHOUSE NORTHSTAR_ELT_WH;
-- CALL NORTHSTAR_DEV.ML.SCORE_CUSTOMERS();

-- Expect 1,000 customers on the list (the top 10%), none gone more than 180 days.
-- That's the first account's result; not yet confirmed in this one.
-- USE SECONDARY ROLES NONE;
-- USE ROLE MARKETING;
-- USE WAREHOUSE NORTHSTAR_BI_WH;
-- SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST;
-- SELECT * FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST ORDER BY contact_rank LIMIT 20;


------------------------------------------------------------------------------
-- Done: turn your other roles back on.
------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES ALL;
