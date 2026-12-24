# Core build results

What ran on Snowflake, and what didn't. Built with the Snowflake CLI, as a key-pair service
user without ACCOUNTADMIN:

- **First build:** 2026-12-11, in `GDTDAUY-SP96076` (Enterprise trial, AWS us-east-2).
- **Rebuild:** 2026-12-23, in `IFYVIIU-XZB26474` (AWS us-west-2), the current account. See
  the section below.

The status table describes the current account. The findings come from the first build,
and the rebuild reproduced every number they rely on.
To check the build yourself: [95-checking-guide.sql](../sql/95-checking-guide.sql).

## Status

| Part | Script | Result |
|---|---|---|
| Warehouses, zones, roles | `01-foundation.sql` | ran, verified |
| Raw data (163,255 rows) | `02-seed-raw.sql` | ran, every check matches the file |
| Clean + contract gate | `03-transform-and-gate.sql` | ran, 157,627 rows published, 10 of 10 checks pass |
| Features and labels | `04-features.sql` | ran, 9,999 customers, 22.0% churn |
| Feature Store | `05-feature-store.sql` | ran, registered `CUSTOMER_CHURN_FEATURES` V1 |
| Training + registry | `06-train.sql` | ran, all gates pass, version `V20261223_224142` (first account: `V20261211_174431`) |
| Weekly scoring | `07-scoring.sql` | ran 2026-12-23 after promotion: 9,999 scored as of 2026-06-30, 1,000 on the contact list, none lapsed (716 lapsed left off). In the first account it ran end to end with a test promotion, which was then removed |
| Promotion to production | `08-promote-model.sql` | Danny promoted `V20261223_224142` on 2026-12-23; it is the production default. Before that, scoring refused to run with `NO_MODEL`, as designed. Runs in Snowsight (rewritten 2026-12-11); first promotion, adding a version, rollback and unknown-version refusal tested on a throwaway model |
| Agent tools + credit cap | `09-service-tools.sql` | ran, 10 of 10 checks pass |
| Reports for analysts | `10-reporting.sql` | ran, 15 months, all 157,627 orders |
| Day-1 account setup | `98-merge-day1-setup.sql`, `docs/day1-activation/` | first account: merged 2026-12-11. Current account: built directly in its merged form, with caps from `11` (the account-wide one isn't attached). `98` and `99` were first-account only |
| Policy search, Cortex Agent | not written | **blocked in the first account:** `AI function EMBED_TEXT_768 is not available for trial accounts` (D4). Untested in the current account |

In the first account, both weekly tasks were run once by hand and succeeded. In both accounts they
are left suspended, because the sample data never changes.

## Rebuild in a second account (2026-12-23)

A network policy on Danny's login locked him out of the first account. Only ACCOUNTADMIN
could remove it, and that was the same login (PLAN.md D13). NorthStar was rebuilt from this
repo in his second account: AWS us-west-2, where Cortex AI runs without cross-region
inference. That account already held the badge labs' `TB_*` roles, warehouses and
databases; none of their names clash with NorthStar's, and none were changed.

- **Danny, once, in Snowsight as ACCOUNTADMIN:** `11-resource-monitors.sql`, then
  `00-cli-user.sql`, with a new key pair for this account.
- **The CLI, as before, with no errors:** `01` to `07`, `09` and `10`.

Every result matches the first account:

| Result | Value |
|---|---|
| Rows | 163,255 raw; 157,627 published; contract checks 10 of 10 |
| Features | 9,999 customers, 22.0% churn |
| Model `V20261223_224142` | All gates pass. AUC 0.7806, precision in the top 10% 0.71 (213 of 300), recall 0.3227 |
| Model review (`92`) | Same tier, leakage and PSI results |
| Checks `90` | 19 pass, 1 skip before promotion; after it, the marketing and contact-list checks rerun: both pass |
| Weekly list | 1,000 customers, ranks 1 to 1,000, none lapsed. Silver 612, Bronze 288, Platinum 58, Gold 42 |
| Checks `91` | 10 of 10 pass |

Danny promoted `V20261223_224142` with `08` on 2026-12-23, and scoring then ran. The list matches
the first account: 1,000 listed, 716 lapsed customers left off.

## Lab 4: tests and CI (2026-12-24, current account)

- **Tests** (`snowflake/tests/`): 40 pytest tests that run plain SQL against Snowflake.
  Data 20, features 8 (the deployed `CUSTOMER_FEATURES` SQL over made-up customers),
  model 8, fairness 4. All 40 pass from a laptop and from GitHub Actions.
- **CI user** (`13-ci-user.sql`): `NORTHSTAR_CI` logs in with GitHub's OIDC token, so no
  secret is stored. It holds DATA_ENGINEER and ML_ENGINEER only, so it can't promote.
- **Workflow** (`.github/workflows/lab4-ci.yml`): Test, Build (train in Snowflake), Evaluate.
  Run [51502516749](https://github.com/dan-wright-1/NorthStar-Platform/actions/runs/51502516749):
  - First attempt: refused at login (`394729`). GitHub's subject includes numeric IDs:
    `repo:dan-wright-1@126611540/NorthStar-Platform@1417475497:ref:refs/heads/main`. The
    CI user was changed to that subject.
  - Rerun: green in 1m44s. Test 28 passed; training registered `V20261224_034401` with no
    gate failures; Evaluate 12 passed, with `champion V20261223_224142 auc=0.7806;
    candidate V20261224_034401 auc=0.7806` and the fairness flag (28.9 points, Bronze 0.424
    vs Gold 0.135).
  - The new candidate's metrics match the champion's exactly: same data, same seed.
- **Rejecting a red build's candidate:** when a step fails after training registered a
  candidate, the workflow sets that version's comment to `REJECTED by CI: ...` with the run's
  link, and `08-promote-model.sql` refuses any version marked that way (`-20012`). Tested
  2026-12-24 without touching production: the exact reject command marked
  `V20261224_034401`; a dry-run copy of 08's checks (its four promotion statements swapped
  for a message) refused it and passed `V20261224_035705`; the comment was then restored.
  Not yet seen in a real failing CI run.
- **Lineage:** `TRAIN_CHURN_MODEL` now takes the commit (CI passes `GITHUB_SHA`) and records,
  in `TRAINING_RUNS.commit_sha` and in each version's metadata under `lineage`: the commit,
  the feature view (`CUSTOMER_CHURN_FEATURES V1`), the training table, when its rows were
  written, and the query that wrote them. The old no-argument procedure was dropped so there
  is no lineage-free way to train. Tested locally with the label `local-uncommitted`:
  `V20261224_042605` carries its lineage; tests 41 passed, 1 skipped (the check that the
  commit matches `GITHUB_SHA`, which runs only in GitHub Actions).
- **Deliberate-failure demo** (`lab4-failure-demo.txt`, with the three build logs beside it):
  a failing data test stopped run 51511373137 in the Test phase with no new candidate; a
  failing model test let run 51512190173 register `V20261224_044953`, fail Evaluate and
  mark it REJECTED, which 08's checks then refused (`-20012`). Both reverts were green.
  Production stayed `V20261223_224142`. All four commits are in main's history.
- **Weekly retrain task** (`14-retrain-task.sql`): `RETRAIN_CHURN_MODEL_TASK`, Monday 2 AM
  Eastern on NORTHSTAR_DS_WH, between the Sunday clean and the Monday scoring. Created
  suspended, like the other two, because the sample data never changes. It calls
  `RETRAIN_CHURN_MODEL()`, an owner's-rights procedure owned by ML_ENGINEER, which passes on
  the latest run's commit and marks its candidate "from the weekly retrain task". It never
  promotes. One run with `EXECUTE TASK` (2026-12-24, 14:48 to 14:49 Pacific) SUCCEEDED in 55
  seconds and registered `V20261224_224843` (AUC 0.7806, gates passed, commit `e570285`). The
  training table stayed owned by ML_ENGINEER, the task stayed suspended, and production stayed
  `V20261223_224142`. The first attempt to create the procedure failed with a syntax error
  (`COMMENT` must come before `EXECUTE AS`). Fixed.
- **Performance trigger:** a design only, at the end of `14-retrain-task.sql`. It would check
  real precision once outcomes are 90 days old, feature drift and the label rate. It is not
  built, because the sample data never changes, so there is nothing for it to detect.
- **Tracked tuning runs** (`15-tuning-runs.sql`, full table in `lab4-tuning-runs.txt`).
  Snowflake's experiment tracking works on this account: a probe logged and read back a run,
  once its run name was a valid SQL identifier (`probe-run` was refused). `TRAIN_CHURN_MODEL`
  now takes `max_depth`, `eta` and a tuning-run name, with defaults, so CI and the retrain
  task call it unchanged. A tuning run logs 17 parameters and 25 metrics to the experiment
  `NORTHSTAR_CHURN_TUNING`, under the names `train.py` logs to MLflow, and registers nothing.
  The same three settings as the AWS runs, plus production's, all passing the gates:

  | Run | AUC | Precision top 10% | Recall top 10% | Lift CI low | Best round | AWS AUC |
  |---|---|---|---|---|---|---|
  | depth 4, eta 0.05 | 0.7841 | 0.7167 | 0.3258 | 0.0448 | 78 | 0.7826 |
  | depth 6, eta 0.10 | 0.7835 | 0.7133 | 0.3242 | 0.0439 | 16 | 0.7770 |
  | depth 4, eta 0.10 (production) | 0.7806 | 0.7100 | 0.3227 | 0.0414 | 50 | 0.7831 |
  | depth 8, eta 0.20 | 0.7645 | 0.6967 | 0.3167 | 0.0232 | 16 | 0.7603 |

  Same winner and same loser as AWS. The numbers differ by up to 0.0065 AUC, from XGBoost
  sampling rows differently on Linux (section 6 of `aws-to-snowflake-map.md`). Depth 4 at eta
  0.05 beats the production settings on every gate metric, by 0.0035 AUC. Whether to adopt it
  is a champion-challenger decision for the write-up; nothing was changed.
  Checks after the change: 06's one-argument call still registered a candidate
  (`V20261224_231339`), the retrain task still SUCCEEDED (`V20261224_231834`, still
  suspended), and the local test suite gave 41 passed, 1 skipped. These ran on uncommitted
  code, so those runs record the commit as `local-uncommitted`.
- **Challenger check** (`96-challenger-check.sql`, read-only): the second half of the
  champion-challenger rule, a paired-bootstrap 95% interval on (challenger AUC minus champion
  AUC) using `train.py`'s own `bootstrap_lift_ci()`. Run 2026-12-24: the retrained champion
  scored 0.7806, matching production. Depth 4 at eta 0.05 gave [-0.0009, 0.0084], and depth 6
  at eta 0.10 gave [-0.0040, 0.0097]. Both intervals include zero, so neither replaces the
  champion.
- **Write-up:** `lab4-comparison.md` covers the champion-challenger rule, both retraining
  triggers, experiment tracking and lineage, the pipeline stage mapping, the DataOps and MLOps
  maturity levels, and the comparison with AWS. Lab 4 credits from 03:00 UTC on 2026-12-24:
  about 1.94 (DS 1.043, ELT 0.899), with the last hours possibly not in `ACCOUNT_USAGE` yet.
- **Failure email:** none arrived for the first two failures, because Actions emails were
  off in Danny's GitHub settings. With them on, a third deliberate failure (run 51679659483,
  reverted green in 51680038150) emailed "Run failed: Lab 4 CI - main (c644327)" to his
  inbox 20 seconds after the run failed.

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

