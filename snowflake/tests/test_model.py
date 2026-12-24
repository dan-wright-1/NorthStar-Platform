"""Model evaluation tests: the newest candidate against the business gates and the champion.

Lab 4 Task 1. On AWS these read evaluation_metrics.json and the SageMaker Model Registry.
On Snowflake every training run writes its metrics to ML.TRAINING_RUNS (06-train.sql), and
the registry holds two models:
  CHURN_MODEL             candidates, owned by ML_ENGINEER (the trainer)
  CHURN_MODEL_PRODUCTION  approved versions, owned by MODEL_APPROVER (08-promote-model.sql)
The candidate under test is the newest training run. The champion is the production
model's default version, the one weekly scoring uses.

Runs as ML_ENGINEER, except the champion lookup: the trainer has no access at all to the
production model, by design, so that one query runs as DATA_ENGINEER, which can use it.
"""

import json
import os
import re
import warnings

import pytest
import snowflake.connector

from conftest import run

# Lab 3's gates. There is deliberately no fixed AUC bar: on AWS a 0.72 gate failed the
# reference model on 58% of random splits, so it tested the seed, not the model.
MIN_PRECISION_TOP10 = 0.50
MIN_RECALL_TOP10 = 0.25

# How far the candidate's AUC may fall below the champion's. AUC moves about this much
# from one random split to the next, so zero tolerance would fail good models on noise.
REGRESSION_TOLERANCE = 0.02

FEATURE_COLUMNS = ["DAYS_SINCE_LAST_PURCHASE", "CUSTOMER_TENURE_DAYS",
                   "PURCHASE_FREQUENCY_30D", "PURCHASE_FREQUENCY_90D", "PURCHASE_FREQUENCY_180D",
                   "AVG_ORDER_VALUE", "TOTAL_SPEND_90D", "TOTAL_LIFETIME_VALUE",
                   "AVG_BASKET_SIZE_6M", "CATEGORY_DIVERSITY_SCORE", "ONLINE_TO_STORE_RATIO"]


@pytest.fixture(scope="module")
def candidate(ml_engineer):
    """The newest training run: its version name and metrics."""
    r = run(ml_engineer, """
        SELECT model_version, gates_passed, metrics, commit_sha
        FROM NORTHSTAR_DEV.ML.TRAINING_RUNS
        QUALIFY run_at = MAX(run_at) OVER ()""")[0]
    r["metrics"] = json.loads(r["metrics"])
    return r


class TestCandidateRegistered:

    def test_newest_run_passed_its_gates(self, candidate):
        """Training refuses to register a model that misses a gate. A failed newest run
        means there is nothing new to test, so the build stops here."""
        assert candidate["gates_passed"], f"Newest run failed its gates: {candidate['metrics']}"
        assert candidate["model_version"] is not None

    def test_version_is_in_the_candidate_model(self, ml_engineer, candidate):
        versions = run(ml_engineer, "SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL")
        assert candidate["model_version"] in {v["name"] for v in versions}


class TestLineage:
    """Each model version must say which code and which data trained it (Lab 4 Task 3)."""

    def test_candidate_records_its_lineage(self, ml_engineer, candidate):
        versions = run(ml_engineer, "SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL")
        mine = next(v for v in versions if v["name"] == candidate["model_version"])
        lineage = json.loads(mine["metadata"])["metrics"].get("lineage")
        assert lineage, "The candidate version has no lineage in its metadata"
        for key in ("commit_sha", "feature_view", "training_table",
                    "training_rows_written_at", "training_query_id"):
            assert lineage.get(key), f"Lineage is missing {key}"
        # The version and its training run must name the same commit.
        assert lineage["commit_sha"] == candidate["commit_sha"]

    def test_ci_candidate_names_the_commit_ci_built(self, candidate):
        """In GitHub Actions, the candidate must carry the commit this run checked out."""
        if "GITHUB_SHA" not in os.environ:
            pytest.skip("Not running in GitHub Actions")
        assert candidate["commit_sha"] == os.environ["GITHUB_SHA"]


