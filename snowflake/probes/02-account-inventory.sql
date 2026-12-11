-- Probe 02: account inventory. Read-only; run as ACCOUNTADMIN in Snowsight.
-- Why this matters to a customer: before changing anything in an account,
-- look at what already exists. Nothing in this script creates, alters or drops.
-- Run first, and show the output before running any other script.

SELECT CURRENT_ACCOUNT(), CURRENT_REGION(), CURRENT_VERSION(), CURRENT_ROLE(), CURRENT_USER();

SHOW WAREHOUSES;
SHOW ROLES;
SHOW RESOURCE MONITORS;
SHOW DATABASES;

-- Edition is not returned by SQL here. Check it in Snowsight: Admin > Billing,
-- or ask the account owner. It's Enterprise (trial), which the cost-center tags need.
