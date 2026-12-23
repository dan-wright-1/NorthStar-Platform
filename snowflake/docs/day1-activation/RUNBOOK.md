# Runbook: NorthStar Day-1 account setup

*As run in the first account (`GDTDAUY-SP96076`), 2026-12-10 to 2026-12-11. The current account
has the same setup, but not the 80-credit trial cap mentioned below
([build-results.md](../build-results.md)).*

## Customer situation

NorthStar is a fictional retailer with four kinds of work sharing one Snowflake account.
Data engineering loads and cleans sales data and refreshes customer features. Data science
trains a churn model. Analysts and marketing read reports and a weekly list of customers to
contact. A customer service agent looks up orders and applies refund rules. I set up the
account so these workloads don't slow each other down, each can reach only what it needs,
and each one's spending is visible.

## What I set up

**One warehouse per workload.** `NORTHSTAR_ELT_WH`, `NORTHSTAR_DS_WH`, `NORTHSTAR_BI_WH` and
`NORTHSTAR_SERVICE_WH`, all X-Small and suspended after 60 idle seconds. The weekly pipeline
can't slow a report, and a cost-center tag on each warehouse shows each team's spend.
BI queries stop after 10 minutes, everything else after 30.
*Check:* `SHOW WAREHOUSES LIKE 'NORTHSTAR%';` ([01-foundation.sql](../../sql/01-foundation.sql))

**Spending caps.** A weekly 5-credit cap on the BI warehouse warns at 80% and suspends at
100%; on day 1 it had used 0.17 credits. The account's own monitor, an 80-credit cap for the
whole trial, stays in place. *Check:* `SHOW RESOURCE MONITORS;` as ACCOUNTADMIN
([11-resource-monitors.sql](../../sql/11-resource-monitors.sql)).

**Roles.** Eight roles, each with one warehouse. Data engineers write the pipeline's tables.
Data scientists read features but not the purchase history behind them, and can't change
the model in production. Analysts read monthly totals only. Marketing reads only its list.
The agent can call four procedures and read no table at all. Schemas use managed access,
so only SYSADMIN grants access.

**Real data.** 163,255 sales rows are cleaned to 157,627 and checked by a contract before
anything downstream sees them.

## Verified boundaries

[90-verify.sql](../../sql/90-verify.sql) runs 20 checks as each role. Three of the refusals:

- The analyst uses the ELT warehouse: `Object does not exist, or operation cannot be performed.`
- The analyst reads customer transactions: `Schema 'NORTHSTAR_DEV.PROCESSED' does not exist or not authorized.`
- The analyst writes a report table: `Insufficient privileges to operate on schema 'REPORTING'.`

Every role can use its own warehouse and none of the others. To show that check can fail,
I gave the service team the BI warehouse too: it failed, then I took the grant away.

My first version of these tests was wrong. Snowflake sessions use all of your roles by default,
so from an admin login the "analyst" could use the ELT warehouse. Each test now starts with
`USE SECONDARY ROLES NONE`.

## Cost visibility

[93-cost-visibility.sql](../../sql/93-cost-visibility.sql) shows credits and query counts per
warehouse, and credits per cost center. On day 1 the BI warehouse used 0.146 credits across
three hours, mostly my access tests. The ACCOUNT_USAGE views can lag by a few hours; the
INFORMATION_SCHEMA version is near real time.

## What I'd check at day 30

[94-day30-health.sql](../../sql/94-day30-health.sql) asks three questions:

- Is any warehouse billing while no queries run? If so, look at auto-suspend.
- Are queries queuing? If so, that warehouse needs to be bigger or split.
- Does any warehouse have no monitor of its own? On day 1, ELT, DS and SERVICE had none.
  The trial monitor caps them, but I'd give ELT its own, because its tasks run unattended.

I'd also look at serverless features and storage, which resource monitors don't cover. A budget
does ([12-budget.sql](../../sql/12-budget.sql)).
