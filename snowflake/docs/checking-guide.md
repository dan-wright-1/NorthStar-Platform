# Checking what's built: a walkthrough

A tour of the NorthStar platform as it stands, in the order the data moves. Each step says
what to look at, gives a query, and shows the result I got when I ran it.
The expected results come from my runs in the badges account (`IFYVIIU-XZB26474`) on 2026-12-23,
except where a step says otherwise.

All of these queries are also in [`95-checking-guide.sql`](../sql/95-checking-guide.sql), in
the same order, with the expected results as comments. Open it in the workspace and run one
step at a time.

## Before you start

- Sign in to the badges account and open the NorthStar Git workspace (branch `main`).
- Use the `ACCOUNTADMIN` role. It holds `SYSADMIN`, which holds every NorthStar role, so
  you can switch to any of them with `USE ROLE`.
- **Run one block at a time.** Snowsight shows only the last result when you choose Run All.
  Paste a block into a SQL file, or select its lines in a script, then press Ctrl+Enter.
- Several steps run `USE SECONDARY ROLES NONE`, so the session has only the role you chose,
  not all your roles at once. Without it, a denial test proves nothing. Run
  `USE SECONDARY ROLES ALL;` when you're done.

If a result doesn't match, note the step and what you saw, and I'll look into it.

---

## 1. Cost guardrails

**What it is:** the spending caps were made before any data was loaded (`11-resource-monitors.sql`).
These need `ACCOUNTADMIN`, so I couldn't check them myself.

```sql
USE ROLE ACCOUNTADMIN;
SHOW RESOURCE MONITORS;
```

**Expect** these two. Any others came from the badge labs: check their `level` column. If
one shows `ACCOUNT`, the account already has an account-wide cap, so tell me.

| Monitor | Quota | Frequency | Level |
|---|---|---|---|
| `NORTHSTAR_ACCOUNT_RM` | 20 | MONTHLY | empty (not attached, so it caps nothing yet) |
| `NORTHSTAR_BI_RM` | 5 | WEEKLY | WAREHOUSE |

```sql
SHOW WAREHOUSES LIKE 'NORTHSTAR%';
```

**Expect** four warehouses: `BI`, `DS`, `ELT` and `SERVICE`. Each is X-Small and suspended, with
`auto_suspend` 60, and `NORTHSTAR_BI_WH` shows `resource_monitor` = `NORTHSTAR_BI_RM`.
The `TB_*` warehouses belong to the badge labs and weren't touched.

## 2. Raw data and the contract gate

**What it is:** the raw extract stays as delivered (all strings, with blanks and padding).
A cleaning step publishes rows only if all 10 contract checks pass (`02`, `03`).

```sql
USE SECONDARY ROLES NONE;
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
SELECT (SELECT COUNT(*) FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW)   AS raw_rows,
       (SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS) AS clean_rows,
       ROUND(100 * clean_rows / raw_rows, 1)                        AS pct_kept;
```

**Expect:** 163,255 raw rows, 157,627 clean rows, 96.6% kept. These are the same counts as the AWS run.

```sql
SELECT check_name, violations, passed
FROM NORTHSTAR_DEV.PROCESSED.CONTRACT_RESULTS
QUALIFY run_at = MAX(run_at) OVER ()
ORDER BY check_name;
```

**Expect:** 10 rows, from `01 no nulls in any column` to `10 at least 95% of raw rows survive`,
each with 0 violations and `passed` = TRUE.

**Look at the data:** compare `SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 10;`
with `SELECT * FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS LIMIT 10;`. In the clean table, dates
and amounts are real date and number types, and the IDs have no stray spaces.

**The weekly job:** tasks are owned by `SYSADMIN`, so list them as that role.

```sql
USE ROLE SYSADMIN;
SHOW TASKS IN DATABASE NORTHSTAR_DEV;
```

**Expect:** `TRANSFORM_AND_GATE_TASK` and `SCORE_CUSTOMERS_TASK`, both on `NORTHSTAR_ELT_WH`,
both `suspended`. They're left off because the sample data never changes.

## 3. Features

**What it is:** one row per customer for each snapshot date (`04`). The model trains on April
and scores June. Labels exist only for April, because June's outcome isn't known yet.

```sql
USE ROLE DATA_ENGINEER;
SELECT f.as_of_date, COUNT(*) AS customers, ROUND(AVG(l.churn_label), 3) AS churn_rate
FROM NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES f
LEFT JOIN NORTHSTAR_DEV.FEATURES.CHURN_LABELS l USING (customer_id, as_of_date)
GROUP BY f.as_of_date
ORDER BY f.as_of_date;
```

**Expect:** `2026-04-01`, 9,999 customers, churn 0.220. `2026-06-30`, 9,999 customers,
churn empty.

**In the UI:** the Feature Store view `CUSTOMER_CHURN_FEATURES` V1 is in `NORTHSTAR_DEV.FEATURES`.
Snowsight shows it in its Feature Store page, under AI & ML. Menu names change between releases.

## 4. The model

**What it is:** a trained candidate in the model registry (`06`). It isn't in production:
only `MODEL_APPROVER` can promote it (`08`).

