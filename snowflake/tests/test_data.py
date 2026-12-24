"""Data validation tests: raw, processed and feature tables.

Lab 4 Task 1. The same checks as the AWS tests/test_data.py, asked of the Snowflake
tables instead of parquet files in S3. Runs as DATA_ENGINEER, the role that owns them.

A missing table is a FAILURE, not a skip: the query errors and the test fails. There is
no switch to skip it, so `pytest` can't go green having checked nothing.
"""

from datetime import datetime, timezone

import pytest

from conftest import run

RAW_COLUMNS = ["TRANSACTION_ID", "CUSTOMER_ID", "PURCHASE_DATE", "ORDER_VALUE", "NUM_ITEMS",
               "PAYMENT_METHOD", "CHANNEL", "STORE_ID", "PRODUCT_CATEGORY"]

FEATURE_COLUMNS = ["DAYS_SINCE_LAST_PURCHASE", "CUSTOMER_TENURE_DAYS",
                   "PURCHASE_FREQUENCY_30D", "PURCHASE_FREQUENCY_90D", "PURCHASE_FREQUENCY_180D",
                   "AVG_ORDER_VALUE", "TOTAL_SPEND_90D", "TOTAL_LIFETIME_VALUE",
                   "AVG_BASKET_SIZE_6M", "CATEGORY_DIVERSITY_SCORE", "ONLINE_TO_STORE_RATIO"]

TIERS = {"Bronze", "Silver", "Gold", "Platinum"}

# The training snapshot: the one as-of date whose 90-day outcome window has finished.
TRAIN_DATE = "2026-04-01"

# The AWS test fails a feature set older than this.
MAX_FEATURE_AGE_HOURS = 48


def columns_of(conn, schema, table):
    rows = run(conn, """
        SELECT column_name FROM NORTHSTAR_DEV.INFORMATION_SCHEMA.COLUMNS
        WHERE table_schema = %s AND table_name = %s""", (schema, table))
    return {r["column_name"] for r in rows}


# ── Raw data (as delivered) ───────────────────────────────────────────────────

class TestRawData:
    """The raw extract is SUPPOSED to be dirty. If it were already clean, the cleaning
    step would never be tested."""

    def test_schema(self, data_engineer):
        missing = set(RAW_COLUMNS) - columns_of(data_engineer, "RAW", "TRANSACTIONS_RAW")
        assert not missing, f"RAW.TRANSACTIONS_RAW is missing columns: {missing}"

    def test_rows_per_customer_plausible(self, data_engineer):
        """Shape, not size: the sample generator makes about 16 purchases per customer."""
        r = run(data_engineer, """
            SELECT COUNT(*) AS n, COUNT(DISTINCT customer_id) AS customers
            FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW""")[0]
        assert r["n"] > 5_000, f"Raw table is implausibly small: {r['n']} rows"
        assert 5 < r["n"] / r["customers"] < 40

    def test_contains_defects_to_clean(self, data_engineer):
        r = run(data_engineer, """
            SELECT COUNT_IF(NULLIF(TRIM(customer_id), '') IS NULL) AS no_customer,
                   COUNT(*) - COUNT(DISTINCT transaction_id)       AS duplicates
            FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW""")[0]
        assert r["no_customer"] > 0, "Expected rows with no customer ID in the raw data"
        assert r["duplicates"] > 0, "Expected repeated transaction IDs in the raw data"

    def test_contains_mixed_date_formats(self, data_engineer):
        r = run(data_engineer, """
            SELECT COUNT_IF(CONTAINS(purchase_date, '/')) AS slashed
            FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW""")[0]
        assert r["slashed"] > 0, "Expected some MM/DD/YYYY dates, to force real parsing"


# ── Processed data (one row per transaction) ──────────────────────────────────

