"""Feature engineering unit tests: made-up customers whose features we can work out by hand.

Lab 4 Task 1. On AWS these tested Python feature functions. On Snowflake the features are
SQL, the definition of the CUSTOMER_FEATURES dynamic table (04-features.sql). So each run:

  1. reads that definition from Snowflake, so the test checks the SQL that is deployed,
     not a copy that could drift from it;
  2. points it at two temporary tables holding a few made-up purchases instead of the real
     ones (temporary tables vanish when the session ends);
  3. runs it as an ordinary query and compares every value with the answer worked out below.

Runs as DATA_ENGINEER, which owns the dynamic table.
"""

import pytest

from conftest import run

AS_OF = "2026-04-01"

# customer, date, order value, items, channel, category
PURCHASES = [
    # NORMAL: several purchases, including ones exactly on the window edges.
    ("C-NORMAL", "2026-04-01", 100, 2, "online", "Apparel"),   # 0 days before: the as-of day counts
    ("C-NORMAL", "2026-03-20",  50, 4, "store",  "Home"),      # 12 days before
    ("C-NORMAL", "2026-01-01", 200, 6, "store",  "Apparel"),   # 90 days: outside "last 90 days"
    ("C-NORMAL", "2025-04-01", 650, 1, "online", "unknown"),   # 365 days; 'unknown' isn't a category
    ("C-NORMAL", "2026-04-15", 999, 9, "online", "Toys"),      # AFTER the as-of date: must be ignored
    # SINGLE: exactly one purchase, exactly 30 days before.
    ("C-SINGLE", "2026-03-02",  80, 3, "store",  "Toys"),
    # FUTURE: no purchase on or before the as-of date, only after it.
    ("C-FUTURE", "2026-05-01", 300, 2, "online", "Home"),
    # LAPSED: one old purchase, 212 days before, worth exactly 500.
    ("C-LAPSED", "2025-09-01", 500, 5, "store",  "Beauty"),
]


@pytest.fixture(scope="module")
def features(data_engineer):
    """Run the deployed feature SQL over the made-up purchases. Returns {customer: row}."""
    run(data_engineer, "USE SCHEMA NORTHSTAR_DEV.FEATURES")
    run(data_engineer, """
        CREATE OR REPLACE TEMPORARY TABLE TEST_TRANSACTIONS (
          customer_id VARCHAR, purchase_date DATE, order_value NUMBER(10, 2),
          num_items NUMBER, channel VARCHAR, product_category VARCHAR)""")
    for p in PURCHASES:
        run(data_engineer, "INSERT INTO TEST_TRANSACTIONS VALUES (%s, %s, %s, %s, %s, %s)", p)
    run(data_engineer, "CREATE OR REPLACE TEMPORARY TABLE TEST_AS_OF_DATES (as_of_date DATE)")
    run(data_engineer, "INSERT INTO TEST_AS_OF_DATES VALUES (%s)", (AS_OF,))

    # The dynamic table's definition, as Snowflake stores it, minus the CREATE line.
    ddl = run(data_engineer, "SHOW DYNAMIC TABLES LIKE 'CUSTOMER_FEATURES' "
                             "IN SCHEMA NORTHSTAR_DEV.FEATURES")[0]["text"]
    query = ddl.split("\nAS\n", 1)[1].rstrip().rstrip(";")

    # Swap the two inputs for the test tables. Each name must appear exactly once: if
    # 04-features.sql changes how it reads them, this fails instead of quietly testing
    # the real data.
    for real, test in [("NORTHSTAR_DEV.PROCESSED.TRANSACTIONS", "TEST_TRANSACTIONS"),
                       ("JOIN AS_OF_DATES d", "JOIN TEST_AS_OF_DATES d")]:
        assert query.count(real) == 1, f"Expected '{real}' once in the feature SQL"
        query = query.replace(real, test)

    return {r["customer_id"]: r for r in run(data_engineer, query)}


