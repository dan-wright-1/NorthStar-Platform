-- The user GitHub Actions logs in as (Lab 4). No password, no key, no stored secret.
--   snow sql -c northstar -f snowflake/sql/13-ci-user.sql
--
-- How the login works (workload identity federation):
--   1. A workflow run on this repo asks GitHub for a short-lived signed token (OIDC). It
--      names the repo and the branch, and expires in minutes.
--   2. The run sends that token to Snowflake instead of a password.
--   3. Snowflake checks GitHub's signature and that the token's SUBJECT matches the one
--      below exactly. Only a run from main of dan-wright-1/NorthStar-Platform matches: a
--      fork, a pull request or another branch gets a different subject and is refused.
--      GitHub's subject carries the owner's and the repo's numeric IDs (@126611540 and
--      @1417475497), so a repo created later under the same name doesn't match either.
--      The first CI run (2026-12-24) was refused with the plain 'repo:owner/name:...'
--      form, and its error showed the subject GitHub actually sends, used below.
-- So there is nothing in GitHub to leak or rotate. The AWS lab's equivalent was the
-- CodeStar connection plus IAM roles, which also kept keys out of the pipeline.
--
-- What CI can do, and why:
--   DATA_ENGINEER  read the raw, processed and feature tables the data tests check
--   ML_ENGINEER    upload train.py, train, and register a candidate model
-- What it can't do: promote a model (that's MODEL_APPROVER, a person), or touch the
-- account, warehouses, users or roles. A green build ends at a candidate, never production.
--
-- USERADMIN creates the user and owns both roles, so it can grant them. Decided with Danny
-- 2026-12-23: these two roles only. No network policy (PLAN.md D13).

USE ROLE USERADMIN;

CREATE USER IF NOT EXISTS NORTHSTAR_CI
  TYPE = SERVICE
  WORKLOAD_IDENTITY = (
    TYPE = OIDC
    ISSUER = 'https://token.actions.githubusercontent.com'
    SUBJECT = 'repo:dan-wright-1@126611540/NorthStar-Platform@1417475497:ref:refs/heads/main'
  )
  DEFAULT_ROLE = DATA_ENGINEER
  DEFAULT_WAREHOUSE = NORTHSTAR_ELT_WH
  COMMENT = 'GitHub Actions on NorthStar-Platform main: tests and trains, never promotes';

GRANT ROLE DATA_ENGINEER TO USER NORTHSTAR_CI;
GRANT ROLE ML_ENGINEER   TO USER NORTHSTAR_CI;

-- Expect one OIDC identity with the subject above, and exactly the two roles.
SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER NORTHSTAR_CI;
SHOW GRANTS TO USER NORTHSTAR_CI;