class TestProcessedData:

    def test_schema(self, data_engineer):
        missing = set(RAW_COLUMNS) - columns_of(data_engineer, "PROCESSED", "TRANSACTIONS")
        assert not missing, f"PROCESSED.TRANSACTIONS is missing columns: {missing}"

    def test_cleaning_rules_held(self, data_engineer):
        """Every defect counted in the raw tests is gone after cleaning."""
        r = run(data_engineer, """
            SELECT COUNT_IF(customer_id IS NULL)              AS null_customer,
                   COUNT(*) - COUNT(DISTINCT transaction_id) AS duplicates,
                   COUNT_IF(purchase_date IS NULL)            AS null_date,
                   COUNT_IF(order_value IS NULL)              AS null_value,
                   COUNT_IF(customer_id <> TRIM(customer_id)) AS untrimmed
            FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS""")[0]
        assert r == {"null_customer": 0, "duplicates": 0, "null_date": 0,
                     "null_value": 0, "untrimmed": 0}

    def test_order_value_in_range(self, data_engineer):
        r = run(data_engineer, """
            SELECT MIN(order_value) AS lo, MAX(order_value) AS hi
            FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS""")[0]
        assert r["lo"] >= 0 and r["hi"] < 10_000

    def test_channel_values_valid(self, data_engineer):
        rows = run(data_engineer,
                   "SELECT DISTINCT channel FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS")
        bad = {r["channel"] for r in rows} - {"online", "store", "unknown"}
        assert not bad, f"Unexpected channel values: {bad}"

    def test_transaction_grain_preserved(self, data_engineer):
        """The worst Lab 2 mistake is deduplicating on customer_id. It looks clean and
        destroys every purchase-count feature. Many rows per customer must remain."""
        r = run(data_engineer, """
            SELECT COUNT(*) AS n, COUNT(DISTINCT customer_id) AS customers
            FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS""")[0]
        assert r["n"] > 2 * r["customers"], (
            f"{r['n']} rows for {r['customers']} customers: the data must stay at "
            f"transaction grain")

    def test_latest_contract_run_passed(self, data_engineer):
        """The contract gate (03-transform-and-gate.sql) ran 10 checks and all passed."""
        rows = run(data_engineer, """
            SELECT check_name, passed FROM NORTHSTAR_DEV.PROCESSED.CONTRACT_RESULTS
            QUALIFY run_at = MAX(run_at) OVER ()""")
        assert len(rows) == 10
        failed = [r["check_name"] for r in rows if not r["passed"]]
        assert not failed, f"Contract checks failed: {failed}"


# ── Features (one row per customer per as-of date) ────────────────────────────

