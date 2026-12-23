-- One-time: a service user for the Snowflake CLI (and Claude Code, which drives it).
-- Run in a Snowsight worksheet as ACCOUNTADMIN. Not run by the CLI: it can't log in yet.
--
-- TYPE = SERVICE: key-pair only, no password, no MFA prompt, can't use Snowsight.
--
-- What the user can do, and why:
--   SYSADMIN   creates and owns warehouses, databases and everything in them
--   USERADMIN  creates the platform's roles (01-foundation.sql). It can only manage
--              roles and users it created itself, unlike SECURITYADMIN, which can
--              change any grant in the account.
--   EXECUTE TASK / EXECUTE MANAGED TASK on SYSADMIN: needed to run scheduled tasks.
-- What it can't do: billing, account settings, the resource monitor, other users.
--
-- In a new account, run this, then 11-resource-monitors.sql, in the same sitting: those are
-- the only two scripts that need ACCOUNTADMIN, and the spending caps then exist before any
-- data is loaded. The CLI runs everything else.
--
-- Each account gets its own key pair, so one key never opens two accounts:
--   first trial account   ~/.snowflake/keys/northstar_cli.pub
--   badges account        ~/.snowflake/keys/northstar_cli_badges.pub
-- Paste the body of that account's .pub file (no BEGIN/END lines) below.

USE ROLE ACCOUNTADMIN;

CREATE USER IF NOT EXISTS NORTHSTAR_CLI
  TYPE = SERVICE
  COMMENT = 'Snowflake CLI service user for the NorthStar Snowflake track (key-pair auth)'
  DEFAULT_ROLE = SYSADMIN
  DEFAULT_WAREHOUSE = NORTHSTAR_ELT_WH;

-- Separate from CREATE so a re-run still sets the key if the user already exists.
ALTER USER NORTHSTAR_CLI SET RSA_PUBLIC_KEY = '<paste the .pub body>';

GRANT ROLE SYSADMIN  TO USER NORTHSTAR_CLI;
GRANT ROLE USERADMIN TO USER NORTHSTAR_CLI;

GRANT EXECUTE TASK, EXECUTE MANAGED TASK ON ACCOUNT TO ROLE SYSADMIN;

-- Check. Snowsight shows only the last result, so the last statement picks out the two
-- things the CLI needs: the account identifier to connect to, and the key's fingerprint.
-- The fingerprint must match the .pub file's:
--   first trial account   SHA256:tlw91l3ZR8Tc4MS7m2nARyGB/+RhkOuVTzNA9S5MeGs=
--   badges account        SHA256:IlzVIBfjeE6dcKrPSOh9L/HP+0EhzWOaMKXN6PQCkVE=
DESC USER NORTHSTAR_CLI;
SELECT CURRENT_ORGANIZATION_NAME() || '-' || CURRENT_ACCOUNT_NAME() AS account_identifier,
       "value" AS key_fingerprint
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "property" = 'RSA_PUBLIC_KEY_FP';
