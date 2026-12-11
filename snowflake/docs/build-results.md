# Core build results

What ran on Snowflake, and what didn't. Account: Enterprise trial, AWS us-east-2. Built
2026-12-11 with the Snowflake CLI, as a key-pair service user without ACCOUNTADMIN.

## Status

| Part | Script | Result |
|---|---|---|
| Warehouses, zones, roles | `01-foundation.sql` | ran, verified |
| Raw data (163,255 rows) | `02-seed-raw.sql` | ran, every check matches the file |
| Clean + contract gate | `03-transform-and-gate.sql` | ran, 157,627 rows published, 10 of 10 checks pass |
| Features and labels | `04-features.sql` | ran, 9,999 customers, 22.0% churn |
| Feature Store | `05-feature-store.sql` | ran, registered `CUSTOMER_CHURN_FEATURES` V1 |
| Training + registry | `06-train.sql` | ran, all gates pass, version `V20261211_174431` |
| Weekly scoring | `07-scoring.sql` | ran end to end with a test promotion, which was then removed |
| Promotion to production | `08-promote-model.sql` | **waiting for a person to approve.** Scoring refuses to run until then |
| Agent tools + credit cap | `09-service-tools.sql` | ran, 10 of 10 checks pass |
| Policy search, Cortex Agent | not written | **blocked:** `AI function EMBED_TEXT_768 is not available for trial accounts` (D4) |

Both weekly tasks were run once by hand and succeeded. They are left suspended because the
sample data never changes.

## Findings

**1. Parity with AWS is proven, but not by the hash.** The plan's test was an identical
`data_sha256`. That hash can't be reproduced: Spark adds order values as floating point, so
686 customers whose average falls exactly on a rounding tie can round either way depending
on the order rows are added. Snowflake adds exact decimals. Instead:

| Same Snowflake-computed features, same `train.py` | AUC | Precision, top 10% | Best round |
|---|---|---|---|
| AWS graded run (trained on Windows) | 0.7831 | 0.74 | 51 |
| Snowflake features, trained on Windows | 0.7831 | 0.74 | 51 |
| Trained inside Snowflake (Linux) | 0.7806 | 0.71 | 50 |
| Trained inside Snowflake, random sampling off | 0.783817 | 0.7067 | 42 |
| Trained on Windows, random sampling off | 0.783817 | 0.7067 | 42 |

With sampling off, the two machines agree to six decimals on identical data and an identical
split. So the gap in row 3 comes from XGBoost drawing different random samples on Windows and
Linux, not from the data or the platform.

**2. The model-approval weak spot is closed.** An alias can't be a gate: setting one needs
ownership of the model, and the trainer owns what it trains (tested: the trainer could alias
its own version). Instead, MODEL_APPROVER copies a version into `CHURN_MODEL_PRODUCTION`,
which it owns. Tested: the trainer is denied when it tries to add a version or drop it. The
copy needs `READ` on the source model; `USAGE` alone fails.

**3. The split-credit hole is closed, including for simultaneous requests.** Two $40 credits:
the second is refused (AWS allowed both). Five overlapping $40 requests from separate
sessions: one succeeded, four became approval tickets. The lock on the customer row is what
makes this hold; adding up the ledger without it would not be safe.

**4. The contract gate blocks bad data.** A planted row with a negative order value stopped
the run, and the published table was unchanged.

**5. Denial tests need `USE SECONDARY ROLES NONE`.** Sessions use all of a user's roles by
default, so an admin testing "as the analyst" keeps admin access and the test proves nothing.

## Limits to state plainly

- The agent trusts the customer ID it is given, as on AWS. A real one must take it from a login.
- The 30-day window on the credit cap is our assumption. The policy documents don't give one.
- Data metric functions, the online feature store and agent traces were not attempted.
- The AWS raw-data expiry (90 days) is not applied: it would delete the sample data.
