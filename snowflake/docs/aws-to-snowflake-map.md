# AWS to Snowflake: what each lab became

Each part of the AWS build (the course repo, dan-wright-1/cs401r-dwrigh63) next to what replaced
it on Snowflake. AWS paths are in the course repo. Snowflake paths are under `snowflake/` in
this repo.

Written in December 2026, before the model was promoted. The map below is kept as written; the
next section lists what has changed since.

## Changed since this was written

- **Promotion (7):** MODEL_APPROVER promoted `V20261223_224142` with `08-promote-model.sql` on
  2026-12-23. It is the production model.
- **Scoring (8):** `CHURN_SCORES` is no longer empty: 9,999 customers scored, 716 of them
  lapsed, and 1,000 on the contact list, none lapsed.
- **Lab 4 tests (7, 12):** the pytest suites now live in this repo, in `snowflake/tests/`: 42
  tests on data, features, the model and fairness. `.github/workflows/lab4-ci.yml` runs them on
  every push to main, trains a candidate in between, and marks the candidate REJECTED if a
  later step fails.
- **New scripts:** `13-ci-user.sql` (the GitHub Actions user, which signs in with no stored
  secret) and `14-retrain-task.sql` (the weekly retrain task, created paused).
- **The lapsed-customer check (12):** it was SKIP because scoring hadn't run. Scoring has run
  since, so it can now give a result.
- **Paths (13):** `PLAN.md`, `docs/`, `probes/` and `scripts/` are all under `snowflake/`.

## 1. Account, access and compute (Lab 1)

| | |
|---|---|
| **AWS** | Terraform in `infrastructure/modules/`: vpc (subnets, NAT gateway), iam (DataEngineer, MLEngineer, ModelMonitor roles), storage (encrypted, versioned S3 bucket with expiry rules), sagemaker (Studio domain). The environments in `infrastructure/environments/` wire those modules together: dev (real AWS), local (LocalStack). Helper scripts in `scripts/`: `bootstrap-state.sh` sets up Terraform state, `verify-lab1.sh` checks the build. |
| **Snowflake** | `00-cli-user.sql`: the key-pair service user the CLI signs in as. `01-foundation.sql`: four warehouses (ELT, DS, BI, SERVICE), the NORTHSTAR_DEV database with six schemas, eight roles, and cost-center tags. 98 and 99 were one-time scripts that merged in the Day-1 setup and then removed its duplicates. |
| **Difference** | There's no network layer to build, because Snowflake runs none of your own servers. The scripts are plain SQL, not Terraform; the plan suggested Terraform, but I didn't build it. The roles go further than AWS: MODEL_APPROVER, MARKETING, ANALYST, CS_AGENT and CS_TEAM have no AWS counterpart, since AWS ran approvals as the account admin. Data history: AWS's S3 expiry rules are replaced by Snowflake's built-in history, which keeps changed or deleted data recoverable for 30 or 60 days. AWS's 90-day raw-data expiry isn't applied, because it would delete the sample data. |

## 2. Raw data (Lab 2)

| | |
|---|---|
| **AWS** | `northstar-raw-sample.csv` uploaded to S3 `raw/`, and a Glue crawler that registers it in the data catalog. |
| **Snowflake** | `02-seed-raw.sql` loads the same file into `RAW.TRANSACTIONS_RAW` (163,255 rows), stored as text, as it arrived. The script checks seven expected counts against the file, and all seven match. |

## 3. Cleaning and the data contract (Lab 2)

| | |
|---|---|
| **AWS** | `glue-scripts/transform.py` (a Spark job). The contract is described in `docs/lab_2/lab2-data-contract.md`. |
| **Snowflake** | `03-transform-and-gate.sql`. `TRANSACTIONS_CLEAN_V` holds the cleaning rules. `TRANSFORM_AND_GATE` runs 10 contract checks, logs each run in `CONTRACT_RESULTS` (40 rows, from 4 runs), and publishes `PROCESSED.TRANSACTIONS` (157,627 rows) only if every check passes. A task runs it Sundays at 10 PM Eastern, currently paused. |
| **Tested** | A planted negative order stopped the run, and the published table was unchanged. |

## 4. Features and labels (Lab 2)

| | |
|---|---|
| **AWS** | `glue-scripts/feature_engineer.py` writes features to the SageMaker Feature Store, both offline and online. |
| **Snowflake** | `04-features.sql`. `AS_OF_DATES` lists two snapshot dates: April 1 for training and June 30 for scoring. `CUSTOMER_FEATURES` is a table Snowflake keeps up to date itself, with 9,999 customers per date (19,998 rows). `CHURN_LABELS` is a view recording who didn't buy in the following 90 days. |
| **Parity** | Same customer count, same 22.0% churn rate, same 11 features. The AWS data fingerprint can't be matched, because Spark rounds about 686 borderline averages differently. Your unchanged training script on the same machine still gives exactly the AWS model metrics. |

## 5. Feature Store (Lab 2)

| | |
|---|---|
| **AWS** | `infrastructure/modules/feature_store`: a feature group with copies in offline and online stores. |
| **Snowflake** | `05-feature-store.sql` registers `CUSTOMER_CHURN_FEATURES` V1 as a pointer to the features table. Nothing is copied, so there's nothing to keep in sync. |
| **Gap** | There's no online store for millisecond lookups. I didn't attempt one, and the trial may not allow it. |

## 6. Training (Lab 3, Track A)

