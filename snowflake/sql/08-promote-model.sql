-- The human gate: promote one trained version to production.
--
-- How to run, in a Snowsight SQL worksheet:
--   1. Review the candidate first: 92-model-review.sql.
--   2. Put the version you approve on the SET line below.
--   3. Run All (Ctrl+Shift+Enter). The last result lists the production versions; the one
--      marked is_default_version = true is what weekly scoring will use.
-- From the CLI the same file works unchanged: snow sql -c northstar -f snowflake/sql/08-promote-model.sql
--
-- Why a copy and not an alias: setting an alias needs ownership of the model, and the
-- trainer owns the model it trains, so it could promote its own work. A production copy
-- owned by MODEL_APPROVER is something the trainer has no privilege on at all.
--
-- Running it again with an older version that is already in production makes that version
-- the default again: that is the rollback.
--
-- It refuses a version that isn't in CHURN_MODEL, one that missed its quality gates in
-- training, and one that CI marked REJECTED (its comment starts with REJECTED): CI
-- registered it and a later test failed (.github/workflows/lab4-ci.yml).

-- The version to promote. V20261223_224142 is the one trained in the second account
-- (the first account's was V20261211_174431).
SET version = 'V20261223_224142';

USE SECONDARY ROLES NONE;

-- READ lets the approver copy the trained files; it doesn't allow changing them.
USE ROLE SYSADMIN;
GRANT CREATE MODEL ON SCHEMA NORTHSTAR_DEV.ML TO ROLE MODEL_APPROVER;
GRANT READ, USAGE ON MODEL NORTHSTAR_DEV.ML.CHURN_MODEL TO ROLE MODEL_APPROVER;
GRANT SELECT ON TABLE NORTHSTAR_DEV.ML.TRAINING_RUNS TO ROLE MODEL_APPROVER;

USE ROLE MODEL_APPROVER;
USE WAREHOUSE NORTHSTAR_DS_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

EXECUTE IMMEDIATE $$
DECLARE
  v           VARCHAR DEFAULT $version;
  prod_exists INTEGER;
  in_prod     INTEGER DEFAULT 0;
  found       INTEGER;
  v_comment   VARCHAR;
  passed      BOOLEAN;
  not_found   EXCEPTION (-20010, 'That version is not in CHURN_MODEL. Check the SET line against SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL.');
  not_passed  EXCEPTION (-20011, 'That version did not pass its quality gates (TRAINING_RUNS). Not promoted.');
  rejected    EXCEPTION (-20012, 'CI rejected that version: see its comment in SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL. Not promoted.');
BEGIN
  -- Already in production? Then this is a rollback: make it the default again.
  SHOW MODELS LIKE 'CHURN_MODEL_PRODUCTION' IN SCHEMA NORTHSTAR_DEV.ML;
  SELECT COUNT(*) INTO :prod_exists FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (prod_exists > 0) THEN
    SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION;
    SELECT COUNT(*) INTO :in_prod FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v;
  END IF;
  IF (in_prod > 0) THEN
    EXECUTE IMMEDIATE 'ALTER MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION SET DEFAULT_VERSION = ' || v;
    RETURN 'Rolled back to ' || v || ': now the production default';
  END IF;

  -- A new version must exist in the candidate model. This also means the name is safe to
  -- put into the statements below.
  SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL;
  SELECT COUNT(*), MAX("comment") INTO :found, :v_comment
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" = :v;
  IF (found = 0) THEN
    RAISE not_found;
  END IF;

  -- And CI must not have rejected it.
  IF (STARTSWITH(COALESCE(v_comment, ''), 'REJECTED')) THEN
    RAISE rejected;
  END IF;

  -- And it must have passed the gates when it was trained.
  SELECT COALESCE(BOOLAND_AGG(gates_passed), FALSE) INTO :passed
  FROM NORTHSTAR_DEV.ML.TRAINING_RUNS WHERE model_version = :v;
  IF (NOT passed) THEN
    RAISE not_passed;
  END IF;

  IF (prod_exists = 0) THEN
    EXECUTE IMMEDIATE 'CREATE MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION WITH VERSION ' || v
                   || ' FROM MODEL NORTHSTAR_DEV.ML.CHURN_MODEL VERSION ' || v;
    RETURN 'Promoted ' || v || ': first production version';
  END IF;
  EXECUTE IMMEDIATE 'ALTER MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION ADD VERSION ' || v
                 || ' FROM MODEL NORTHSTAR_DEV.ML.CHURN_MODEL VERSION ' || v;
  EXECUTE IMMEDIATE 'ALTER MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION SET DEFAULT_VERSION = ' || v;
  RETURN 'Promoted ' || v || ': now the production default';
END;
$$;

-- Let the scoring job call it.
USE ROLE SYSADMIN;
GRANT USAGE ON MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION TO ROLE DATA_ENGINEER;

SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION;