Open `92-model-review.sql` and run blocks 1 to 7 one at a time. Each block has comments
saying what it shows. **Expect, from block 1:**

| Version | Gates passed | Precision, top 10% | Recall, top 10% | AUC | Recency rule AUC |
|---|---|---|---|---|---|
| `V20261223_224142` | TRUE | 0.71 | 0.3227 | 0.7806 | 0.7203 |

**Points to note in the other blocks:**
- **Block 2, by tier:** Bronze churners are found far more often than Gold ones
  (recall 0.42 vs 0.13) when everyone shares one list. Platinum is flagged as too small to judge.
- **Block 3, leakage:** 0 purchases after the cutoff and 0 duplicate customers.
- **Block 4, drift (PSI):** `CUSTOMER_TENURE_DAYS` is 4.3. That's expected rather than a
  problem, since the June snapshot is three months later for everyone.
- **Blocks 6–7:** the list with customers gone more than 180 days left out. This is the
  rule you chose on 2026-12-11.

**In the UI:** `CHURN_MODEL` in `NORTHSTAR_DEV.ML` has one version, with its metrics attached.
Snowsight lists it on its Models page, under AI & ML.

## 5. Who can see what

**What it is:** each role reaches only its own warehouse and data (`01`).

**Try a denial yourself first:**

```sql
USE SECONDARY ROLES NONE;
USE ROLE ML_ENGINEER;
USE WAREHOUSE NORTHSTAR_DS_WH;
SELECT * FROM NORTHSTAR_DEV.RAW.TRANSACTIONS_RAW LIMIT 1;
```

**Expect** an error: `Schema 'NORTHSTAR_DEV.RAW' does not exist or not authorized.` The
trainer works from features only and never sees raw customer transactions. Snowflake gives
the same message whether the object is missing or hidden, on purpose. Step 2 showed the
table exists.

**Then the full set:** open `90-verify.sql` and run it block by block, from the top. Each check
returns one row starting with PASS, FAIL or SKIP. **Expect 19 PASS and 1 SKIP.** The SKIP
is the contact-list check, which can't run until a model is promoted (step 8).

## 6. Service tools and the credit cap

**What it is:** the tools the service agent will call (`09`). `CS_AGENT` can call the
procedures but can't read or write any table. The $50 cap per customer over 30 days is
enforced inside the procedure, against a ledger.

**Call one yourself:**

```sql
USE SECONDARY ROLES NONE;
USE ROLE CS_AGENT;
USE WAREHOUSE NORTHSTAR_SERVICE_WH;
CALL NORTHSTAR_DEV.SERVICE.LOOKUP_ORDER('ORD-1234567');
```

**Expect** a JSON result for that order: `status` = `Shipped`, carrier UPS, two items, total
179.97. The service orders are sample data from the course's agent lab, not the
transactions table.

**Then the full set:** open `91-verify-service.sql`. Select from the top through the `$$;`
that ends the big block, and run the selection. Don't use Run All: the script ends by
emptying the test tables, so the last result is just a row count. **Expect 10 PASS lines**,
including `split credit, second $40 refused (AWS allowed it)`. That's the gap the
Snowflake version closes. Then run the three `DELETE` lines at the end to empty the test
tables again.

## 7. Reports for analysts

**What it is:** totals for analysts, on the BI warehouse. Analysts can't see any
customer-level data (`10`).

```sql
USE SECONDARY ROLES NONE;
USE ROLE ANALYST;
USE WAREHOUSE NORTHSTAR_BI_WH;
SELECT * FROM NORTHSTAR_DEV.REPORTING.MONTHLY_REVENUE ORDER BY revenue_month;
```

**Expect** 15 months, April 2025 to June 2026, adding up to 157,627 orders. The first row
is 2025-04: 9,835 orders and $1,675,892.60.

## 8. Approve the model, then score (when you're ready)

This is the one step that changes something. Run it only if you're happy with step 4.

1. Open `08-promote-model.sql`. Check that `SET version` says `V20261223_224142`, then run it
   with Run All. **Expect** the last result to list one version in `CHURN_MODEL_PRODUCTION`.
2. Score the June snapshot:

   ```sql
   USE ROLE DATA_ENGINEER;
   USE WAREHOUSE NORTHSTAR_ELT_WH;
   CALL NORTHSTAR_DEV.ML.SCORE_CUSTOMERS();
   ```

3. Look at the list the way marketing sees it:

   ```sql
   USE SECONDARY ROLES NONE;
   USE ROLE MARKETING;
   USE WAREHOUSE NORTHSTAR_BI_WH;
   SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST;
   SELECT * FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST ORDER BY contact_rank LIMIT 20;
   ```

**Expect** 1,000 customers on the list (the top 10%), none of them gone more than 180 days.
These numbers come from the first account: there, with the same model metrics, 9,999 were
scored, 716 were marked as lapsed, and 1,000 were listed. I haven't confirmed them in this
account yet. After you promote, rerun the contact-list check in `90-verify.sql`; it should
change from SKIP to PASS.

To undo the promotion, see the rollback notes at the top of `08-promote-model.sql`.
