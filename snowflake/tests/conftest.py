"""Shared setup for the Lab 4 tests: how to log in to Snowflake, and one helper to run SQL.

The tests run plain SQL against the live account and check the answers in Python.
Nothing here holds a credential. The login comes from environment variables:

  On your laptop (key pair; the key file stays in ~/.snowflake/keys):
    SNOWFLAKE_ACCOUNT=IFYVIIU-XZB26474
    SNOWFLAKE_USER=NORTHSTAR_CLI
    SNOWFLAKE_PRIVATE_KEY_FILE=C:/Users/<you>/.snowflake/keys/northstar_cli_badges.p8

  In GitHub Actions (no stored secret): Snowflake's own action (snowflakedb/snowflake-actions,
  use-oidc: true) asks GitHub for a short-lived OIDC token and sets
  SNOWFLAKE_AUTHENTICATOR=WORKLOAD_IDENTITY and SNOWFLAKE_TOKEN=<the token>. Snowflake
  trusts that token because the NORTHSTAR_CI user accepts tokens from this repo's main
  branch only (snowflake/sql/13-ci-user.sql).

Run from the repo root:  pytest snowflake/tests -v -rw
"""

import os

import pytest
import snowflake.connector


def connect(role, warehouse):
    """Open a session as one role, with no other roles mixed in."""
    login = {
        "account": os.environ["SNOWFLAKE_ACCOUNT"],
        "user": os.environ["SNOWFLAKE_USER"],
        "role": role,
        "warehouse": warehouse,
        "database": "NORTHSTAR_DEV",
        # Log out when the test session closes (the connector asks for this to be explicit).
        "enable_server_session_keep_alive_auto_detection": False,
    }
    if os.environ.get("SNOWFLAKE_AUTHENTICATOR") == "WORKLOAD_IDENTITY":
        login["authenticator"] = "WORKLOAD_IDENTITY"
        login["workload_identity_provider"] = "OIDC"
        login["token"] = os.environ["SNOWFLAKE_TOKEN"]
    else:
        login["authenticator"] = "SNOWFLAKE_JWT"
        login["private_key_file"] = os.environ["SNOWFLAKE_PRIVATE_KEY_FILE"]
    conn = snowflake.connector.connect(**login)
    # Secondary roles would add the user's other roles to this session, so a test
    # "as DATA_ENGINEER" could pass on someone else's privileges. Turn them off.
    conn.cursor().execute("USE SECONDARY ROLES NONE")
    return conn


def run(conn, sql, params=None):
    """Run one statement and return the rows as dicts with lowercase column names."""
    cur = conn.cursor(snowflake.connector.DictCursor)
    cur.execute(sql, params)
    return [{k.lower(): v for k, v in row.items()} for row in cur.fetchall()]


# One session per role, opened once for the whole test run.

@pytest.fixture(scope="session")
def data_engineer():
    conn = connect("DATA_ENGINEER", "NORTHSTAR_ELT_WH")
    yield conn
    conn.close()


@pytest.fixture(scope="session")
def ml_engineer():
    conn = connect("ML_ENGINEER", "NORTHSTAR_DS_WH")
    yield conn
    conn.close()
