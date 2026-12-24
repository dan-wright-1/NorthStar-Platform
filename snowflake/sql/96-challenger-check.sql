-- Lab 4: does a challenger setting beat the champion with confidence? Read-only.
--   snow sql -c northstar -f snowflake/sql/96-challenger-check.sql -D "depth=4" -D "eta=0.05"
--
-- The champion-challenger rule (lab4-comparison.md) has two conditions. The first, the
-- absolute gates, runs in every CI build. This file is the second: the paired-bootstrap 95%
-- interval on (challenger AUC - champion AUC), on the same held-out rows, 2,000 resamples,
-- seed 42. The challenger wins only if the interval's LOWER bound is above 0.
--
-- How: it rebuilds the training data and split exactly as TRAIN_CHURN_MODEL does, trains the
-- champion's settings (depth 4, eta 0.1) and the challenger's, and hands both sets of scores to
-- train.py's own bootstrap_lift_ci(), the function the lift gate already uses with the recency
-- baseline in the champion's place. Training is repeatable on the same warehouse, so the
-- champion retrained here scores exactly what the production model scored (AUC 0.7806); the
-- output shows that number so it can be checked. It runs as ML_ENGINEER, which by design
-- can't read CHURN_MODEL_PRODUCTION.
--
-- It writes nothing: no table, no model, no experiment run.

USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;
USE SCHEMA NORTHSTAR_DEV.ML;

WITH challenger_check AS PROCEDURE(depth INTEGER, eta FLOAT)
  RETURNS VARIANT
  LANGUAGE PYTHON
  RUNTIME_VERSION = '3.12'
  PACKAGES = ('snowflake-snowpark-python', 'snowflake-ml-python==2.11.0', 'xgboost==3.4.1',
              'scikit-learn==1.9.1', 'pandas==2.3.3', 'numpy', 'matplotlib', 'boto3')
  IMPORTS = ('@CODE/churn/train.py')
  HANDLER = 'run'
AS $$
import os, sys
os.environ["MPLCONFIGDIR"] = "/tmp"
import numpy as np
from sklearn.metrics import roc_auc_score
from sklearn.model_selection import train_test_split
from snowflake.ml.feature_store import CreationMode, FeatureStore
import train

def fit_and_score(X, y, tr, stop, test, features, depth, eta):
    """Train one setting on the shared split; return its scores on the held-out rows."""
    sys.argv = ["train.py", "--artifacts-bucket", "unused",
                "--max-depth", str(depth), "--eta", str(eta)]
    args = train.parse_args()
    train.resolve_feature_columns(include_risk_score=False)
    model = train.train_model(X[tr], y[tr], X[stop], y[stop], args, features)
    return train.predict_proba(model, X[test], features), args

def run(session, depth, eta):
    # The same training rows, in the same order, as TRAIN_CHURN_MODEL (06), without saving them.
    fs = FeatureStore(session, database="NORTHSTAR_DEV", name="FEATURES",
                      default_warehouse="NORTHSTAR_DS_WH",
                      creation_mode=CreationMode.FAIL_IF_NOT_EXIST)
    training = fs.generate_training_set(
        spine_df=session.table("NORTHSTAR_DEV.FEATURES.CHURN_LABELS"),
        features=[fs.get_feature_view("CUSTOMER_CHURN_FEATURES", "V1")],
        spine_timestamp_col="AS_OF_DATE", spine_label_cols=["CHURN_LABEL"])
    df = training.order_by("CUSTOMER_ID").to_pandas()
    df.columns = [c.lower() for c in df.columns]

    features = train.resolve_feature_columns(include_risk_score=False)
    X, y, df = train.preprocess_features(df, features)

    # The same two splits as 06. parse_args() first, for the seed and the inner split size.
    sys.argv = ["train.py", "--artifacts-bucket", "unused"]
    base = train.parse_args()
    fit, test = train_test_split(np.arange(len(y)), test_size=0.30,
                                 random_state=base.seed, stratify=y)
    tr, stop = train_test_split(fit, test_size=base.inner_val_size,
                                random_state=base.seed, stratify=y[fit])

    champ, _ = fit_and_score(X, y, tr, stop, test, features, 4, 0.1)
    chall, _ = fit_and_score(X, y, tr, stop, test, features, depth, eta)

    # Paired: each resample scores both models on the same rows.
    low, high = train.bootstrap_lift_ci(y[test], chall, champ)
    return {"champion_settings": "depth 4, eta 0.1",
            "challenger_settings": f"depth {depth}, eta {eta}",
            "held_out_rows": int(len(test)),
            "champion_auc": round(float(roc_auc_score(y[test], champ)), 4),
            "challenger_auc": round(float(roc_auc_score(y[test], chall)), 4),
            "auc_difference_ci_95": [round(low, 4), round(high, 4)],
            "challenger_wins": bool(low > 0)}
$$
CALL challenger_check(<% depth %>, <% eta %>);
