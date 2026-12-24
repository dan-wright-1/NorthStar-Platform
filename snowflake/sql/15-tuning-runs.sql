-- Lab 4: tracked tuning runs, the Snowflake version of the AWS lab's MLflow runs.
--   snow sql -c northstar -f snowflake/sql/15-tuning-runs.sql -D "commit=$(git rev-parse HEAD)"
-- Run 06-train.sql first, so TRAIN_CHURN_MODEL takes the tuning settings.
--
-- The AWS lab asked for at least three hyperparameter combinations, tracked with their
-- metrics. These are the same three the AWS run tried (docs/lab_4/lab4-mlflow-runs.txt in the
-- course repo), plus the production settings, so all four sit side by side in one place.
--
-- Each run trains on the same Feature Store data and split as 06, then logs its settings and
-- metrics to the experiment NORTHSTAR_CHURN_TUNING. Nothing is registered and nothing goes in
-- TRAINING_RUNS: a tuning run is for comparing, not for promoting. To try a winner for real,
-- change the defaults in 06 and let CI build it.
--
-- Run names must be SQL identifiers (letters, digits, underscores) and new: a second run
-- with the same name is refused. Snowsight shows the experiment under AI & ML > Experiments,
-- with a side-by-side comparison of the runs.
--
-- Cost: four trainings of about 30 seconds each on the XSMALL DS warehouse.

-- The schema is SYSADMIN's, so SYSADMIN lets the training role create the experiment.
USE ROLE SYSADMIN;
GRANT CREATE EXPERIMENT ON SCHEMA NORTHSTAR_DEV.ML TO ROLE ML_ENGINEER;

USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

--                     commit           depth  eta    run name
CALL TRAIN_CHURN_MODEL('<% commit %>',  6,     0.10,  'DEPTH6_ETA_0_10');
CALL TRAIN_CHURN_MODEL('<% commit %>',  4,     0.05,  'DEPTH4_ETA_0_05');
CALL TRAIN_CHURN_MODEL('<% commit %>',  8,     0.20,  'DEPTH8_ETA_0_20');
CALL TRAIN_CHURN_MODEL('<% commit %>',  4,     0.10,  'DEPTH4_ETA_0_10_PRODUCTION');

-- The comparison. SHOW RUNS gives each run's metrics as JSON; the SELECT lays out the ones
-- the gates use. The settings are in the run names, and in full in SHOW RUN PARAMETERS below.
SHOW RUNS IN EXPERIMENT NORTHSTAR_CHURN_TUNING;
SELECT "name"                                                  AS run_name,
       PARSE_JSON("metadata"):metrics:auc_roc:value::FLOAT          AS auc_roc,
       PARSE_JSON("metadata"):metrics:auc_vs_baseline:value::FLOAT  AS auc_vs_baseline,
       PARSE_JSON("metadata"):metrics:precision_top10:value::FLOAT  AS precision_top10,
       PARSE_JSON("metadata"):metrics:recall_top10:value::FLOAT     AS recall_top10,
       PARSE_JSON("metadata"):metrics:lift_ci_low:value::FLOAT      AS lift_ci_low,
       PARSE_JSON("metadata"):metrics:gates_passed:value::FLOAT = 1 AS gates_passed
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
ORDER BY auc_roc DESC;

-- Every setting of one run (swap in any run name above).
SHOW RUN PARAMETERS IN EXPERIMENT NORTHSTAR_CHURN_TUNING RUN DEPTH6_ETA_0_10;