| | |
|---|---|
| **AWS** | `models/churn/train.py`, run on SageMaker or locally, with MLflow tracking. `compare_models.py` and `test_feature_query.py` are helper scripts. |
| **Snowflake** | `06-train.sql` uploads the same `train.py`, unchanged, to the `ML.CODE` stage. It runs inside the `TRAIN_CHURN_MODEL` procedure on the DS warehouse, which pulls the training data from the Feature Store. Each run is saved to `CHURN_TRAINING_SET` and `TRAINING_RUNS`, and the model is registered as `CHURN_MODEL` version `V20261211_174431`. |
| **Result** | AUC 0.7806 against AWS's 0.7831. The gap comes from XGBoost sampling rows differently on Linux; with sampling off, the two machines match to six decimal places. The two helper scripts aren't ported. |

## 7. Review and approval (Lab 3; Lab 4 adds tests)

| | |
|---|---|
| **AWS** | The SageMaker model registry, where versions wait for manual approval. Approval ran under the account admin, the weak spot named in Lab 5. |
| **Snowflake** | `92-model-review.sql` (read-only): quality gates, results by loyalty tier, a check for future data leaking into training, drift per feature, and a preview of the list. `08-promote-model.sql` lets MODEL_APPROVER copy a version into its own `CHURN_MODEL_PRODUCTION`, which the trainer can't touch. It refuses unknown versions and versions that failed their checks, and it also handles rollback. |
| **Status** | Not promoted. Your Lab 4 model tests passed on this version, except for one metadata-file test that doesn't apply to Snowflake. |

## 8. Weekly scoring and the marketing list (AWS did this in Lab 5)

| | |
|---|---|
| **AWS** | A real-time endpoint with a canary rollout. Your own Lab 5 plan says weekly batch scoring was the better fit. |
| **Snowflake** | `07-scoring.sql`. `SCORE_CUSTOMERS` refuses to run without an approved model and writes `CHURN_SCORES`, currently empty. The secure view `WEEKLY_CHURN_LIST` is all MARKETING can see. A task runs it Mondays at 6 AM Eastern, currently paused. |
| **New** | The list leaves out customers gone more than 180 days. This rule isn't in the AWS version. |

## 9. Reports for analysts (no AWS counterpart)

`10-reporting.sql` holds `REPORTING.MONTHLY_REVENUE` and `REVENUE_BY_CHANNEL`, built from the
real transactions. ANALYST sees totals only, on the BI warehouse. This came from the Day-1 merge.

## 10. Customer service agent (Lab 3, Track C)

| | |
|---|---|
| **AWS** | `agent/tools.py` holds the four tools and their rules. `agent/lambda/handler.py` connects them to AgentCore, which `infrastructure/environments/agent` sets up, including `system_prompt.md` and `tool_definitions.json`. Testing: `run_eval.py`, `policy_tests.py`, `harness_client.py`, `rescore_history.py`, plus `evaluation/evaluation_harness.py`. Also `agent-converse/`, an alternative agent on Bedrock's Converse API with `policy_retriever.py`, and `northstar-policy-docs/` (4 files). |
| **Snowflake** | `09-service-tools.sql`: `CUSTOMERS`, `ORDERS`, `CREDIT_LEDGER`, `RETURNS` and `ESCALATIONS` tables; four procedures (`LOOKUP_ORDER`, `INITIATE_RETURN`, `APPLY_LOYALTY_CREDIT`, `ESCALATE_TO_HUMAN`); and `POLICY_DOCS` (44 sections loaded from the `POLICY_FILES` stage). CS_AGENT can call the procedures but read no table. |
| **Better than AWS** | The credit cap now applies per customer over any 30 days, not per conversation. The second of two $40 credits is refused, where AWS allowed it. With five requests at the same moment, only one went through. |
| **Missing** | The language model itself (Cortex Agent), policy search (Cortex Search), the system prompt and the evaluation harness. All are blocked until the trial account has a credit card. |

## 11. Cost and governance (AWS: Lab 1 budget alarm, Lab 7 Cost Explorer)

- **Spending caps:** `probes/01-resource-monitor.sql` holds the trial-wide 80-credit cap.
  `11-resource-monitors.sql` adds a 5-credit weekly cap on BI, confirmed by your run.
- **Account budget:** `12-budget.sql` hasn't been run.
- **Cost views:** `93-cost-visibility.sql` and `94-day30-health.sql`.
- **Day-1 docs:** the runbook, results log and screenshot list are in `docs/day1-activation/`.
- **No teardown:** AWS needed `teardown-lab2.sh` and `teardown-lab3.sh` because idle
  infrastructure bills. Snowflake warehouses suspend after 60 seconds, so only storage bills
  while idle, and the data is small.

## 12. Checks (AWS: verify-lab*.sh; Lab 4's pytest suite is in the course repo)

- `90-verify.sql`: 20 checks. Each role reaches only its own data and warehouse, the model gate
  holds, and lapsed customers stay off the list. That last check is SKIP until scoring runs.
- `91-verify-service.sql`: 10 checks, run as the agent's own role.

## 13. Docs

- `PLAN.md`: the design, the AWS-to-Snowflake mapping, the decision log and the Labs 4–7 roadmap.
- `docs/build-results.md`: what ran and what was found.
- Diagrams: Lab 1, Lab 2 and the Labs 2–3 data-movement picture. `docs/icons/` holds 312 brand
  icons, exported by `scripts/export_icons.ps1`.
