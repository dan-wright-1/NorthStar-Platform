-- Train the churn model inside Snowflake and register it.
--   snow sql -c northstar -f snowflake/sql/06-train.sql -D "repo=$(pwd -W)" -D "commit=$(git rev-parse HEAD)"
-- CI passes the commit it is building (.github/workflows/lab4-ci.yml). Run by hand with
-- changes not yet committed, pass a label such as -D "commit=local-uncommitted" instead,
-- so the record doesn't claim a commit the code doesn't match.
--
-- Uses snowflake/models/churn/train.py unchanged: the same split, hyperparameters, evaluation and
-- gates as the AWS run, at the same XGBoost version. Only the edges differ: the data comes
-- from the Feature Store, and the model goes to the Snowflake registry.
--
-- It runs on a warehouse, not a notebook on a compute pool: 10,000 rows train in seconds,
-- and the account's resource monitor caps warehouses but not compute pools.
--
-- Tuning (Lab 4): the procedure also takes max_depth, eta and a tuning-run name, with defaults,
-- so the one-argument call below, CI and the retrain task are unchanged. A tuning run is logged
-- to the experiment NORTHSTAR_CHURN_TUNING and nothing else: no model is registered and no
-- TRAINING_RUNS row is written, so it can never become the candidate CI tests. See
-- 15-tuning-runs.sql.

USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

CREATE STAGE IF NOT EXISTS CODE COMMENT = 'Python source used by procedures in this schema';
PUT 'file://<% repo %>/snowflake/models/churn/train.py' @CODE/churn AUTO_COMPRESS = FALSE OVERWRITE = TRUE;

-- One row per training run, pass or fail. A run that misses a gate is still recorded.
CREATE TABLE IF NOT EXISTS TRAINING_RUNS (
  run_at          TIMESTAMP_LTZ NOT NULL,
  model_version   VARCHAR,                 -- NULL when a gate failed, so nothing was registered
  gates_passed    BOOLEAN       NOT NULL,
  metrics         VARIANT       NOT NULL,
  slices          VARIANT       NOT NULL,
  hyperparameters VARIANT       NOT NULL,
  data_query_id   VARCHAR       NOT NULL   -- the query that produced the training set
);

-- Lineage (Lab 4): which code trained each run. Added 2026-12-24, after the table existed.
ALTER TABLE TRAINING_RUNS ADD COLUMN IF NOT EXISTS commit_sha VARCHAR;

-- The procedure used to take no arguments. It now takes the commit, and Snowflake treats a
-- different argument list as a different procedure, so the old one is removed rather than
-- left behind as a second, lineage-free way to train.
DROP PROCEDURE IF EXISTS TRAIN_CHURN_MODEL();
-- The same again on 2026-12-24, when the tuning settings were added: without this, the
-- commit-only version would stay as a second procedure, and a one-argument call would be
-- ambiguous between the two.
DROP PROCEDURE IF EXISTS TRAIN_CHURN_MODEL(VARCHAR);

CREATE OR REPLACE PROCEDURE TRAIN_CHURN_MODEL(
    commit_sha VARCHAR,
    max_depth  INTEGER DEFAULT 4,      -- the AWS run's settings, used by CI and the retrain task
    eta        FLOAT   DEFAULT 0.1,
    tuning_run VARCHAR DEFAULT NULL)   -- a name, such as DEPTH6_ETA_0_10, makes this a tuning run
  RETURNS VARIANT
  LANGUAGE PYTHON
  RUNTIME_VERSION = '3.12'
  -- Pinned: the registry rebuilds this environment to score, and unpinned versions can
  -- resolve to ones its scoring functions can't install. boto3 is imported by train.py, unused.
  PACKAGES = ('snowflake-snowpark-python', 'snowflake-ml-python==2.11.0', 'xgboost==3.4.1',
              'scikit-learn==1.9.1', 'pandas==2.3.3', 'numpy', 'matplotlib', 'boto3')
  IMPORTS = ('@CODE/churn/train.py')
  HANDLER = 'run'
  EXECUTE AS CALLER
