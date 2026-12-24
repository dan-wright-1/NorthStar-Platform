"""Fairness check: does the model find churners equally well in every loyalty tier?

Lab 4 Task 1. It FLAGS a gap, it doesn't block the build: the person approving the model
should see the gap, and a failing test would stop the model reaching them at all. Expect
the flag to fire on this data.

The numbers come from the newest training run's slices in ML.TRAINING_RUNS (written by
evaluate_slices() in train.py, the same function as AWS). recall_top10_global is recall
at the business's own top-10% cutoff, so it's what each tier actually receives.
"""

import json
import warnings

import pytest

from conftest import run

TIERS = {"Bronze", "Silver", "Gold", "Platinum"}

# Flag when the best-served tier's recall beats the worst-served tier's by more than this.
MAX_RECALL_GAP = 0.10  # 10 percentage points


@pytest.fixture(scope="module")
def newest_run(ml_engineer):
    r = run(ml_engineer, """
        SELECT metrics, slices FROM NORTHSTAR_DEV.ML.TRAINING_RUNS
        QUALIFY run_at = MAX(run_at) OVER ()""")[0]
    return json.loads(r["metrics"]), json.loads(r["slices"])


@pytest.fixture(scope="module")
def tiers(newest_run):
    _, slices = newest_run
    # Missing slices is a FAILURE: a fairness check that silently checks nothing is
    # worse than none.
    assert slices.get("tiers"), "The newest training run recorded no per-tier slices"
    return slices["tiers"]


class TestSliceCoverage:

    def test_every_loyalty_tier_is_evaluated(self, tiers):
        missing = TIERS - set(tiers)
        assert not missing, f"No slice results for tiers: {missing}"

    def test_slices_account_for_every_held_out_row(self, newest_run, tiers):
        """Tier sizes add up to the held-out set: no rows lost to a missing tier."""
        metrics, _ = newest_run
        assert sum(t["n"] for t in tiers.values()) == metrics["n_val_samples"]

    def test_tiny_tiers_are_marked_not_hidden(self, tiers):
        """A tier with too few churners to support a claim must say so."""
        for name, t in tiers.items():
            assert t["too_small"] == (t["n_pos"] < 30), f"{name}: n_pos={t['n_pos']}"


class TestRecallParity:

    def test_recall_gap_between_tiers_is_flagged_not_blocking(self, tiers):
        """Warn when recall at the top 10% differs by more than 10 points across tiers.
        The warning lands in pytest's warnings summary (-rw), so the build log shows it."""
        recalls = {name: t["recall_top10_global"] for name, t in tiers.items()}
        best = max(recalls, key=recalls.get)
        worst = min(recalls, key=recalls.get)
        gap = recalls[best] - recalls[worst]
        assert 0.0 <= gap <= 1.0

        if gap > MAX_RECALL_GAP:
            small = [n for n in (best, worst) if tiers[n]["too_small"]]
            note = f" ({', '.join(small)} has under 30 churners: indicative)" if small else ""
            warnings.warn(
                f"FAIRNESS FLAG: recall@top10% gap is {gap * 100:.1f} points "
                f"(> {MAX_RECALL_GAP * 100:.0f}): {best} {recalls[best]:.3f} vs "
                f"{worst} {recalls[worst]:.3f}{note}")