def test_normal_customer(features):
    """Worked by hand from the four NORMAL purchases on or before 2026-04-01."""
    r = features["C-NORMAL"]
    assert r["days_since_last_purchase"] == 0          # bought on the as-of day itself
    assert r["customer_tenure_days"] == 365            # first purchase a year earlier
    assert r["purchase_frequency_30d"] == 2            # days 0 and 12
    assert r["purchase_frequency_90d"] == 2            # day 90 is outside "the last 90 days"
    assert r["purchase_frequency_180d"] == 3           # days 0, 12 and 90
    assert r["avg_order_value"] == pytest.approx(250)  # (100 + 50 + 200 + 650) / 4
    assert r["total_spend_90d"] == pytest.approx(150)  # 100 + 50
    assert r["total_lifetime_value"] == pytest.approx(1000)
    assert r["avg_basket_size_6m"] == pytest.approx(4)  # (2 + 4 + 6) / 3 purchases in 180 days
    assert r["online_to_store_ratio"] == pytest.approx(0.5)  # 2 of 4 online
    assert r["loyalty_tier"] == "Silver"               # 500 to 1,999.99


def test_purchase_after_as_of_date_is_ignored(features):
    """The leakage guard: the 999 bought on 2026-04-15 must not reach any feature."""
    r = features["C-NORMAL"]
    assert r["total_lifetime_value"] == pytest.approx(1000), "the 999 purchase leaked in"
    assert r["purchase_frequency_180d"] == 3


def test_single_transaction(features):
    """Edge case: one purchase, so recency and tenure are the same day."""
    r = features["C-SINGLE"]
    assert r["days_since_last_purchase"] == 30
    assert r["customer_tenure_days"] == 30
    assert r["purchase_frequency_30d"] == 0            # exactly 30 days is outside the 30-day window
    assert r["purchase_frequency_90d"] == 1
    assert r["avg_order_value"] == pytest.approx(80)
    assert r["avg_basket_size_6m"] == pytest.approx(3)
    assert r["online_to_store_ratio"] == pytest.approx(0)
    assert r["loyalty_tier"] == "Bronze"


def test_customer_with_no_purchases_gets_no_row(features):
    """Boundary case: zero purchases on or before the as-of date. Such a customer has no
    history to describe, so they get no feature row at all rather than a row of zeros."""
    assert "C-FUTURE" not in features
    assert set(features) == {"C-NORMAL", "C-SINGLE", "C-LAPSED"}


def test_no_recent_purchases_gives_zero_basket_not_an_error(features):
    """Boundary case: nothing bought in 180 days. The basket average divides by the number
    of recent purchases, and GREATEST(..., 1) makes that 0 instead of a divide-by-zero."""
    r = features["C-LAPSED"]
    assert r["days_since_last_purchase"] == 212
    assert r["purchase_frequency_180d"] == 0
    assert r["avg_basket_size_6m"] == pytest.approx(0)
    assert r["total_spend_90d"] == pytest.approx(0)


def test_unknown_category_is_not_counted(features):
    """'unknown' is our placeholder for a blank, not a ninth category. NORMAL bought
    Apparel, Home and 'unknown': 2 of the 8 real categories."""
    assert features["C-NORMAL"]["category_diversity_score"] == pytest.approx(2 / 8)
    assert features["C-SINGLE"]["category_diversity_score"] == pytest.approx(1 / 8)


def test_tier_boundary(features):
    """Lifetime value of exactly 500 is Silver: Bronze is strictly under 500."""
    assert features["C-LAPSED"]["total_lifetime_value"] == pytest.approx(500)
    assert features["C-LAPSED"]["loyalty_tier"] == "Silver"


def test_rule_based_risk_score(features):
    """The recency rule the model must beat. Over 60 days with nothing in the last 30:
    0.7 + 0.3 * (212 - 60) / 305. Bought today: 0."""
    assert features["C-LAPSED"]["churn_risk_score"] == pytest.approx(0.7 + 0.3 * 152 / 305)
    assert features["C-NORMAL"]["churn_risk_score"] == pytest.approx(0)