AS $$
import json, os, sys
from datetime import datetime, timezone
os.environ["MPLCONFIGDIR"] = "/tmp"

import numpy as np
import xgboost as xgb
from sklearn.model_selection import train_test_split
from snowflake.ml.feature_store import CreationMode, FeatureStore
from snowflake.ml.experiment import ExperimentTracking
from snowflake.ml.registry import Registry
import train

def load_training_set(session):
    """Labels joined to the features as they stood on the label's own as-of date."""
    fs = FeatureStore(session, database="NORTHSTAR_DEV", name="FEATURES",
                      default_warehouse="NORTHSTAR_DS_WH",
                      creation_mode=CreationMode.FAIL_IF_NOT_EXIST)
    labels = session.table("NORTHSTAR_DEV.FEATURES.CHURN_LABELS")
    training = fs.generate_training_set(
        spine_df=labels,
        features=[fs.get_feature_view("CUSTOMER_CHURN_FEATURES", "V1")],
        spine_timestamp_col="AS_OF_DATE", spine_label_cols=["CHURN_LABEL"])
    # Keep the exact rows this model saw. The split below depends on row order.
    training.write.mode("overwrite").save_as_table("NORTHSTAR_DEV.ML.CHURN_TRAINING_SET")
    query_id = session.sql("SELECT LAST_QUERY_ID()").collect()[0][0]
    # When those rows were written. The table is overwritten by every run, but Time Travel
    # can read it as it stood at this moment (AT (TIMESTAMP => ...)) while retention lasts.
    written_at = session.sql("SELECT CURRENT_TIMESTAMP()::VARCHAR").collect()[0][0]
    df = session.table("NORTHSTAR_DEV.ML.CHURN_TRAINING_SET").order_by("CUSTOMER_ID").to_pandas()
    df.columns = [c.lower() for c in df.columns]
    return df, query_id, written_at

def track_tuning_run(session, tuning_run, args, params, metrics, slices, gates_passed,
                     lineage, split_sizes):
    """Log one tuning run, with the names train.py's track_run() logs to MLflow on AWS."""
    exp = ExperimentTracking(session=session, database_name="NORTHSTAR_DEV", schema_name="ML")
    exp.set_experiment("NORTHSTAR_CHURN_TUNING")
    with exp.start_run(tuning_run):
        exp.log_params({
            "max_depth": args.max_depth, "eta": args.eta, "num_round": args.num_round,
            "early_stopping_rounds": args.early_stopping_rounds,
            "min_child_weight": args.min_child_weight, "subsample": args.subsample,
            "colsample_bytree": args.colsample_bytree,
            "scale_pos_weight": round(args.resolved_scale_pos_weight, 4),
            "seed": args.seed, "best_iteration": params["best_iteration"],
            "xgboost_version": params["xgboost_version"], "n_customers": params["n_customers"],
            "commit_sha": lineage["commit_sha"],
            "training_query_id": lineage["training_query_id"],
            **split_sizes})
        # Numbers only, as on AWS: the confusion-matrix counts are a nested dict, so they stay out.
        flat = {k: v for k, v in metrics.items() if isinstance(v, (int, float))}
        for tier, r in slices["tiers"].items():
            if r["auc"] is not None:
                flat[f"slice_auc_{tier}"] = r["auc"]
            if r["recall_top10_global"] is not None:
                flat[f"slice_recall_global_{tier}"] = r["recall_top10_global"]
            if r["recall_top10_within"] is not None:
                flat[f"slice_recall_within_{tier}"] = r["recall_top10_within"]
        flat["gates_passed"] = float(gates_passed)
        exp.log_metrics(flat)

