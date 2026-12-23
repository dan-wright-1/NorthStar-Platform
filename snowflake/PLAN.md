# NorthStar on Snowflake — Parallel Track Plan

A second implementation of the CS 401R NorthStar platform, rebuilt on Snowflake one lab
at a time. This snowflake folder is out of scope if we are working on a lab.


The goal is to compare the two stacks honestly, not to replace the graded AWS
work. This document is the design. What has been built and verified so far is in
[docs/build-results.md](docs/build-results.md): the core platform, built 2026-12-11 and rebuilt
in a second account on 2026-12-23. To check it yourself, follow
[sql/95-checking-guide.sql](sql/95-checking-guide.sql).

**Accounts.** The platform now runs in `IFYVIIU-XZB26474` (AWS us-west-2), since 2026-12-23.
The first account, `GDTDAUY-SP96076` (AWS us-east-2), is out of reach until Danny can reach
the one network its login policy allows (D13). Its objects were left as they were. Dated
findings below describe the account they were found in.

> **Why this track makes sense for NorthStar:** the case overview says NorthStar *already
> runs Snowflake* as its warehouse, fed by nightly ETL. The course puts "the Snowflake
> integration" out of scope and picks AWS. A real architect would be asked on day one:
> *"Why not build the AI platform where the data already lives?"* This track tests that
> question with working code.

