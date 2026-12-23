# Screenshots for Danny to capture in Snowsight

Capture these yourself, after the scripts have run. Menu paths move between Snowsight releases, so if one has moved, look for the same screen under a nearby menu.

1. **Warehouses list.** Admin > Warehouses. Show the four `NORTHSTAR_*_WH` warehouses (ELT, DS, BI, SERVICE), size XSMALL, auto-suspend 60, and the `NORTHSTAR_BI_RM` monitor on the BI warehouse.
2. **Resource monitors.** Admin > Cost Management > Resource Monitors. Show `NORTHSTAR_ACCOUNT_RM` (20 credits, monthly) and `NORTHSTAR_BI_RM` (5 credits, weekly), with their trigger thresholds.
3. **Role hierarchy.** Admin > Users & Roles > Roles, then the Graph view. Show the NorthStar roles (DATA_ENGINEER, ML_ENGINEER, MODEL_APPROVER, MODEL_MONITOR, MARKETING, ANALYST, CS_AGENT, CS_TEAM) rolling up to `SYSADMIN`.
4. **Failed analyst query.** Worksheet with the role set to `ANALYST`, after `USE SECONDARY ROLES NONE;`, showing the error from `USE WAREHOUSE NORTHSTAR_ELT_WH;` or from `SELECT COUNT(*) FROM NORTHSTAR_DEV.PROCESSED.TRANSACTIONS;`. Capture the red error banner and the role in the context bar.
5. **Cost chart.** Admin > Cost Management > Consumption. Filter by the NORTHSTAR warehouses and a 7-day range. This is the chart `sql/93-cost-visibility.sql` backs up.

Keep the screenshots free of account identifiers, usernames and email addresses. Crop or blur them before sharing.