def run(session, commit_sha, max_depth, eta, tuning_run):
    if not commit_sha:
        raise ValueError("Pass the commit that holds this code, or a label such as 'local-uncommitted'")
    # Everything not passed in is train.py's default.
    sys.argv = ["train.py", "--artifacts-bucket", "unused",
                "--max-depth", str(max_depth), "--eta", str(eta)]
    args = train.parse_args()
    features = train.resolve_feature_columns(include_risk_score=False)

    df, query_id, written_at = load_training_set(session)
    X, y, df = train.preprocess_features(df, features)

    # Same two splits as train.py main(): 30% test, then an early-stopping slice of the rest.
    fit, test = train_test_split(np.arange(len(y)), test_size=0.30,
                                 random_state=args.seed, stratify=y)
    tr, stop = train_test_split(fit, test_size=args.inner_val_size,
                                random_state=args.seed, stratify=y[fit])

    model = train.train_model(X[tr], y[tr], X[stop], y[stop], args, features)
    proba = train.predict_proba(model, X[test], features)
    baseline = train.train_recency_baseline(X[tr], y[tr], X[test], features, args.seed)
    metrics, failures = train.evaluate_model(y[test], proba, baseline)
    metrics["val_auc_inner"] = round(float(model.best_score), 4)
    slices = train.evaluate_slices(y[test], proba, df[train.SLICE_COLUMN].values[test],
                                   train.top_fraction_mask(proba, 0.10), metrics["recall_top10"])
    best = int(model.best_iteration)
    params = {"max_depth": args.max_depth, "eta": args.eta, "best_iteration": best,
              "scale_pos_weight": args.resolved_scale_pos_weight, "seed": args.seed,
              "xgboost_version": xgb.__version__, "n_customers": len(df)}

    # Lineage: the AWS lab put the training data's location and time, the commit and the
    # metrics on each model package. Here the same facts go on each model version (inside
    # its metadata, next to the metrics) and into TRAINING_RUNS.
    lineage = {"commit_sha": commit_sha,
               "feature_view": "NORTHSTAR_DEV.FEATURES.CUSTOMER_CHURN_FEATURES V1",
               "training_table": "NORTHSTAR_DEV.ML.CHURN_TRAINING_SET",
               "training_rows_written_at": written_at,
               "training_query_id": query_id}

    # A tuning run stops here: logged to the experiment, nothing registered or recorded.
    if tuning_run:
        split_sizes = {"n_train": len(tr), "n_stop": len(stop), "n_test": len(test)}
        track_tuning_run(session, tuning_run, args, params, metrics, slices, not failures,
                         lineage, split_sizes)
        return {"tuning_run": tuning_run, "gate_failures": failures, "metrics": metrics,
                "parameters": params}

    version = None
    if not failures:
        # Keep only the trees up to the best round, so a plain predict() call scores
        # exactly what was evaluated. Prove it before registering.
        final = model[: best + 1]
        check = final.predict(xgb.DMatrix(X[test], feature_names=features))
        if not np.allclose(check, proba, atol=1e-6):
            raise RuntimeError("The trimmed model does not reproduce the evaluated scores")
        version = datetime.now(timezone.utc).strftime("V%Y%m%d_%H%M%S")
        Registry(session, database_name="NORTHSTAR_DEV", schema_name="ML").log_model(
            final, model_name="CHURN_MODEL", version_name=version,
            sample_input_data=df[features].head(100),
            conda_dependencies=["xgboost==3.4.1"],
            target_platforms=["WAREHOUSE"],
            metrics={**metrics, "lineage": lineage},
            comment="Candidate. Not in production until MODEL_APPROVER promotes it.")

    row = [version, not failures, json.dumps(metrics), json.dumps(slices), json.dumps(params),
           query_id, commit_sha]
    session.sql("""INSERT INTO NORTHSTAR_DEV.ML.TRAINING_RUNS
          (run_at, model_version, gates_passed, metrics, slices, hyperparameters,
           data_query_id, commit_sha)
        SELECT CURRENT_TIMESTAMP(), ?, ?, PARSE_JSON(?), PARSE_JSON(?), PARSE_JSON(?), ?, ?""",
        params=row).collect()
    return {"version": version, "gate_failures": failures, "metrics": metrics,
            "parameters": params, "lineage": lineage}
$$;

CALL TRAIN_CHURN_MODEL('<% commit %>');
SHOW VERSIONS IN MODEL CHURN_MODEL;
