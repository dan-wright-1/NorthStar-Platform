-- The human gate: promote one trained version to production.
--   snow sql -c northstar -f snowflake/sql/08-promote-model.sql -D "version=V20261211_174431"
-- See what you are approving first:
--   SELECT run_at, model_version, metrics FROM NORTHSTAR_DEV.ML.TRAINING_RUNS ORDER BY run_at DESC;
--
-- Why a copy and not an alias: setting an alias needs ownership of the model, and the
-- trainer owns the model it trains, so it could promote its own work. A production copy
-- owned by MODEL_APPROVER is something the trainer has no privilege on at all.

USE SECONDARY ROLES NONE;

-- READ lets the approver copy the trained files; it doesn't allow changing them.
USE ROLE SYSADMIN;
GRANT CREATE MODEL ON SCHEMA NORTHSTAR_DEV.ML TO ROLE MODEL_APPROVER;
GRANT READ, USAGE ON MODEL NORTHSTAR_DEV.ML.CHURN_MODEL TO ROLE MODEL_APPROVER;
GRANT SELECT ON TABLE NORTHSTAR_DEV.ML.TRAINING_RUNS TO ROLE MODEL_APPROVER;

USE ROLE MODEL_APPROVER;
USE WAREHOUSE NORTHSTAR_DEV_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

EXECUTE IMMEDIATE $$
BEGIN
  SHOW MODELS LIKE 'CHURN_MODEL_PRODUCTION' IN SCHEMA NORTHSTAR_DEV.ML;
  LET existing INTEGER := (SELECT COUNT(*) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));
  IF (existing = 0) THEN
    CREATE MODEL CHURN_MODEL_PRODUCTION WITH VERSION <% version %>
      FROM MODEL CHURN_MODEL VERSION <% version %>;
  ELSE
    ALTER MODEL CHURN_MODEL_PRODUCTION ADD VERSION <% version %>
      FROM MODEL CHURN_MODEL VERSION <% version %>;
    ALTER MODEL CHURN_MODEL_PRODUCTION SET DEFAULT_VERSION = <% version %>;
  END IF;
  RETURN 'Promoted <% version %> to production';
END;
$$;

-- Let the scoring job call it.
USE ROLE SYSADMIN;
GRANT USAGE ON MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION TO ROLE DATA_ENGINEER;
SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION;
