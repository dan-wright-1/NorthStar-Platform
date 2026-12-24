# Lab 4 on Snowflake: tests, CI/CD and XOps

Lab 4 asked for four kinds of tests, a pipeline from push to a registered model, a rule for
when a new model replaces the old one, two retraining triggers, tracked experiments, lineage
and a maturity assessment. This file has two parts. Part 1 answers the lab's own questions
under the headings the AWS assessment used (`docs/lab_4/lab4-xops-assessment.md` in the course
repo). Part 2 compares the two builds under the headings in `PLAN.md` section 5.

Every number here was produced in this account (IFYVIIU-XZB26474) on 2026-12-23 and 24, and
the file that shows it is named next to it. Paths are under `snowflake/` unless they start
with `.github/`.

---

# Part 1: the Lab 4 assessment

## Champion-Challenger

The **champion** is the default version of `NORTHSTAR_DEV.ML.CHURN_MODEL_PRODUCTION`, the
model only MODEL_APPROVER can change: `V20261223_224142`, AUC 0.7806, promoted on 2026-12-23.
A **challenger** is a candidate in `CHURN_MODEL`, registered by a CI run or the weekly retrain
task, or a setting from a tuning run.

**Rule: the challenger replaces the champion if and only if both hold.**

1. **It clears the absolute gates:** precision in the top 10% at least 0.50, recall in the top
   10% at least 0.25, and the paired-bootstrap 95% interval on (challenger AUC minus the
   recency-only baseline's AUC) has a lower bound above 0. `train.py` refuses to register a
   model that misses them, and `tests/test_model.py` checks them again on every build.
2. **It beats the champion with confidence:** the paired-bootstrap 95% interval on
   (challenger AUC minus champion AUC), on the same 3,000 held-out rows, 2,000 resamples, seed
   42, has a **lower bound above 0**.

Both conditions are yes-or-no. There is no fixed "better by 0.01" margin, for the reason the
AWS assessment gave: a fixed margin smaller than the metric's run-to-run noise rewards luck.

Separately, `test_new_model_does_not_regress_against_champion` fails any build whose candidate
scores more than **0.02** AUC below the champion. That is a do-no-harm floor, not the
promotion rule. It reads the champion's AUC from the production model's own metadata, so it
runs as DATA_ENGINEER: ML_ENGINEER, which trains, can't read production.

**Enforced vs designed.** Condition 1 and the 0.02 floor run in every build. Condition 2 is a
script the approver runs before promoting, `sql/96-challenger-check.sql`, which writes nothing.
It uses `train.py`'s own `bootstrap_lift_ci()`, the function behind the lift gate, with the
champion's scores where the baseline's would be. Automating it means calling the same code
from the Evaluate step.

**Worked examples, all run on 2026-12-24.**

| Challenger | Challenger AUC | Champion AUC | 95% interval on the difference | Replaces champion? |
|---|---|---|---|---|
| Any CI candidate (same settings) | 0.7806 | 0.7806 | the difference is exactly 0 | No |
| Tuning: depth 4, eta 0.05 | 0.7841 | 0.7806 | [-0.0009, 0.0084] | No |
| Tuning: depth 6, eta 0.10 | 0.7835 | 0.7806 | [-0.0040, 0.0097] | No |

The best tuning run is 0.0035 AUC ahead, but the interval includes zero, so on 3,000 rows that
lead could be noise. The champion stays. The green build log records the CI case:
`champion V20261223_224142 auc=0.7806; candidate V20261224_045423 auc=0.7806`
(`docs/lab4-build-green.log`).

## Retraining Triggers

Both triggers start the same thing, the task `NORTHSTAR_DEV.ML.RETRAIN_CHURN_MODEL_TASK`,
which trains a challenger and registers it if it clears the gates. Neither trigger needs
anyone to decide to retrain, and neither can promote: the rule above, and a person, still do.

**(a) Scheduled: weekly. Built.**

| | |
|---|---|
| Schedule | `USING CRON 0 2 * * MON America/New_York`, Mondays 2 AM Eastern |
| Fires it | The Snowflake task itself (`sql/14-retrain-task.sql`), on the XSMALL DS warehouse |
| Before it | `TRANSFORM_AND_GATE_TASK`, Sundays 10 PM, cleans and contract-checks new data. `CUSTOMER_FEATURES` is a dynamic table that refreshes itself daily |
| After it | `SCORE_CUSTOMERS_TASK`, Mondays 6 AM, scores with the production model, whatever the retrain registered |

The freshness test fails any build whose features are more than 48 hours old. Here that
can't happen by forgetting: the feature table refreshes itself, and the test checks that the
refresh is still running. One `EXECUTE TASK` run on 2026-12-24 SUCCEEDED in 55 seconds and
registered `V20261224_224843`, marked "Candidate from the weekly retrain task". It ran again
after the training procedure changed, and SUCCEEDED (`V20261224_231834`). The task is
suspended, like the other two, because the sample data never changes: every run would train
the same model.

**(b) Performance-based: production AUC drops. Designed, not built.**

| | |
|---|---|
| Threshold | Production AUC **below 0.7306** (champion 0.7806 minus 0.05) on **two consecutive** weekly checks |
| Measured by | A weekly task that joins the scores from 13 weeks earlier (`CHURN_SCORES`) to the labels that have since matured (`CHURN_LABELS`), computes AUC and precision in the top 10%, and writes one row per week |
| Fires it | When the threshold is crossed, the same task runs `EXECUTE TASK RETRAIN_CHURN_MODEL_TASK` |

The threshold comes from this model's numbers. The recency-only baseline scores 0.7203
(0.7806 minus the logged `auc_vs_baseline` of 0.0603), so 0.7306 is where the model has lost
most of its advantage. A drop of 0.05 is wider than the gate's lift interval
(0.0414 to 0.0792), so ordinary noise doesn't fire it, and two weeks in a row keeps one bad
week from retraining. Precision in the top 10% falling below the 0.50 gate fires it too.

**Known limit.** A churn label needs 90 days to mature, so this trigger lags by three months.
A faster proxy is input drift: a population stability index above 0.2 on
`days_since_last_purchase` against the champion's training rows. That would start the same
task. Snowflake's model monitors (`CREATE MODEL MONITOR`) compute both drift and performance on
a schedule and would replace most of the hand-written SQL. It isn't built because the sample
data never changes, so there's no drift and no new outcome to measure. The design is also
written at the end of `sql/14-retrain-task.sql`.

## Experiment Tracking and Lineage

- **Experiment tracking:** Snowflake's own experiment tracking, the experiment
  `NORTHSTAR_DEV.ML.NORTHSTAR_CHURN_TUNING`. It holds four runs, varying `max_depth` and `eta`:
  the three AWS combinations (6/0.10, 4/0.05, 8/0.20) and the production setting (4/0.10).
  Each run has 17 parameters and 25 metrics, named as `train.py` names them for MLflow. The
  full table is in `docs/lab4-tuning-runs.txt`, nothing truncated. It was written from
  `SHOW RUNS` and `SHOW RUN PARAMETERS`, the counterparts of `mlflow.search_runs`. Snowsight
  shows the same runs side by side under AI & ML > Experiments. Produced by
  `sql/15-tuning-runs.sql`.
- **Lineage:** every candidate carries a `lineage` block in its version metadata. The block
  holds the commit, the feature view (`CUSTOMER_CHURN_FEATURES` V1), the training table, when
  its rows were written, and the query that produced them. `TRAINING_RUNS` records the same
  commit. Two tests check it on every build. One checks that the block exists and matches
  `TRAINING_RUNS`. The other, in CI only, checks that the commit is the one CI built. Example:
  `V20261224_043344` records `740e955b25586f498ebdf2a16fb459ac86a754a6`, which is in main's
  history. Time Travel can read the training table as it stood at the recorded moment, while
  its retention lasts.

## Pipeline Stage Mapping

The five phases run as steps of one GitHub Actions job,
`.github/workflows/lab4-ci.yml`, on every push to main.

| Phase | Step | Where it runs |
|---|---|---|
| 1. Source | `on: push: branches: [main]` | GitHub. Markdown and `snowflake/docs/**` are ignored, so evidence commits don't retrain |
| 2. Test | "Test: data and features" | GitHub's runner: `pytest test_data.py test_features.py`, SQL against Snowflake. A failure ends the job here |
| 3. Build | "Build: train a candidate in Snowflake" | `snow sql -f sql/06-train.sql`: uploads `train.py` and trains inside Snowflake on the DS warehouse |
| 4. Evaluate | "Evaluate: model and fairness" | `pytest test_model.py test_fairness.py` against the candidate just registered |
| 5. Register | inside Build | `TRAIN_CHURN_MODEL` registers the candidate in `CHURN_MODEL` only if `train.py`'s gates pass |
| (reject) | "Reject the candidate" | Runs only if a step after registration failed. It sets the version's comment to `REJECTED by CI ...`, and `08-promote-model.sql` refuses that version |
| (human decision) | none: a person runs `08-promote-model.sql` as MODEL_APPROVER | Snowflake. ML_ENGINEER and the CI user can't touch production |

**Rationale.** GitHub Actions, because Snowflake has no CI service of its own, and the repo
already lives on GitHub. It signs in to Snowflake with no stored secret: GitHub hands the job a
short-lived OIDC token, and the Snowflake user `NORTHSTAR_CI` (`sql/13-ci-user.sql`) accepts
only tokens for this repository's main branch. That user holds DATA_ENGINEER and ML_ENGINEER
and nothing else. One job is enough for the same reason three stages were enough on AWS: the
phases pass nothing between each other but the registry, which lives in Snowflake.

**The same ordering detail as AWS.** Registration happens inside Build, before the CI-only
tests. A candidate that passes training but fails Evaluate is already registered, so the reject
step marks it, the counterpart of AWS's `post_build` setting it to `Rejected`. Evidence, in
`docs/lab4-failure-demo.txt`:

- Failure 1, a failing data test (run 51511373137): stopped in Test, and nothing was trained.
- Failure 2, a failing model test (run 51512190173): registered `V20261224_044953`, failed
  Evaluate, and marked it REJECTED. 08's checks then refused it (`-20012`).
- Both reverts were green, and production never changed.
- Failure 3 (run 51679659483) checked the alert: GitHub's "Run failed" email reached the inbox
  20 seconds after the failure. Failures 1 and 2 sent none, because Actions emails were off in
  the GitHub settings.

## DataOps Maturity

**Current level: 1 (Repeatable), with part of Level 2 in place.**

**Evidence:** the data path is code. `sql/02` to `05` load, clean, contract-check and build
features. The contract gate runs 10 checks and publishes `PROCESSED.TRANSACTIONS` only if all
pass; a planted negative order stopped it. Validation runs on every push: `test_data.py` has
20 tests on schema, grain, cleaning rules, leakage, bounds and freshness, and 20 PASSED lines
in `docs/lab4-build-green.log`. Unlike AWS, the features refresh themselves:
`CUSTOMER_FEATURES` is a dynamic table that refreshes daily, and the freshness test fails if
those refreshes stop.

It is not Level 2 because the front of the chain isn't scheduled. `TRANSFORM_AND_GATE_TASK` is
built with its schedule, but suspended, because the sample data never changes. And if a task
failed, nobody would hear: none has an error notification.

**Gap to Level 2:** a real weekly data drop, and failure alerts on the tasks.

**Top priority investment:** give the three tasks an error notification (a notification
integration to email), then resume them when new data arrives each week.

## MLOps Maturity

**Current level: 2 (Automated).**

**Evidence:** a push to main runs test, train, evaluate and register with no manual step: 12
CI runs, 9 green and 3 deliberate failures. The gates are code:
- 14 model and fairness tests passed in the green build, including the champion regression
  check and the fairness flag (a 28.9-point recall gap between tiers, reported as a warning).
- The failure path is measured, not claimed: a candidate rejected by CI, refused by 08, and
  the failure email received.
- Every candidate records its lineage.
- The weekly retrain exists as a task and ran successfully, but is suspended.

**Gap to Level 3:** nothing measures the model in production, so only a push, or the schedule
once it's resumed, can start a retrain. The performance trigger is designed, not built.
Promotion also still depends on a person running the challenger check by hand.

**Top priority investment:** a model monitor on the production model's weekly scores, with the
AUC and drift thresholds above wired to `EXECUTE TASK`.

---

# Part 2: comparing the two builds

## 0. Assumptions in play

- **A1 (the data is already in Snowflake)** carries most of this lab. Training, testing and
  registering all happen where the data is. On AWS, CI trained on a copy in S3, behind a
  SageMaker training job.
- **A4 (it's AWS-native vs Snowflake-managed, not AWS or Snowflake)** shows in the CI choice.
  The pipeline runs on GitHub Actions, which neither platform owns. On AWS the same course
  allowed GitHub Actions too.
- Under **S3 (an AWS-mature org)** the answer flips: CodePipeline, SageMaker Pipelines and the
  IAM roles would already exist, and rebuilding them on Snowflake would be a cost before it
  was a saving.

## 1. What I built

- **Code:** 1,070 lines in new files:
  - the test suite (652 lines: four test files, `conftest.py` and `requirements.txt`), with
    42 tests: data 20, features 8, model 10, fairness 4;
  - the workflow (120 lines);
  - four SQL scripts: `13`, `14`, `15` and `96` (298 lines).
  
  Plus 107 changed lines in `06` and `08`.
- **Snowflake objects:**
  - the user `NORTHSTAR_CI`;
  - the procedure `RETRAIN_CHURN_MODEL` and the task `RETRAIN_CHURN_MODEL_TASK`;
  - the experiment `NORTHSTAR_CHURN_TUNING`;
  - the `commit_sha` column on `TRAINING_RUNS`;
  - a new `TRAIN_CHURN_MODEL` that takes the commit and the tuning settings;
  - the grant of `CREATE EXPERIMENT` on the ML schema to ML_ENGINEER.
- **Commits:** 14 on main for Lab 4 before this write-up, including six demo commits (three
  deliberate failures and their reverts) kept as evidence.
- **Time spent:** not tracked. The work ran over 2026-12-23 and 24.

## 2. Outcome vs implementation

The outcome Lab 4 required: no model reaches the registry or production unless tested, every
model traceable to its code and data, a failure that stops the line and tells someone, and
retraining that doesn't wait for a person to remember.

| Outcome | AWS | Snowflake |
|---|---|---|
| Tests run on every push | CodeBuild runs pytest against Athena and S3 | GitHub Actions runs pytest against Snowflake SQL |
| Training in the pipeline | SageMaker Pipeline, spot training job, `churn_model.train()` | A Python procedure in the warehouse, running `train.py` unchanged |
| Registered, not live | Model package `PendingManualApproval` | A candidate in `CHURN_MODEL`. Production is a separate model only MODEL_APPROVER can change |
| A failed build leaves nothing approvable | `post_build` sets the package to `Rejected` | The reject step marks the version, and 08 refuses it |
| Failure alert | CloudWatch alarm, SNS email | GitHub's failure email |
| CI sign-in | CodeStar connection | OIDC workload identity: no secret anywhere |
| Experiment tracking | MLflow App | Snowflake experiment tracking |
| Weekly retrain | EventBridge Scheduler (designed) | A Snowflake task (built, suspended) |

## 3. What disappeared

- **No separate CI and training stack:** no CodePipeline or CodeBuild project, no
  CloudFormation stack, no CI IAM roles, no SageMaker Pipeline definition.
- **No training-job quota:** the AWS pre-lab spent a step on raising the SageMaker training
  quota. Training here runs on a warehouse that already exists.
- **No port of the training code:** AWS needed Lab 3's code copied into
  `churn_model.train()` with container-safe imports. Here `train.py` runs unchanged.
- **No artifact hand-offs:** no copying model files to S3 between steps. The registry is in
  the same place as the data.
- **No alarm wiring:** no CloudWatch alarm, SNS topic or confirmation link. The trade is that
  the alert now depends on each person's GitHub notification settings, which is how failures 1
  and 2 went unnoticed.

## 4. What got harder

- **The OIDC subject.** GitHub sends a subject with numeric repository and owner IDs, not the
  readable name in its docs, so the first CI login was refused (`394729`) until the user was
  changed to match.
- **No approval status.** Snowflake's registry has no "pending" or "rejected" state. Approval
  is a second model only MODEL_APPROVER owns, and rejection is a comment that 08 checks. It
  works, and it's stricter than AWS, but it's built by hand.
- **Rights and ownership.** A task owned by SYSADMIN calling a caller's-rights procedure would
  have made SYSADMIN the owner of the training table, locking CI out. Avoiding that took an
  owner's-rights wrapper.
- **Procedure signatures.** A procedure's argument list is part of its name. Each signature
  change needed an explicit `DROP`, or a one-argument call would have become ambiguous.
- **Small sharp edges:**
  - experiment run names must be SQL identifiers (`probe-run` was refused);
  - `COMMENT` must come before `EXECUTE AS` in `CREATE PROCEDURE`;
  - the regression test has to run as DATA_ENGINEER, because the training role can't see
    production.

## 5. Cost

**Measured.** From 03:00 UTC on 2026-12-24, just before the first CI run, to the last hour in
`ACCOUNT_USAGE` (15:00 Pacific on 2026-12-24), Lab 4 used:

| Warehouse | Credits |
|---|---|
| NORTHSTAR_DS_WH | 1.043 (training) |
| NORTHSTAR_ELT_WH | 0.899 (tests and checks) |
| **Total** | **about 1.94** |

`ACCOUNT_USAGE` lags by up to a few hours, so the last runs may not be counted yet. GitHub
Actions used 21 minutes over 12 runs, free for a public repository. I don't have a measured AWS
cost for Lab 4 to put beside it.

**At NorthStar's size (an estimate, not measured).** NorthStar has 2.1 million customers, 210
times the sample's 9,999. If training time grows in proportion, a training run that takes
about 30 seconds on XSMALL today would take about 105 minutes: roughly 1.75 credits, at 1
credit an hour.

A weekly retrain plus about 20 CI builds a month comes to about 25 runs, or about 44 credits a
month. At an assumed $3 a credit, that's about $130 a month. Two adjustments would change that:
- A Snowpark-optimized warehouse is the right home for training at that size.
- CI should train on a sample and leave the full-size training to the weekly task, which would
  cut most of it.

## 6. Governance

- **CI holds no credentials.** There's no password, key or token in GitHub or the repo. The
  Snowflake user accepts only GitHub tokens for this repo's main branch, and holds two roles.
- **Separation of duties held under test.** CI and ML_ENGINEER can register candidates, but
  not change production. Only MODEL_APPROVER promotes, and 08 refuses CI-rejected versions.
  On AWS, approval ran as the account admin.
- **Evidence logs checked before committing.** The OIDC token appears only as `***`, with no
  email addresses.
- **Data stays put.** Training and tests read customer features in place. Nothing is copied
  out to a runner except test counts and metrics.
- **GDPR, CCPA and FCRA** aren't changed by this lab. The model's inputs are behavioural
  features keyed by customer ID, as in Lab 3, and the experiment stores only settings and
  metrics. The PII controls from Labs 1 and 2 still apply.

## 7. Lock-in and portability

- **Carries over anywhere:** `train.py` (unchanged since AWS), the shape of the tests
  (pytest), and the workflow (GitHub Actions).
- **Snowflake-specific:** the SQL inside the tests; the training procedure and model registry
  calls (`MODEL(...)!PREDICT`, `log_model`); the tasks; experiment tracking; the OIDC user.

Moving off Snowflake would mean rewriting the SQL in the tests and the glue around training,
not the model or the test logic. That's about the same exposure AWS had to SageMaker Pipelines
and CodePipeline.

## 8. Verdict for NorthStar

For this layer, under S1 (NorthStar as written): **Snowflake, with GitHub Actions as the CI.**
The pipeline is shorter, because it trains where the data is. It holds no secrets. And it
enforces separation of duties more tightly than the AWS build did.

What would change this answer:
- **Cost at full size,** if CI keeps training on the whole data set (train on a sample in CI).
- **A need for training beyond what a warehouse can do,** such as GPUs or very large models.
  That would point to Snowflake's container runtime, or back to SageMaker.
