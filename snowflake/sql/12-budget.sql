-- Account budget. Run in Snowsight as ACCOUNTADMIN.
-- STRETCH STEP. Do not run without Danny's OK.
--
-- Why this matters to a customer: a budget sets an account-wide spending limit
-- and sends alerts before a spend overrun, not after the invoice.
--
-- Activating the account budget affects the whole account. Notification emails
-- must be verified in Snowsight (Admin > Cost Management > Budgets), so Danny
-- sets those by hand. This script does not set them.
--
-- If activation fails on this edition or a trial account, keep the error
-- text in RESULTS.md. That is a real limitation worth knowing.

USE ROLE ACCOUNTADMIN;

CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!ACTIVATE();

-- Monthly spending limit, in credits
CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!SET_SPENDING_LIMIT(25);
