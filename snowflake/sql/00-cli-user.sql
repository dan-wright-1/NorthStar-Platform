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
-- Paste the body of ~/.snowflake/keys/northstar_cli.pub (no BEGIN/END lines) below.

USE ROLE ACCOUNTADMIN;

CREATE USER IF NOT EXISTS NORTHSTAR_CLI
  TYPE = SERVICE
  COMMENT = 'Snowflake CLI service user for the NorthStar Snowflake track (key-pair auth)'
  DEFAULT_ROLE = SYSADMIN
  DEFAULT_WAREHOUSE = NORTHSTAR_PIPELINE_WH;

-- Separate from CREATE so a re-run still sets the key if the user already exists.
ALTER USER NORTHSTAR_CLI SET RSA_PUBLIC_KEY = '<paste northstar_cli.pub body>';

GRANT ROLE SYSADMIN  TO USER NORTHSTAR_CLI;
GRANT ROLE USERADMIN TO USER NORTHSTAR_CLI;

GRANT EXECUTE TASK, EXECUTE MANAGED TASK ON ACCOUNT TO ROLE SYSADMIN;

-- Check: RSA_PUBLIC_KEY_FP should be
-- SHA256:tlw91l3ZR8Tc4MS7m2nARyGB/+RhkOuVTzNA9S5MeGs=
DESC USER NORTHSTAR_CLI;
