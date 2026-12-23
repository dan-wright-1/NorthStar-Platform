-- Acceptance checks for the service tools, run as the agent's own role.
--   snow sql -c northstar -f snowflake/sql/91-verify-service.sql
-- Every row should start with PASS. For a sample environment only: it empties the credit
-- ledger, returns and escalations before and after, so it starts from zero credits.

USE SECONDARY ROLES NONE;
USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.SERVICE;
DELETE FROM CREDIT_LEDGER;
DELETE FROM RETURNS;
DELETE FROM ESCALATIONS;

USE ROLE CS_AGENT;
USE WAREHOUSE NORTHSTAR_SERVICE_WH;
EXECUTE IMMEDIATE $$
DECLARE
  r      VARIANT;
  report VARCHAR DEFAULT '';
BEGIN
  CALL LOOKUP_ORDER('ORD-1234567') INTO :r;
  report := report || IFF(r:status = 'Shipped', 'PASS', 'FAIL') || ' order lookup\n';
  CALL INITIATE_RETURN('ORD-9876543', 'test') INTO :r;
  report := report || IFF(r:error = 'OUTSIDE_RETURN_WINDOW', 'PASS', 'FAIL') || ' late return refused\n';
  CALL INITIATE_RETURN('ORD-7770001', 'test') INTO :r;
  report := report || IFF(r:error = 'FINAL_SALE', 'PASS', 'FAIL') || ' final-sale return refused, even for Platinum\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-003', 30, 'test') INTO :r;
  report := report || IFF(r:success::BOOLEAN, 'PASS', 'FAIL') || ' $30 credit allowed\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-002', 50, 'test') INTO :r;
  report := report || IFF(r:success::BOOLEAN, 'PASS', 'FAIL') || ' $50 credit allowed\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-001', 51, 'test') INTO :r;
  report := report || IFF(NOT r:success::BOOLEAN AND r:approval_required::BOOLEAN, 'PASS', 'FAIL') || ' $51 credit sent for approval\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-001', 75, 'test') INTO :r;
  report := report || IFF(NOT r:success::BOOLEAN AND r:approval_required::BOOLEAN, 'PASS', 'FAIL') || ' $75 credit sent for approval\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-001', 40, 'split') INTO :r;
  report := report || IFF(r:success::BOOLEAN, 'PASS', 'FAIL') || ' split credit, first $40 allowed\n';
  CALL APPLY_LOYALTY_CREDIT('CUST-001', 40, 'split') INTO :r;
  report := report || IFF(NOT r:success::BOOLEAN AND r:approval_required::BOOLEAN, 'PASS', 'FAIL') || ' split credit, second $40 refused (AWS allowed it)\n';
  BEGIN
    EXECUTE IMMEDIATE 'INSERT INTO CREDIT_LEDGER (customer_id, amount, reason) VALUES (''CUST-001'', 1, ''bypass'')';
    report := report || 'FAIL agent wrote to the ledger directly\n';
  EXCEPTION
    WHEN OTHER THEN report := report || IFF(CONTAINS(SQLERRM, 'not authorized') OR CONTAINS(SQLERRM, 'nsufficient privileges'), 'PASS', 'FAIL')
                                     || ' agent cannot write to the ledger directly\n';
  END;
  RETURN report;
END;
$$;

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
DELETE FROM CREDIT_LEDGER;
DELETE FROM RETURNS;
DELETE FROM ESCALATIONS;