> **Guiding principle: compare best to best.** Don't mirror the AWS architecture. For
> each lab, take the *outcome* the lab requires (e.g. "access boundaries between data
> tiers", "versioned, recoverable data") and build it the way Snowflake would. A
> faithful copy of an AWS design running on Snowflake makes Snowflake look worse than it
> is, and tells us nothing. Where the native approach differs from AWS, that difference
> is the comparison.

---

## 0. Assumptions and the decision case

### Stated assumptions

The rebuild's conclusions only hold under these. Every comparison write-up should say
which of them a result depends on.

| # | Assumption | Source | If it were false |
|---|---|---|---|
| **A1** | **The data already lives in Snowflake.** NorthStar's POS, e-commerce, CRM and loyalty data land in a Snowflake warehouse through nightly ETL. | Case overview, "Data Architecture (Current State)" | The AWS build has to copy that data into S3 first: a second copy, a second pipeline, and two places to govern. If the data were in S3, Snowflake would have the copying problem instead. |
| **A2** | **The team already knows Snowflake**: SQL, roles, warehouses, the existing ETL. | Implied by A1: someone runs that warehouse today | The learning curve, hiring, and on-call burden move to whichever platform the team doesn't know. |
| **A3** | **The AI platform is new.** No AWS ML estate (SageMaker pipelines, Glue jobs, IAM conventions) exists to reuse. | Case overview: "the AI infrastructure that does not yet exist" | Existing AWS investment becomes a switching cost Snowflake has to overcome. |
| **A4** | **This isn't AWS *or* Snowflake.** Snowflake runs on AWS (both accounts so far: us-east-2, then us-west-2). The real choice is AWS-native services vs Snowflake-managed services, often with AWS still underneath. | This account | n/a: a framing correction, not a bet |

The course states "NorthStar has approved AWS as the cloud provider." Under A4 that
approval doesn't rule Snowflake out, since Snowflake on AWS is still AWS.

### The decision depends on where you start

A strong case says *when* the answer changes. A case that says "Snowflake always wins"
reads like a vendor pitch. Three starting points to argue, each with its own default:

| Scenario | Starting point | Default answer | Why | What would change it |
|---|---|---|---|---|
| **S1: NorthStar as written** | A1–A3 true | **Build on Snowflake** | No data copying, one governance model, skills already exist, and there's no network layer to run (Labs 1–2 evidence) | A hard requirement Snowflake can't meet (e.g. real-time serving latency, a model that won't run in its runtimes) |
| **S2: Greenfield** | No data platform yet | **Depends on the workload** | Snowflake: SQL-first analytics and ML on tabular data, low ops. AWS: custom or deep-learning ML, real-time systems, broad service choice | Team skills; mix of tabular vs unstructured or real-time workloads |
| **S3: AWS-mature org** | Data in S3, team skilled in AWS | **Stay on AWS** unless the case clears a high bar | Switching costs (migration, retraining, rewriting IAM and pipelines) are real and come first; the benefits arrive later | Ops or governance burden on AWS measured as larger than the switching cost; a hybrid (Iceberg tables shared between both) may beat a full switch |

### Building the case, lab by lab

Each lab's comparison (§5) adds evidence to this table. By the end it becomes the
recommendation to NorthStar's CDO and CFO.

| Factor | Question it answers | Evidence so far |
|---|---|---|
| Data gravity | How much data movement does each platform need? | A1: Snowflake needs none; AWS needs an S3 copy + ETL |
| Ops burden | How much infrastructure do you run? | Lab 1–2: network layer, crawler, offline-store sync all disappear |
| Governance | One policy model, or several to keep in sync? | Lab 2: Snowflake uses grants + masking + DMFs; AWS uses IAM + CloudWatch, and would need Lake Formation for column-level masking (not built in the labs) |
| Cost | Total cost at NorthStar scale, not trial scale | Pending: needs the weekly metering data |
| Skills | Who can build and run it on day one? | A2 |
| Capability gaps | What can't one platform do? | Trial blockers so far (online features, DMFs); real-time serving TBD (Lab 5+) |
| Lock-in | How hard is it to leave? | Open: Iceberg as the mitigation to evaluate |

### Outcome contract (Labs 1–3)

Matching the AWS architecture is not the target. Matching the business outcomes is. Labs 1–3
are one value chain: **governed customer data → features you can trust → a ranked churn
list and an agent that follows policy**. Lab 3 is where the chain first pays off, and Labs
1–2 matter because Lab 3's numbers depend on them.

"Outcome parity" is defined by the tests below. They don't depend on the platform, and both
builds must pass them. A course requirement that isn't one of these tests is how AWS gets
there, and isn't rebuilt.

| Lab | Business outcome | Acceptance test (same on both platforms) | Snowflake-native way |
|---|---|---|---|
| 1 | A cost-capped workspace where PII tiers are separated by least privilege, rebuildable from code | ML role is denied a query on `RAW`/`PROCESSED`; spend cap fires; rebuild from the repo | Schemas as zones, database roles, resource monitor (probe 01), DCM or Terraform (D6) |
| 2 | Leakage-free, contract-checked features ready before the weekly run | **Same `data_sha256` over the 9,999-customer feature set as the AWS graded run** (`0ce8644a…`); contract assertions pass; no post-T data | Dynamic tables, swap-gated contract table, Feature Store `FeatureView` |
| 3A | A churn ranking that provably beats recency, with a human gate before production | On the same split, metrics within the D10 tolerance of AWS (AUC 0.7831, P@10% 0.74, lift CI [0.040, 0.080]); P@10% ≥ 0.50, R@10% ≥ 0.25, lift CI excludes 0; one chain of numbers; nothing scores in production without approval | Notebook on Container Runtime: `generate_training_set` → XGBoost → Model Registry |
| 3C | An agent that resolves routine contacts, holds policy under pressure, and can't overspend credits | The course harness unchanged (5 scenarios + injection) through a new `invoke_fn`; the 7 policy cases **plus split-credit denied**; a trace per tool call; cost per run | Cortex Agent; tools = Cortex Search (policy), SQL (orders), stored procedures (return, credit, escalate) |

The Lab 2 hash match is the cheapest strong parity test. If the features hash the same,
feature parity is proven, and model parity follows from the same training code (up to the
XGBoost version, as the Lab 3 handout notes).

**Not rebuilt because they're AWS implementation details:** VPC/NAT/SGs and the Glue NETWORK
connection; "Athena under your own creds, not MLEngineer" (an IAM workaround; the outcome is
that the training data can be traced back to the feature platform, and the native evidence
is the `generate_training_set` query ID plus lineage); MLflow App vs Tracking Server (a cost
trap only AWS has); endpoints; the separate Terraform root for the 6.x provider; harness
log-group cleanup.

**Where Snowflake changes the answer:**
1. **The split-credit hole closes natively.** On AWS, Cedar checks each call alone, so two
   $40 credits pass, and closing it needs temporal policies a harness can't use today. Here,
   `apply_loyalty_credit` is an owner's-rights procedure that checks `SUM(amount)` in a
   `CREDIT_LEDGER` table (scope: D11) and inserts in the same transaction. The agent role
   gets `USAGE` on the procedure and no write access to the ledger. Trade-off: it's code,
   not a declarative policy like Cedar. The isolation comes from the role boundary.
2. **Scoring happens where marketing already reads.** The Monday 6 AM list is
   `model.run()` in a scheduled Task writing a table. No endpoint, no batch transform, no
   copy back.
3. **Conversation logs fall under one set of rules.** The AWS harness log group kept full
   conversations with no retention limit. Agent traces land in an event table covered by
   the same masking and retention as customer data (GDPR/CCPA).
4. **Model approval is the weak spot.** The registry has no `PendingManualApproval` status.
   Design: a `PRODUCTION` alias or tag only an approver role can set, and the scoring task
   reads only that alias. Probe first: logging a version and setting an alias may both
   need ownership of the model, which would put both on the same role.

---

## 1. The mental-model shift (read this first)

| | AWS (what you built) | Snowflake |
|---|---|---|
| **Shape** | You put a platform together from separate services (S3, Glue, IAM, VPC, SageMaker) and connect them | You get one platform; you create *objects* inside it (databases, warehouses, roles, tasks, models) |
| **Storage vs compute** | Separate services, separate bills | Separate inside one product: storage is always there, compute (a **warehouse**) starts and stops on demand |
| **Language of the platform** | API calls + IAM JSON | SQL. Almost every object can be created with `CREATE ...` and secured with `GRANT ...` |
| **Security boundary** | Network (VPC, subnets, SGs) + IAM policies | Identity + RBAC. There is no VPC to design. Access is controlled through roles and network *policies*, not network topology |
| **Billing unit** | Per-service (instance-hours, DPU-hours, GB-months, tokens) | **Credits**. Warehouses burn credits per second while running; serverless features (tasks, dynamic tables, Cortex) burn credits on their own meters |

**The key idea:** a warehouse is *just compute*. It doesn't hold your data. An X-Small
warehouse uses 1 credit/hour, is billed per second with a 60-second minimum, and can
auto-suspend after 60 seconds idle. Each size up doubles the rate. Most of your cost
control comes from keeping warehouses small and setting `AUTO_SUSPEND` short.

---

## 2. Account facts to confirm before designing anything

Check each of these in Snowsight and write the answers into §9. Several design choices
depend on them.

The answers in the table are for the first account. For the current account, checked so far:
AWS us-west-2, and the edition supports tags, since `01` created the cost-center tag (Enterprise
or higher). Trial status, end date and AI features haven't been checked there yet.

| Check | How | Why it matters |
|---|---|---|
| **Edition** | Snowsight → Admin → Accounts (or the trial welcome email) | **Enterprise or higher is required** for Feature Store, data metric functions (the data-contract equivalent), masking/row-access policies, object lineage, and Time Travel beyond 1 day. If you chose Standard, consider re-signing up as Enterprise *before* you put work in. |
| **Cloud + region** | `SELECT CURRENT_REGION();` | Ideally AWS `us-east-1`/`us-west-2`, so Cortex model availability is good and an AWS↔Snowflake comparison is like-for-like. |
| **Trial end date** | Snowsight → Admin → Billing | **Confirmed: 120 days, ending 2027-02-01** (longer than the standard 30-day trial). Plan for whichever ends first: the date or the $400. When a trial ends, the account is **suspended**: you can log in but can't run anything. Keep everything in code in this repo so you can rebuild in a new account. |
| **AI features enabled?** | `SELECT AI_COMPLETE('claude-haiku-4-5', 'hi');` (us-east-2 reaches Claude only via cross-region inference) | **Cortex AI features are disabled on self-service trials until you add a credit card.** Without one, the Lab 3 equivalent (Bedrock → Cortex) can't run. Decision in §9. |
| **Cross-region inference** | `SHOW PARAMETERS LIKE 'CORTEX_ENABLED_CROSS_REGION' IN ACCOUNT;` | Controls which LLMs you can call. `DISABLED` limits you to models hosted in your region. |

**Things trial accounts cannot do at all** (per Snowflake docs): external network access,
hybrid tables, outbound private connectivity, Openflow, and Snowpark Container Services
*except for notebooks*. That last one matters a lot. See the Lab 5+ gap in §4.

---

## 3. Guardrails first: the equivalent of your AWS budget alarm

Do this **before** anything else, just like `aws-account-setup.md` (course repo) set up budgets first.
It's the only part of this plan worth running now:

```sql
USE ROLE ACCOUNTADMIN;

-- $400 ≈ ~130 credits at Enterprise list price (~$3/credit, varies by region/edition).
-- Cap warehouse spend well below that and leave room for serverless + storage.
CREATE RESOURCE MONITOR northstar_trial_guard
  WITH CREDIT_QUOTA = 80
       FREQUENCY = NEVER          -- one total cap for the whole trial, not monthly
       START_TIMESTAMP = IMMEDIATELY
  TRIGGERS ON 50 PERCENT DO NOTIFY
           ON 75 PERCENT DO NOTIFY
           ON 90 PERCENT DO SUSPEND            -- let running queries finish
           ON 100 PERCENT DO SUSPEND_IMMEDIATE;

ALTER ACCOUNT SET RESOURCE_MONITOR = northstar_trial_guard;
```

> **Verified 2026-10-04:** attached at `ACCOUNT` level, triggers fire, suspended
> warehouses can't resume. The monitor reacted **~15 min late**, so keep the 90% suspend
> buffer. See [probes/01-resource-monitor-results.md](probes/01-resource-monitor-results.md).

> **Current account:** this guard wasn't recreated there. `11-resource-monitors.sql` created
> `NORTHSTAR_ACCOUNT_RM` (20 credits a month), but it isn't attached to the account. NorthStar caps
> only the BI warehouse. Whether the badge labs left any other monitor is step 1 of the
> [checking guide](sql/95-checking-guide.sql). Attaching it covers every warehouse, the badge labs' included, so that's
> Danny's decision.

**Lesson: what this does *not* protect.** Resource monitors only limit
**warehouses**. Serverless compute (tasks without a warehouse, dynamic table refresh,
Snowpipe, search optimization), **Cortex AI calls**, and storage don't count toward
it. That's the same lesson as AWS budgets (they alert, they don't stop spending), with a
different blind spot. Check total spend weekly:

```sql
SELECT usage_date, service_type, ROUND(SUM(credits_used), 2) AS credits
FROM SNOWFLAKE.ACCOUNT_USAGE.METERING_DAILY_HISTORY
GROUP BY 1, 2 ORDER BY 1 DESC, 3 DESC;
```

Also set up now:
- **MFA on your login user.** Use passkey/authenticator, not Duo (Duo isn't available on trials).
- **A working user that isn't ACCOUNTADMIN.** ACCOUNTADMIN is like the AWS root user:
  use it for billing and monitors only.
- **Key-pair authentication** for the CLI and Terraform. Snowflake is phasing out
  password-only sign-in, so programmatic access should use keys from the start. Keep the
  private key outside the repo (e.g. `~/.snowflake/keys/`) and add `*.p8` to
  `.gitignore`. The course repo's `scripts/check-secrets.sh` would catch it too.

---

## 4. AWS → Snowflake mapping

### Labs 1–2 (built on AWS; concrete)

| Lab item | AWS implementation | Snowflake equivalent | What changes |
|---|---|---|---|
| **Network** | VPC, public subnet, IGW, route table, SG | *Nothing to build.* No network policy (D13) | Lab 1 A2 and Lab 2 Task 1 (private subnet + NAT ≈ $32+/month) mostly disappear. **The biggest trade-off of the track.** You give up control and gain zero ops work. |
| **Storage zones** | 1 bucket, prefixes `raw/ processed/ features/ artifacts/` | Database `NORTHSTAR_DEV`, one schema per zone: `RAW` (as-is `TRANSACTIONS_RAW` table; its one-time seed stage is out of scope, D12), `PROCESSED` (tables), `FEATURES` (Feature Store), `ML` (`@ARTIFACTS` stage + Model Registry) | S3 prefixes do two jobs: storing files and marking zones. Snowflake separates them: **stages hold files, schemas mark zones**. Test: *will anything query it with SQL?* Yes → table. A file something else reads → stage. Keeping `processed`/`features` as files on stages would give up pruning, Time Travel, masking/DMFs, lineage and Feature Store. Optional exercise: **Iceberg tables** if open, multi-engine files are the goal. |
| **Versioning** | S3 versioning | **Time Travel** (1 day Standard, up to 90 Enterprise) + 7-day Fail-safe; `UNDROP` | Built in. Versioning works on tables, not files. |
| **Encryption / public block** | SSE-S3, public access block | Always on; tables can't be made public | Nothing to configure, and nothing to show in a screenshot. |
| **Lifecycle rules** | S3 expiry by prefix | No TTL on tables. Use `DATA_RETENTION_TIME_IN_DAYS` for Time Travel, a scheduled **Task** that deletes rows older than 24 months, `PURGE = TRUE` on `COPY` for staged files | You write retention as code. Good discussion point for the 24-month retention policy. |
| **IAM roles** | MLEngineer / DataEngineer / ModelMonitor | Account roles with the same names, granted to *functional* roles, using schema-level `GRANT`s. Database roles if you want them scoped | Least privilege is written as `GRANT SELECT ON ALL TABLES IN SCHEMA ...` plus **future grants**, instead of IAM JSON. Usually easier to read and check. |
| **SageMaker Studio domain** | Domain + user profile + idle shutdown | **Snowflake Notebooks** (on Container Runtime) or Snowsight Workspaces | No domain to provision or tear down. |
| **IaC** | Terraform `hashicorp/aws`, S3 remote state + DynamoDB lock | Candidates: **DCM Projects** (Snowflake-native declarative, GA 2026-08-07; no state file; plan → deploy) and/or the **`snowflakedb/snowflake` Terraform provider** (stable resources only) | Picking Terraform just because AWS uses it would copy AWS. Terraform is strong for account objects (roles, grants, warehouses, monitors) but risky for tables (some changes drop and recreate). DCM is designed for objects inside a database. Some DCM features are still preview: masking/RAP, tags, GitHub Actions, some grants. Decide through a probe (D6). If Terraform is used, keep its state local, not in the AWS backend. |
| **LocalStack** | Local emulator of AWS | **No Snowflake emulator.** Use (a) Snowpark Python's *local testing mode* for unit tests, (b) a `NORTHSTAR_TEST` database built by **zero-copy clone** of dev | Different testing story; worth an ADR. |
| **Glue crawler + catalog** | Infers schema from CSV | `INFER_SCHEMA` on the stage, or just a declared table; the catalog is built in | No crawler to run or wait for. |
| **`transform.py`** | Glue 4.0 PySpark job | Option A: **SQL**: `TRY_TO_DATE` for both formats, `MEDIAN()`, `QUALIFY ROW_NUMBER() ...`. Option B: **Snowpark Python**, whose DataFrame API is close to PySpark, so the port is mostly a find-replace exercise | Both run on a warehouse; nothing to provision or start up. Compare to Glue cold-start minutes. |
| **Pipeline orchestration** | Glue job triggers | **Dynamic Tables** (declare the result + a target lag; Snowflake handles refresh) or **Tasks** (cron-style DAG) | Declarative vs imperative. Good topic for an ADR. |
| **`feature_engineer.py` + Feature Store** | Glue job + SageMaker Feature Group (offline S3 + online) | **Snowflake Feature Store** (Enterprise): an `Entity` `CUSTOMER`, a `FeatureView` backed by a dynamic table; point-in-time retrieval via `ASOF JOIN` | Your `FEATURE_CUTOFF` / leakage logic carries over unchanged. That logic is the same on any platform. |
| **Data contract** | Markdown doc + `assert` gates in Glue + `verify-lab2.sh` after the fact | No native "contract" object (AWS has none either). Enforce by combining: **table definition** (types, `NOT NULL` enforced at write), **check staging table, then `ALTER TABLE ... SWAP WITH`** gate (Snowflake doesn't enforce `UNIQUE`/`PK`), **DMFs** + expectations for continuous monitoring, `FRESHNESS` + anomaly detection + **Alerts** for the SLA, masking/tags for PII. Consider writing the contract as **ODCS YAML** (machine-readable) | ⚠️ **DMFs: "Trial accounts don't support this feature"** (data quality docs). Transactional writes remove the "don't read during the run" rule entirely. dbt tests aren't a gate by default (they run after the table is rebuilt), so the AWS pre-write gate is stronger than either tool's default. dbt = the cross-platform option, run once as a comparison. |
| **Lineage diagram** | Hand-drawn PNG | Snowsight shows lineage between objects automatically (Enterprise) | Compare the drawn version with the generated one. |
| **Teardown** | `teardown-lab2.sh` for resources Terraform misses | `DROP DATABASE`; warehouses cost nothing while suspended | Teardown is close to trivial. |

### Lab 3 (built on AWS: Track A + Track C; concrete)

Acceptance tests are in §0 "Outcome contract". Feature status on a trial changes fast:
each row marked *probe* gets one before it gets a design.

| Lab item | AWS implementation | Snowflake equivalent | What changes |
|---|---|---|---|
| **Training data** | Feature Store offline table via Athena, local creds; query ID in the log | `FeatureStore.generate_training_set()` (point-in-time `ASOF JOIN`) on `ML_ENGINEER`; query ID + lineage as evidence | The IAM workaround disappears: `ML_ENGINEER` already has `FEATURES` read |
| **Training** | Local XGBoost (or spot training job) | Same `train.py` logic in a Notebook on Container Runtime; pin the XGBoost version to the AWS run's (3.4.1) | Compute pool on trial: *probe* |
| **Experiment tracking** | SageMaker MLflow App (serverless) | Snowflake experiment tracking if the trial has it; otherwise metrics on registry versions | *probe*; no Tracking-Server cost trap to avoid |
| **Registry + human gate** | Model Registry, `PendingManualApproval` | Model Registry; `PRODUCTION` alias/tag set only by an approver role | No approval status; privilege split is a *probe* (§0, point 4) |
| **Evaluation** (bootstrap CI, slices, plots) | Python in `train.py` | Same Python, unchanged | Platform-neutral; it's the parity check |
| **LLM** | Bedrock, Haiku 4.5 via `us.` inference profile | Cortex, Claude (region notes in D2) | Blocked in the first account (D4); untested in the current one |
| **Agent loop** | AgentCore Harness | **Cortex Agent** | Managed on both |
| **Tools** | Gateway (MCP) → one Lambda | Cortex Search over `northstar-policy-docs/` (`query_policy`); SQL over orders (`lookup_order`); stored procedures (`initiate_return`, `apply_loyalty_credit`, `escalate_to_human`) | Custom procedure tools: *probe* |
| **$50 cap** | Cedar `forbid`, per call; split-credit hole open | Owner's-rights procedure + `CREDIT_LEDGER`, cumulative check in one transaction | **Hole closes** (§0, point 1) |
| **Traces + cost** | `harness_client.py` → JSONL/CSV; log group with no retention | Event table traces (AI Observability: *probe*); Cortex usage views in `ACCOUNT_USAGE` | Traces fall under the same retention + masking as the data |
| **Harness** | `LocalAgentEvaluator(invoke_fn=HarnessAgent().invoke)` | Same harness, new `invoke_fn` calling the Cortex Agent REST API | Same test, so same scoreboard |
| **Teardown** | `teardown-lab3.sh`: endpoints, jobs, AgentCore stack, log group | Nothing bills while idle; drop the agent and search service if wanted | Close to trivial |

### Labs 4–7 (released; not built on Snowflake yet)

The AWS versions are finished in the course repo (`cs401r-dwrigh63`). Build in this order,
because each lab uses the one before it.

| Lab | What it added on AWS | Snowflake build | Already in place |
|---|---|---|---|
| 4. Tests, CI/CD, XOps | Data, feature, model and fairness tests; pipeline with manual approval; retraining triggers | Run the same tests from GitHub Actions on each push, then train and stop at approval; champion regression check; retrain task | Contract gate, approval gate, `TRAINING_RUNS`. Lab 4 model tests run by hand against the candidate |
| 5. Deployment, security, privacy | Canary rollout, rollback, autoscaling; STRIDE, data classification, erasure | Shadow run: the candidate scores the same customers, promote only if the top-10% lists overlap by 90%; rollback by default version; classification tags, masking, erasure procedure | Weekly batch scoring, which the Lab 5 plan names as the better design for NorthStar |
| 6. Monitoring, SLOs, runbooks | Drift checks, alarms, dashboard, two runbooks | PSI results table, alerts, dashboard, the same SLOs and runbooks | PSI query in `sql/92-model-review.sql` |
| 7. Metrics and value | Metric pyramid, unit cost, executive scorecard | Cost per 1,000 predictions from real warehouse credits, next to the AWS $0.0039; updated scorecard | Nothing yet |

Alerts and email notifications haven't been tested in either account.

Trial risks carried over from the earlier draft: a real-time endpoint needs Snowpark Container
Services, which isn't available on trials beyond notebooks, so Lab 5 uses batch scoring. Drift
could also use Snowflake's built-in model monitors. Offer generation needs Cortex AI (D4).

---

## 5. How to compare the two stacks each week

Use the same headings for every lab so the comparisons add up into a final write-up
(and a good portfolio piece). After each lab, add `snowflake/docs/labN-comparison.md`:

0. **Assumptions in play**: which of A1–A4 this lab's result depends on, and whether it would flip under S2 or S3 (§0)
1. **What I built**: objects created, lines of code, time spent
2. **Outcome vs implementation**: the outcome the lab required, and how each platform's *native* approach delivers it
3. **What disappeared**: AWS work that had no Snowflake equivalent (and whether that's good)
4. **What got harder**: places Snowflake fought you or lacked a feature
5. **Cost**: AWS $ from the cost estimate vs Snowflake credits from `METERING_DAILY_HISTORY`, *both scaled to NorthStar's real size* (2.1M customers, $85k/month budget)
6. **Governance**: how the PII / GDPR / CCPA / FCRA requirements were met
7. **Lock-in and portability**: how much of the code would carry over to another platform
8. **Verdict for NorthStar**: which stack you'd recommend to Maya Chen for this layer, and why

Rule: **compare at NorthStar scale, not trial scale.** Your 163k-row sample costs almost
nothing on either platform. The real question is 2.1M customers, 90k events/hour, and
2.3M reviews.

---

## 6. Credit budget (draft)

Assumes Enterprise at about $3/credit, so about 130 credits total. Revisit once §2 is confirmed.

| Phase | Credits | Notes |
|---|---|---|
| Labs 1–2 rebuild | 10 | 163k rows on an X-Small is seconds of compute |
| Lab 3 (LLM) | 25 | Cortex token pricing; cache responses during development |
| Lab 4 (training) | 25 | Notebook / container compute is the wildcard |
| Labs 5–7 | 40 | Serving, agents, monitoring |
| Reserve | 30 | Mistakes happen, like a warehouse left running |

---

## 7. Proposed repo layout (when building starts)

```
snowflake/
  PLAN.md                  this file
  probes/                  feasibility checks (NN-name.sql + NN-name-results.md)
  infrastructure/          Terraform (snowflakedb/snowflake): warehouses, DB, schemas,
                           roles, grants, resource monitor — mirrors ../infrastructure
  sql/                     ordered DDL/DML: stages, tables, dynamic tables, tasks, DMFs
  snowpark/                Python ports of the course repo's glue-scripts/ (transform, feature_engineer)
  notebooks/               training / exploration (Lab 3+)
  scripts/                 verify-labN.sh equivalents using `snow sql`
  docs/                    ADRs and labN-comparison.md
```

Keeping it in this repo puts the two implementations side by side, but it's also your
graded repo. See the decision in §9.

---

## 8. Tooling to install (when ready)

- **Snowflake CLI** (`snow`): runs SQL, uploads to stages, deploys Snowpark code. Configure a
  named connection with key-pair auth in `~/.snowflake/config.toml` (outside the repo).
- **`snowflake-ml-python`**: Feature Store, Model Registry, modeling APIs. It requires
  specific Python versions, so give it its own venv.
- **Terraform `snowflakedb/snowflake` provider**: same Terraform skills, different
  provider. Run it as a dedicated service user with key-pair auth.
- **VS Code Snowflake extension** (optional): runs SQL from the editor.

---

## 9. Decisions log

| # | Decision | Options | Status |
|---|---|---|---|
| D1 | Edition | Standard / **Enterprise** / Business Critical | **Enterprise**: Feature Store, DMFs, masking, lineage all in scope |
| D2 | Cloud + region | **AWS us-east-2 (Ohio)**: an "extended" Cortex region. Only AI_EMBED/AI_EXTRACT run natively; AI_COMPLETE (Claude) needs cross-region inference. Recommend `CORTEX_ENABLED_CROSS_REGION = 'AWS_US'` (keeps prompts inside the US; relevant to the GDPR/CCPA constraints) | **decided** for the first account. The current account is in AWS us-west-2 (Oregon), a main Cortex region, so cross-region inference matters less there |
| D3 | Real trial end date | 30 days vs 120 days | **First account: 120 days, started 2026-10-04, ends 2027-02-01** (or when the $400 runs out). Current account: not yet checked (Admin → Billing) |
| D4 | Add a credit card to unlock Cortex? | Yes (unlocks Lab 3+ AI; credits still apply) / No (AI labs become paper designs) | _open. Untested in the current account. Confirmed blocking in the first account, 2026-12-11: AI_COMPLETE, AI_EMBED and Cortex Search all return "not available for trial accounts"_ |
| D5 | Where the code lives | `snowflake/` in this repo / separate repo / separate branch | **separate repo**, with the course repo as an upstream remote |
| D6 | IaC tooling | DCM Projects only / Terraform (account level) + DCM (inside the database) / Terraform only. ML objects (Feature Store, Registry) are created in Python either way | _open: probe whether DCM can define the Lab 1 objects (DB, schemas, stages, roles, grants, warehouse, resource monitor). The existing monitor was created by hand and must be adopted by whichever tool wins_ |
| D8 | When to upgrade off the trial | Before the Lab 2 rebuild (DMFs need it) / later, with DMFs as a documented gap until then | _open: probe whether calling a system DMF directly (unscheduled) works on the trial, e.g. `SELECT SNOWFLAKE.CORE.NULL_COUNT(SELECT customer_id FROM t);`_ |
| D7 | Transform style | SQL + Dynamic Tables / Snowpark Python port / both, to compare | _proposed: both for Lab 2_ |
| D9 | Definition of parity | Outcome contract (§0): `data_sha256` match + metric tolerance + same harness / architecture match | **Outcome contract, with the hash replaced (2026-12-11).** The AWS `data_sha256` can't be a pass/fail test: Spark sums `order_value` as floating point, so 686 customers whose average lands exactly on a rounding tie round up or down depending on summation order (about 160 change by $0.0001 between two orders of the same data). Snowflake sums exact decimals. Parity is now row counts, churn rate, and exact model metrics (D10) |
| D10 | Metric tolerance for 3A parity | Exact at the same XGBoost version and split / a fixed ± band | **Exact to 4 decimals** at XGBoost 3.4.1 and the same split. **Met 2026-12-11:** Snowflake's features with the unchanged `train.py` on the same OS give the AWS metrics exactly. Trained inside Snowflake the AUC is 0.7806, because XGBoost samples rows differently on Linux; with sampling off both agree to 6 decimals ([results](docs/build-results.md)) |
| D11 | Credit-cap scope | Per session (matches the course) / per customer over a window (stronger business control) | **Per customer, $50 in any rolling 30 days (2026-12-11).** The 30 days is our assumption; the policy documents give no period |
| D12 | How raw data enters Snowflake | Build ingestion (stage + scheduled load) / treat it as out of scope | **Out of scope (2026-10-23).** Under A1 the data already lives in Snowflake, so the platform starts at `RAW.TRANSACTIONS_RAW`. For now that table is seeded once from `northstar-raw-sample.csv` (`PUT` to a stage, then `COPY INTO`); no data generator yet. The table stays dirty (all strings, as delivered) so the transform, contract and `data_sha256` parity test get the same input as AWS. The seed is shown as grey step 1 on the Lab 2 diagram. |
| D13 | Network policy (login IP allow-list) | Allow-list the addresses users log in from / none, relying on MFA for people and key-pair auth for the CLI | **None (2026-12-23).** A policy on Danny's own user locked him out of the first trial account from any other network, and only ACCOUNTADMIN, which was that same user, could remove it. On a one-person account an allow-list does more harm than good. Revisit only with a second admin login or a fixed company network. Likely origin, not confirmed: Snowflake by default won't let a user create or use a programmatic access token (PAT) unless a network policy covers that user. NorthStar's CLI uses key-pair auth, which needs none. If a tool ever needs a PAT, decide then: an authentication policy can drop that requirement for one user |

---

## 10. Concepts to learn before building Lab 1–2

In order. Each one maps to a piece of Lab 1–2:

1. **Warehouses and credits**: sizing, auto-suspend, per-second billing
2. **System roles**: `ACCOUNTADMIN` / `SECURITYADMIN` / `USERADMIN` / `SYSADMIN`, and why custom roles should roll up to `SYSADMIN`
3. **Object hierarchy**: account → database → schema → table/view/stage; fully qualified names
4. **Stages and `COPY INTO`**: how files become tables (this replaces S3 + crawler)
5. **Time Travel, Fail-safe, zero-copy clone**: replaces versioning and drives the testing strategy
6. **Dynamic tables vs tasks**: declarative vs scheduled pipelines
7. **Snowpark DataFrames**: compare with your PySpark in the course repo's `glue-scripts/`
8. **Feature Store entities and feature views**

Sources: Snowflake docs on [trial accounts](https://docs.snowflake.com/en/user-guide/admin-trial-account),
[Feature Store](https://docs.snowflake.com/en/developer-guide/snowflake-ml/feature-store/overview),
[cross-region inference](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cross-region-inference).
Checked 2026-10-04; trial rules change, so re-check before relying on them.
