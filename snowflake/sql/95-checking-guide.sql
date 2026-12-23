-- Checking guide: a walkthrough of the NorthStar platform as it stands, in the order the data moves.
-- Each step says what you're looking at, runs a query, and shows the result in a comment.
-- The expected results are from runs in the badges account (IFYVIIU-XZB26474) on
-- 2026-12-23, except where a step says otherwise. Read-only up to step 8, which is
-- commented out because it promotes the model.
--
-- Before you start:
--   * Sign in to the badges account and open this file in the NorthStar Git workspace
--     (branch main). Use the ACCOUNTADMIN role: it holds SYSADMIN, which holds every
--     NorthStar role, so you can switch to any of them with USE ROLE.
--   * Run one step at a time: select its lines and press Ctrl+Enter. Snowsight shows only
--     the last result when you choose Run All, so that would hide every check but one.
--   * Several steps run USE SECONDARY ROLES NONE, so the session has only the role you
--     switched to, not all your roles at once. Without it, a denial test proves nothing.
--     The last lines of this file turn your other roles back on.
--   * Steps 4, 5 and 6 point to the full check scripts (92, 90, 91). Open those when you
--     get there.
-- If a result doesn't match, note the step and what you saw, and tell Claude.


------------------------------------------------------------------------------
-- 1. Cost guardrails (11-resource-monitors.sql)
--
-- The spending caps were made before any data was loaded. Creating a monitor doesn't
-- choose its level; attaching it does. ALTER WAREHOUSE ... SET RESOURCE_MONITOR makes it a
-- warehouse monitor. ALTER ACCOUNT SET RESOURCE_MONITOR makes it an account monitor.
-- Only ACCOUNTADMIN can see monitors, so Claude couldn't check this step; the expected
-- values come from the script.
------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;

-- Expect these two:
--   NORTHSTAR_ACCOUNT_RM   20   MONTHLY   level empty (not attached, so it caps nothing yet)
--   NORTHSTAR_BI_RM         5   WEEKLY    level WAREHOUSE
-- Any other monitor came from the badge labs. If one has level ACCOUNT, the account
-- already has an account-wide cap: tell Claude.
SHOW RESOURCE MONITORS;

-- Expect four: NORTHSTAR_BI_WH, _DS_WH, _ELT_WH and _SERVICE_WH. All X-Small, suspended,
-- auto_suspend 60. NORTHSTAR_BI_WH shows resource_monitor = NORTHSTAR_BI_RM.
-- The TB_* warehouses belong to the badge labs and weren't touched.
SHOW WAREHOUSES LIKE 'NORTHSTAR%';


------------------------------------------------------------------------------
-- 2. Raw data and the contract gate (02-seed-raw.sql, 03-transform-and-gate.sql)
--
-- The raw extract stays as delivered: all strings, with blanks, stray spaces and two date
-- formats. A cleaning step publishes rows only if all 10 contract checks pass.
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;

-- Expect 163,255 raw rows, 157,627 clean rows, 96.6% kept.
-- Only two rules remove rows:
--   163,255  raw extract
--   -3,265   no customer ID (a purchase that can't be tied to a customer is no use to
--            a churn model)
--   -2,363   a repeat of a transaction ID already kept (one row per transaction)
--   157,627  clean
-- Everything else is repaired, not dropped: blank order values and item counts get the
-- median (6,400 kept rows had no order value), other blanks become 'unknown', IDs are
-- trimmed, and both date formats become real dates.
-- These are the AWS Glue job's rules, and every count matches the AWS Lab 2 data contract
-- in the course repo, as do the order value min, median and max: 15.00, 141.75 and 620.00.
SELECT (SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW)   AS raw_rows,
       (SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS) AS clean_rows,
       ROUND(100 * clean_rows / raw_rows, 1)                        AS pct_kept;

-- Expect 10 checks, from "01 no nulls in any column" to "10 at least 95% of raw rows
-- survive", each with 0 violations and passed = TRUE. Check 10 guards the count above: if
-- a future extract lost more than 5% of its rows, the gate would publish nothing.
SELECT check_name, violations, passed
FROM NORTHSTAR_DEV.PROCESSED.CONTRACT_RESULTS
QUALIFY run_at = MAX(run_at) OVER ()
ORDER BY check_name;

-- Compare the two. Raw is all strings, with blanks and stray spaces. In the clean table,
-- dates and amounts are real date and number types, and blanks show as 'unknown'.
SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 10;
SELECT * FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS LIMIT 10;

-- The weekly job. Tasks are owned by SYSADMIN, so list them as that role.
-- Expect TRANSFORM_AND_GATE_TASK and SCORE_CUSTOMERS_TASK, both on NORTHSTAR_ELT_WH, both
-- suspended. They're left off because the sample data never changes.
USE ROLE SYSADMIN;
SHOW TASKS IN DATABASE NORTHSTAR_DEV;


------------------------------------------------------------------------------
-- 3. Features (04-features.sql, 05-feature-store.sql)
--
-- One row per customer for each snapshot date. The model trains on April and scores
-- June. Labels exist only for April, because June's outcome isn't known yet.
-- In the UI: the Feature Store view CUSTOMER_CHURN_FEATURES V1 is in NORTHSTAR_DEV.FEATURES.
-- Snowsight shows it on its Feature Store page under AI & ML (menu names change between
-- releases).
------------------------------------------------------------------------------
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;