**6. Most of this week's list is customers who already left.** Of the 1,000 listed for
2026-06-30, 716 have been away more than 180 days, and 977 also appear on a plain
"away longest" list. On the held-out customers the model still wins (213 of the top 300 left,
against 198 for the plain rule), but it earns that among people who have not been gone as long.
Leaving out anyone away over 180 days changes the list: 427 of 1,000 shared with the plain
rule, and a median of 76 days away instead of 261. **Decided 2026-12-11: they are left off
the contact list** (`07-scoring.sql`); everyone is still scored. Tested on the candidate: 1,000
listed, none lapsed. Silver now makes up 612 of the list and Bronze 288, against 261 and 681 before.

**7. The candidate passes the Lab 4 model tests, with two notes.** Of 22 run, 19 passed, 2 were
skipped and 1 failed, all three because Snowflake stores run details in `TRAINING_RUNS`
instead of a `model_metadata.json` file. The comparison with an approved model was left out
because there isn't one yet. The fairness check raised its flag: the list catches 42% of
Bronze churners and 13% of Gold.

**8. Customer tenure drifts by design.** Its PSI is 4.3, far over the 0.2 limit, because every
customer is 90 days older and the sample has no new ones. Removing the shift changes only 19
of 1,000 names. Lifetime value (0.25) is also over the limit, since it only ever grows.

## Limits to state plainly

- The agent trusts the customer ID it is given, as on AWS. A real one must take it from a login.
- The 30-day window on the credit cap is our assumption. The policy documents don't give one.
- Data metric functions, the online feature store and agent traces were not attempted.
- The AWS raw-data expiry (90 days) is not applied: it would delete the sample data.