class TestStoredMetricsGate:
    """The same thresholds as Lab 3, read from the run's stored metrics."""

    def test_precision_top10_meets_threshold(self, candidate):
        p = candidate["metrics"]["precision_top10"]
        assert p >= MIN_PRECISION_TOP10, f"Precision@top10% {p:.4f} < {MIN_PRECISION_TOP10}"

    def test_recall_top10_meets_threshold(self, candidate):
        r = candidate["metrics"]["recall_top10"]
        assert r >= MIN_RECALL_TOP10, f"Recall@top10% {r:.4f} < {MIN_RECALL_TOP10}"

    def test_model_beats_baseline(self, candidate):
        """The promotion gate: the 95% interval on (model AUC - recency-only AUC) must
        not include zero. A model that has learned nothing beyond "days since last
        purchase" stops here."""
        lo = candidate["metrics"]["lift_ci_low"]
        hi = candidate["metrics"]["lift_ci_high"]
        assert lo > 0, f"Lift 95% CI [{lo:.4f}, {hi:.4f}] includes zero"

    def test_positive_rate_is_realistic(self, candidate):
        """The held-out churn rate should be near the measured 22%: a stratified split."""
        rate = candidate["metrics"]["positive_rate_val"]
        assert 0.15 <= rate <= 0.30, f"Held-out churn rate {rate:.1%} outside 15-30%"


class TestPredictionOutput:

    def test_scores_are_between_0_and_1_for_every_input(self, ml_engineer, candidate):
        """Score 200 real customers with the candidate: one score each, all in [0, 1]."""
        version = candidate["model_version"]
        # The version name goes into the SQL text, so check its shape first.
        assert re.fullmatch(r"V\d{8}_\d{6}", version), f"Unexpected version name {version}"
        r = run(ml_engineer, f"""
            WITH customers AS (
              SELECT * FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES
              WHERE as_of_date = '2026-06-30' ORDER BY customer_id LIMIT 200)
            SELECT COUNT(*) AS n,
                   COUNT_IF(score IS NULL)            AS missing,
                   COUNT_IF(score NOT BETWEEN 0 AND 1) AS out_of_range
            FROM (SELECT MODEL(NORTHSTAR_DEV.ML.CHURN_MODEL, {version})!PREDICT(
                           {", ".join(FEATURE_COLUMNS)}):output_feature_0::FLOAT AS score
                  FROM customers)""")[0]
        assert r == {"n": 200, "missing": 0, "out_of_range": 0}


class TestRegressionAgainstChampion:

    def test_new_model_does_not_regress_against_champion(self, data_engineer, candidate):
        """Candidate AUC >= champion AUC - 0.02, the champion read from the registry."""
        try:
            versions = run(data_engineer,
                           "SHOW VERSIONS IN MODEL NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION")
        except snowflake.connector.errors.ProgrammingError:
            pytest.skip("No production model yet: promote a version with 08-promote-model.sql")
        champion = next(v for v in versions if v["is_default_version"] == "true")
        champ_auc = json.loads(champion["metadata"])["metrics"]["auc_roc"]
        new_auc = candidate["metrics"]["auc_roc"]

        # Printed before asserting, so the build log records which champion this run
        # compared against even when it passes.
        warnings.warn(f"champion {champion['name']} auc={champ_auc:.4f}; "
                      f"candidate {candidate['model_version']} auc={new_auc:.4f}")
        assert new_auc >= champ_auc - REGRESSION_TOLERANCE, (
            f"Candidate AUC {new_auc:.4f} is more than {REGRESSION_TOLERANCE} below the "
            f"champion {champion['name']} ({champ_auc:.4f})")


# ── DELIBERATE FAILURE (Lab 4 demo): reverted by the next commit ──────────────

def test_deliberate_failure_demo(candidate):
    """Fails on purpose AFTER training registered a candidate, to show CI rejects it."""
    p = candidate["metrics"]["precision_top10"]
    assert p >= 0.99, f"DELIBERATE FAILURE for the Lab 4 demo: precision@top10% {p:.2f} < 0.99"