class TestFeatures:

    def test_schema(self, data_engineer):
        required = set(FEATURE_COLUMNS) | {"CUSTOMER_ID", "AS_OF_DATE", "LOYALTY_TIER"}
        missing = required - columns_of(data_engineer, "FEATURES", "CUSTOMER_FEATURES")
        assert not missing, f"CUSTOMER_FEATURES is missing columns: {missing}"

    def test_one_row_per_customer_per_date(self, data_engineer):
        r = run(data_engineer, """
            SELECT COUNT(*) AS n, COUNT(DISTINCT customer_id, as_of_date) AS keys
            FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES""")[0]
        assert r["n"] == r["keys"]

    def test_no_nulls(self, data_engineer):
        # One COUNT_IF per feature column, written out by the loop.
        checks = ", ".join(f"COUNT_IF({c} IS NULL) AS {c}" for c in FEATURE_COLUMNS)
        r = run(data_engineer, f"SELECT {checks} FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES")[0]
        offenders = {c: n for c, n in r.items() if n > 0}
        assert not offenders, f"Null feature values: {offenders}"

    def test_all_tiers_present(self, data_engineer):
        rows = run(data_engineer, """
            SELECT DISTINCT loyalty_tier FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES
            WHERE as_of_date = %s""", (TRAIN_DATE,))
        assert {r["loyalty_tier"] for r in rows} == TIERS

    def test_bounded_features_in_range(self, data_engineer):
        r = run(data_engineer, """
            SELECT COUNT_IF(category_diversity_score NOT BETWEEN 0 AND 1) AS diversity,
                   COUNT_IF(online_to_store_ratio NOT BETWEEN 0 AND 1)    AS online_ratio,
                   COUNT_IF(churn_risk_score NOT BETWEEN 0 AND 1)         AS risk_score
            FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES""")[0]
        assert r == {"diversity": 0, "online_ratio": 0, "risk_score": 0}, (
            f"Rows outside [0, 1]: {r}")

    def test_frequency_windows_are_monotonic(self, data_engineer):
        """A 180-day window can't hold fewer purchases than a 90-day one, and so on."""
        r = run(data_engineer, """
            SELECT COUNT_IF(purchase_frequency_180d < purchase_frequency_90d
                         OR purchase_frequency_90d  < purchase_frequency_30d) AS bad
            FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES""")[0]
        assert r["bad"] == 0

    def test_churn_label_binary_and_rate_plausible(self, data_engineer):
        r = run(data_engineer, """
            SELECT COUNT_IF(churn_label NOT IN (0, 1)) AS not_binary, AVG(churn_label) AS rate
            FROM NORTHSTAR_DEV.FEATURES.CHURN_LABELS WHERE as_of_date = %s""", (TRAIN_DATE,))[0]
        assert r["not_binary"] == 0
        assert 0.15 <= r["rate"] <= 0.30, f"Churn rate {r['rate']:.1%} outside 15-30%"

    def test_label_not_trivially_separable(self, data_engineer):
        """Leakage smoke test. If every churner had worse recency than every retained
        customer, the label was computed from the same days as the features, and a model
        trained on it would look perfect and fail in production."""
        r = run(data_engineer, """
            SELECT MIN(IFF(l.churn_label = 1, f.days_since_last_purchase, NULL)) AS churned_min,
                   MAX(IFF(l.churn_label = 0, f.days_since_last_purchase, NULL)) AS active_max
            FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f
            JOIN NORTHSTAR_DEV.FEATURES.CHURN_LABELS l USING (customer_id, as_of_date)""")[0]
        assert r["churned_min"] < r["active_max"], (
            "churn_label is perfectly separable by recency alone: the label must come "
            "only from purchases after the as-of date")

    def test_recency_within_observation_window(self, data_engineer):
        """Recency is measured back from the as-of date, so it can't reach further back
        than the first purchase in the data."""
        r = run(data_engineer, """
            SELECT COUNT_IF(f.days_since_last_purchase
                            > DATEDIFF('day', w.first_day, f.as_of_date)) AS too_old
            FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f,
                 (SELECT MIN(purchase_date) AS first_day
                  FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS) w""")[0]
        assert r["too_old"] == 0

    def test_features_are_fresh(self, data_engineer):
        """The features must reflect the source data as it stood under 48 hours ago.

        On AWS this meant re-running the Glue feature job before every push. Here
        CUSTOMER_FEATURES is a dynamic table: Snowflake checks it against its sources
        on a schedule (TARGET_LAG = 1 day) and moves its data timestamp forward, so this
        test fails only if those refreshes stop, for example if someone suspends it.
        """
        r = run(data_engineer,
                "SHOW DYNAMIC TABLES LIKE 'CUSTOMER_FEATURES' IN SCHEMA NORTHSTAR_DEV.FEATURES")[0]
        assert r["scheduling_state"] == "ACTIVE", "CUSTOMER_FEATURES refreshes are suspended"
        age_hours = (datetime.now(timezone.utc) - r["data_timestamp"]).total_seconds() / 3600
        assert age_hours < MAX_FEATURE_AGE_HOURS, (
            f"CUSTOMER_FEATURES is {age_hours:.1f} hours behind its sources "
            f"(limit {MAX_FEATURE_AGE_HOURS})")


# ── DELIBERATE FAILURE (Lab 4 demo 3, notification check): reverted by the next commit ──

def test_deliberate_failure_demo(data_engineer):
    """Fails on purpose in the Test phase, to check that GitHub emails on a failed run."""
    n = run(data_engineer, "SELECT COUNT(*) AS n FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS")[0]["n"]
    assert n == 0, f"DELIBERATE FAILURE for the Lab 4 demo: {n:,} rows, expected 0"
