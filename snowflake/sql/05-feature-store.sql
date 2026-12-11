-- Register the customer features in the Snowflake Feature Store.
--   snow sql -c northstar -f snowflake/sql/05-feature-store.sql
--
-- Metadata only: the feature view points at the CUSTOMER_FEATURES dynamic table. Nothing
-- is copied, so there is no offline store to keep in sync (steps 8-9 on the diagram).
-- The Feature Store API is Python, so this runs as a one-off Python procedure.

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_PIPELINE_WH;
USE SCHEMA NORTHSTAR_DEV.FEATURES;

WITH register_features AS PROCEDURE ()
  RETURNS VARCHAR
  LANGUAGE PYTHON
  RUNTIME_VERSION = '3.12'
  PACKAGES = ('snowflake-snowpark-python', 'snowflake-ml-python')
  HANDLER = 'run'
AS $$
from snowflake.ml.feature_store import CreationMode, Entity, FeatureStore, FeatureView

def run(session):
    fs = FeatureStore(
        session, database="NORTHSTAR_DEV", name="FEATURES",
        default_warehouse="NORTHSTAR_PIPELINE_WH",
        creation_mode=CreationMode.CREATE_IF_NOT_EXIST,
    )
    customer = Entity(name="CUSTOMER", join_keys=["CUSTOMER_ID"], desc="One NorthStar customer")
    fs.register_entity(customer)

    # timestamp_col is what makes point-in-time joins possible: a training row only ever
    # gets the features as they stood on its own date.
    view = FeatureView(
        name="CUSTOMER_CHURN_FEATURES", entities=[customer],
        feature_df=session.table("NORTHSTAR_DEV.FEATURES.CUSTOMER_FEATURES"),
        timestamp_col="AS_OF_DATE",
        desc="Purchase-history features per customer as of a snapshot date",
    )
    view = fs.register_feature_view(view, version="V1", overwrite=True)
    return f"Registered {view.name} {view.version} ({view.status})"
$$
CALL register_features();
