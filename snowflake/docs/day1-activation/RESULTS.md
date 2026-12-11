# RESULTS: NorthStar Day-1 account setup

`ran ✓` means I ran it and saw it succeed. Run with the Snowflake CLI as a service user that holds
SYSADMIN and USERADMIN but **not** ACCOUNTADMIN, on an Enterprise trial (AWS us-east-2).

## History

The Day-1 setup first ran on 2026-12-10 as a separate demo: three warehouses, its own database of
made-up data (`NORTHSTAR_DB`) and three roles. On 2026-12-11 it was folded into the platform
(`sql/98-merge-day1-setup.sql`). The platform's workloads now run on its warehouses, and the
duplicate roles and made-up data are retired by `sql/99-retire-day1-objects.sql`.

## Steps

| Step | Script | Status | Evidence |
|------|--------|--------|----------|
| 0. Look before changing | `probes/02-account-inventory.sql` | ran ✓ | Read-only checks on 2026-12-10 and 2026-12-11 |
| 1. Warehouse per workload | `sql/01-foundation.sql` | ran ✓ | ELT, DS, BI, SERVICE: X-Small, 60 s auto-suspend, auto-resume; timeouts 1800 s, BI 600 s |
| 1b. Cost-center tags | `sql/01-foundation.sql` | ran ✓ | `COST_CENTER` = ELT, DS, BI, SERVICE |
| 2. Resource monitors | `sql/11-resource-monitors.sql` | run by Danny 2026-12-11, **not confirmed** | From the CLI (SYSADMIN), `SHOW WAREHOUSES` lists no monitor on `NORTHSTAR_BI_WH`. Confirm with `SHOW RESOURCE MONITORS;` as ACCOUNTADMIN |
| 3. Roles and grants | `sql/01-foundation.sql` | ran ✓ | Each role has exactly one warehouse (checked, below) |
| 4. Workloads on real data | `sql/02` to `sql/10` | ran ✓ | ELT: 157,627 rows published. DS: model trained, gates passed. BI: 15 months, 157,627 orders. Marketing list: waits for model approval |
| 5. Access boundaries | `sql/90-verify.sql` | ran ✓ | 19 PASS, 1 SKIP (contact list, nothing scored yet) |
| 6. Cost visibility | `sql/93-cost-visibility.sql` | run by Danny 2026-12-11 | Output not recorded yet. (SYSADMIN gets `Schema 'SNOWFLAKE.ACCOUNT_USAGE' does not exist or not authorized`, so it needs ACCOUNTADMIN) |
| 7. Budget (stretch) | `sql/12-budget.sql` | **not run** | Affects the whole account. Needs Danny's OK |
| 8. Day-30 check (stretch) | `sql/94-day30-health.sql` | run by Danny 2026-12-11 | Output not recorded yet |
| 9. Retire the demo duplicates | `sql/99-retire-day1-objects.sql` | ran ✓ | Run by Danny 2026-12-11. Checked: `NORTHSTAR_DB` and the three `NORTHSTAR_*` roles are gone; the CLI's default warehouse is `NORTHSTAR_ELT_WH`; `90-verify.sql` still 19 PASS, 1 SKIP |

## Step 5: exact errors, as ANALYST

1. `USE WAREHOUSE NORTHSTAR_ELT_WH`
   > 002043 (02000): SQL compilation error: Object does not exist, or operation cannot be performed.
2. `SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS`
   > SQL compilation error: Schema 'NORTHSTAR_DEV.PROCESSED' does not exist or not authorized. Your primary role ANALYST must have USAGE or any other privilege granted on SCHEMA NORTHSTAR_DEV.PROCESSED.
3. `SELECT COUNT(*) FROM NORTHSTAR_DEV.ML.WEEKLY_CHURN_LIST`
   > SQL compilation error: Schema 'NORTHSTAR_DEV.ML' does not exist or not authorized. Your primary role ANALYST must have USAGE or any other privilege granted on SCHEMA NORTHSTAR_DEV.ML.
4. `CREATE TABLE NORTHSTAR_DEV.REPORTING.ANALYST_WRITE_TEST (x INT)`
   > SQL access control error: Insufficient privileges to operate on schema 'REPORTING'. Your primary role ANALYST must have CREATE TABLE granted on SCHEMA NORTHSTAR_DEV.REPORTING.

**Warehouse isolation.** Each of the eight working roles can use its own warehouse and no other.
To show the check can fail, I granted CS_TEAM the BI warehouse for one run:
`FAIL: CS_TEAM can use only NORTHSTAR_SERVICE_WH (it can use: NORTHSTAR_BI_WH NORTHSTAR_SERVICE_WH)`.
Then I revoked the grant.

**A mistake this caught.** Without `USE SECONDARY ROLES NONE`, test 1 *succeeded* from a login
that also holds SYSADMIN, because sessions use all of a user's roles by default. Every denial
test now starts with that line.

## Before running step 2

The account already has `NORTHSTAR_TRIAL_GUARD` (80 credits for the whole trial). An account can
have only one account-level monitor, so the commented-out `ALTER ACCOUNT` line would replace it.
Its 20-credit monthly cap would also stop other projects on the account. Leave that line commented
out unless that is the intent; the BI warehouse monitor works without it.
