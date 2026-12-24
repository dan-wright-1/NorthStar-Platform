-- Lab 4: the weekly retrain, as a scheduled task. Created suspended.
--   snow sql -c northstar -f snowflake/sql/14-retrain-task.sql
--
-- What it does: every Monday at 2 AM Eastern it trains a new candidate on whatever labels
-- CHURN_LABELS holds by then, with the same code and gates as 06-train.sql.
-- What it never does: promote. A scheduled candidate is a candidate like any other, and only
-- MODEL_APPROVER can put one in production (08-promote-model.sql). Scoring at 6 AM keeps
-- using the production model whatever this task registers.
--
-- Why it is suspended: the sample data never changes, so every run would train the same
-- model again and add an identical candidate. Turn it on with ALTER TASK ... RESUME once new
-- data arrives each week. The other two tasks (03, 07) are suspended for the same reason.
--
-- The order on a Monday, once all three are resumed:
--   Sun 10 PM  TRANSFORM_AND_GATE_TASK  new data in, cleaned, checked     (03)
--   Mon  2 AM  RETRAIN_CHURN_MODEL_TASK a new candidate, gates applied     (this file)
--   Mon  6 AM  SCORE_CUSTOMERS_TASK     the list, from the PRODUCTION model (07)

USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

-- The task calls this procedure, not TRAIN_CHURN_MODEL directly, for two reasons.
--
-- 1. Whose rights. Tasks are owned by SYSADMIN, because it holds EXECUTE TASK
--    (00-cli-user.sql). TRAIN_CHURN_MODEL runs with its caller's rights, so called straight
--    from the task it would run as SYSADMIN, and the training table it rewrites would end up
--    owned by SYSADMIN, which ML_ENGINEER (and so CI) could no longer rewrite. This
--    procedure runs with its OWNER's rights, ML_ENGINEER's, and the training call inside it
--    does too. The same pattern as SCORE_CUSTOMERS in 07.
--
-- 2. Lineage. Every model records the commit of the code that trained it. A schedule has
--    no commit of its own, so this passes on the commit of the latest training run: that
--    run uploaded the code on @CODE and created TRAIN_CHURN_MODEL, and nothing else changes
--    them. (Known gap: a 06 run that uploads code and then errors before recording its run
--    would leave the newest code under the previous commit. Training errors are rare and
--    show in TASK_HISTORY.)
CREATE OR REPLACE PROCEDURE RETRAIN_CHURN_MODEL()
  RETURNS VARIANT
  LANGUAGE SQL
  COMMENT = 'Weekly retrain: trains and registers a candidate with the current code. Never promotes.'
  EXECUTE AS OWNER
AS
$$
DECLARE
  v_commit  VARCHAR;
  v_result  VARIANT;
  v_version VARCHAR;
  no_earlier_run EXCEPTION (-20020, 'No earlier training run, so no commit is known for the code on @CODE. Run 06-train.sql once first.');
BEGIN
  -- The commit of the newest run that recorded one.
  SELECT MAX_BY(commit_sha, run_at) INTO :v_commit
  FROM NORTHSTAR_DEV.ML.TRAINING_RUNS
  WHERE commit_sha IS NOT NULL;
  IF (v_commit IS NULL) THEN
    RAISE no_earlier_run;
  END IF;

  -- Train. If a gate fails, nothing is registered and the run is still recorded.
  CALL NORTHSTAR_DEV.ML.TRAIN_CHURN_MODEL(:v_commit) INTO :v_result;

  -- Say where the candidate came from, so the approver can tell it from a CI candidate.
  v_version := v_result:version::VARCHAR;
  IF (v_version IS NOT NULL) THEN
    EXECUTE IMMEDIATE 'ALTER MODEL NORTHSTAR_DEV.ML.CHURN_MODEL MODIFY VERSION ' || v_version ||
      ' SET COMMENT = ''Candidate from the weekly retrain task. Not in production until MODEL_APPROVER promotes it.''';
  END IF;

  RETURN v_result;
END;
$$;

-- Monday 2 AM Eastern, on the data-science warehouse (XSMALL, suspends after 60 seconds).
-- Two failures in a row suspend the task, so a broken run can't keep spending every week.
-- CREATE TASK always starts a task suspended.
USE ROLE SYSADMIN;
CREATE TASK IF NOT EXISTS RETRAIN_CHURN_MODEL_TASK
  WAREHOUSE = NORTHSTAR_DS_WH
  SCHEDULE = 'USING CRON 0 2 * * MON America/New_York'
  SUSPEND_TASK_AFTER_NUM_FAILURES = 2
  COMMENT = 'Weekly retrain: registers a candidate only. Promotion stays with MODEL_APPROVER.'
AS
  CALL NORTHSTAR_DEV.ML.RETRAIN_CHURN_MODEL();

-- Check: expect three tasks, all suspended.
SHOW TASKS IN DATABASE NORTHSTAR_DEV;

-- To try one run now without resuming it (one more candidate; about a minute of XSMALL):
--   EXECUTE TASK NORTHSTAR_DEV.ML.RETRAIN_CHURN_MODEL_TASK;
-- and then, a minute later:
--   SELECT name, state, error_message, scheduled_time, completed_time
--   FROM TABLE(NORTHSTAR_DEV.INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'RETRAIN_CHURN_MODEL_TASK'))
--   ORDER BY scheduled_time DESC LIMIT 1;


-- ── Design only, not built: retraining when performance drops ───────────────────────────
--
-- The weekly schedule is the floor. A performance trigger would start the same task early
-- (EXECUTE TASK) when the model looks worse than when it was approved. It would still only
-- produce a candidate: a human approves every change to production.
--
-- What it would watch, weekly, after TRANSFORM_AND_GATE_TASK:
--   1. Real AUC and precision. A churn label needs 90 days of outcome (04-features.sql), so
--      each week the scores from 13 weeks ago can be checked against who really bought again.
--      Retrain when that AUC is below 0.7306 (the champion's 0.7806 minus 0.05) two weeks in a
--      row, or when precision in the top 10% falls below the 0.50 gate. The recency-only
--      baseline scores 0.7203, so 0.7306 is where the model has lost most of its edge.
--   2. Feature drift. Compare this week's CUSTOMER_FEATURES with the rows the production
--      model was trained on (CHURN_TRAINING_SET at the time recorded in its lineage). A
--      population stability index above 0.2 on recency, frequency or spend, retrain.
--   3. Label rate. If the churn rate of the newest labelled week leaves 15-30%, the band
--      test_data.py already checks, retrain and look at the data.
--
-- How: a small monitoring procedure and task writing one row per check per week, and a
-- second step that calls EXECUTE TASK RETRAIN_CHURN_MODEL_TASK when any check fails.
-- Snowflake's model monitors (CREATE MODEL MONITOR) compute drift and performance on a
-- schedule and would replace most of that hand-written SQL.
--
-- Why not built: the sample data never changes, so nothing could drift and no new outcomes
-- would arrive. There is nothing for a trigger to see yet.