-- Expect 2026-04-01: 9,999 customers, churn 0.220 (the same as AWS).
--        2026-06-30: 9,999 customers, churn empty.
SELECT f.as_of_date, COUNT(*) AS customers, ROUND(AVG(l.churn_label), 3) AS churn_rate
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f
LEFT JOIN NORTHSTAR_DEV.FEATURES.CHURN_LABELS l USING (customer_id, as_of_date)
GROUP BY f.as_of_date
ORDER BY f.as_of_date;


------------------------------------------------------------------------------
-- 4. The model (06-train.sql)
--
-- A trained candidate in the model registry. It isn't in production: only
-- MODEL_APPROVER can promote it (08). In the UI, CHURN_MODEL in NORTHSTAR_DEV.ML is on
-- Snowsight's Models page under AI & ML, with its metrics attached.
--
-- For the full review, open 92-model-review.sql and run blocks 1 to 7 one at a time.
-- Things to look for there:
--   Block 2, by tier: when everyone shares one list, Bronze churners are found far more
--            often than Gold ones (recall 0.42 vs 0.13). Platinum is flagged as too small
--            to judge.
--   Block 3, leakage: 0 purchases after the cutoff, 0 duplicate customers.
--   Block 4, drift (PSI): CUSTOMER_TENURE_DAYS is 4.3. That's expected, not a problem:
--            the June snapshot is three months later for everyone.
--   Blocks 6-7: the list without customers gone more than 180 days (your rule, 2026-12-11).
------------------------------------------------------------------------------
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;

-- Expect V20261223_224142, gates passed, precision 0.71 (213 of the top 300 really left),
-- recall 0.3227, AUC 0.7806, against 0.7203 for the simple recency rule it has to beat.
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
-- 5. Who can see what (01-foundation.sql)
--
-- Each role reaches only its own warehouse and data. Try one denial yourself, then run
-- the full set: open 90-verify.sql and run it block by block from the top. Each check
-- returns one row starting with PASS, FAIL or SKIP. Expect 19 PASS and 1 SKIP. The SKIP is
-- the contact-list check, which can't run until a model is promoted (step 8).
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;

-- Expect an ERROR: Schema 'NORTHSTAR_DEV.RAW' does not exist or not authorized.
-- The trainer works from features only, never raw customer transactions. Snowflake gives
-- the same message for a missing object and a hidden one, on purpose; step 2 showed the
-- table exists.
SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 1;


------------------------------------------------------------------------------
-- 6. Service tools and the credit cap (09-service-tools.sql)
--
-- The tools the service agent will call. CS_AGENT can call the procedures but can't read
-- or write any table. The $50 cap per customer over 30 days is enforced inside the
-- procedure, against a ledger.
--
-- For the full set, open 91-verify-service.sql. Select from the top through the $$; that
-- ends the big block, and run the selection. Don't use Run All: the script ends by
-- emptying the test tables, so the last result is only a row count. Expect 10 PASS lines,
-- including "split credit, second $40 refused (AWS allowed it)", the gap this version
-- closes. Then run its three DELETE lines to empty the test tables again.
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE CS_AGENT;
USE WAREHOUSE NORTHSTAR_SERVICE_WH;

-- Expect JSON: status Shipped, carrier UPS, two items, total 179.97. The service orders
-- are sample data from the course's agent lab, not the transactions table.
CALL NORTHSTAR_DEV.SERVICE.LOOKUP_ORDER('ORD-1234567');


------------------------------------------------------------------------------
-- 7. Reports for analysts (10-reporting.sql)
--
-- Totals for analysts, on the BI warehouse. Analysts can't see customer-level data.
------------------------------------------------------------------------------
USE SECONDARY ROLES NONE;
USE ROLE ANALYST;
USE WAREHOUSE NORTHSTAR_BI_WH;

-- Expect 15 months, 2025-04 to 2026-06, adding up to 157,627 orders.
-- The first row is 2025-04: 9,835 orders and 1,675,892.60 in revenue.
SELECT * FROM NORTHSTAR_DEV.REPORTING.MONTHLY_REVENUE ORDER BY revenue_month;


------------------------------------------------------------------------------
-- 8. Approve the model, then score (when you're ready)
--
-- The one step that changes something, so it's commented out. Do it only if you're happy
-- with step 4.
--   1. Open 08-promote-model.sql, check that SET version says V20261223_224142, and run
--      it with Run All. Expect the last result to list one version in
--      CHURN_MODEL_PRODUCTION. To undo it, see the rollback notes at the top of 08.
--   2. Remove the -- at the start of the lines below and run them.
-- Expect 1,000 customers on the list (the top 10%), none gone more than 180 days. These
-- numbers come from the first account: with the same model metrics, 9,999 were scored,
-- 716 were marked lapsed and 1,000 were listed. They aren't confirmed in this account yet.
-- Afterwards, rerun the contact-list check in 90-verify.sql: it should change from SKIP to PASS.
------------------------------------------------------------------------------
-- Score the June snapshot.
-- USE ROLE DATA_ENGINEER;
-- USE WAREHOUSE NORTHSTAR_ELT_WH;
-- CALL NORTHSTAR_DEV.ML.SCORE_CUSTOMERS();

-- Look at the list the way marketing sees it.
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
