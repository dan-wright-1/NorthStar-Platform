-- Customer service: the data the agent works with, and the only four things it can do.
--   snow sql -c northstar -f snowflake/sql/09-service-tools.sql -D "repo=$(pwd -W)"
-- Same business rules as agent/tools.py in the course repo (cs401r-dwrigh63).
--
-- The agent's role, CS_AGENT, can call these procedures and nothing else: it has no access
-- to any table. The procedures run with their owner's rights, so the rules inside them
-- can't be talked around, whatever a customer types.
--
-- Re-running this resets the sample customers and orders. The ledger, returns and
-- escalations are kept.

USE ROLE DATA_ENGINEER;
USE WAREHOUSE NORTHSTAR_ELT_WH;
USE SCHEMA NORTHSTAR_DEV.SERVICE;

------------------------------------------------------------------------------
-- 1. Data
------------------------------------------------------------------------------
CREATE OR REPLACE TABLE CUSTOMERS (
  customer_id    VARCHAR NOT NULL,
  name           VARCHAR NOT NULL,
  email          VARCHAR NOT NULL,
  loyalty_tier   VARCHAR NOT NULL,
  loyalty_points INTEGER NOT NULL,
  last_credit_at TIMESTAMP_LTZ         -- also the row each credit request locks; see below
) COMMENT = 'Sample customers (made up), same as the AWS build';

INSERT INTO CUSTOMERS (customer_id, name, email, loyalty_tier, loyalty_points) VALUES
  ('CUST-001', 'Jordan Martinez', 'jordan.m@example.com', 'Gold',     2847),
  ('CUST-002', 'Alex Chen',       'alex.c@example.com',   'Platinum', 7420),
  ('CUST-003', 'Sam Williams',    'sam.w@example.com',    'Bronze',    312);

CREATE OR REPLACE TABLE ORDERS (
  order_id           VARCHAR       NOT NULL,
  customer_id        VARCHAR       NOT NULL,
  tier_at_purchase   VARCHAR       NOT NULL,   -- the return window depends on this, not today's tier
  status             VARCHAR       NOT NULL,
  order_date         DATE          NOT NULL,
  estimated_delivery DATE          NOT NULL,
  carrier            VARCHAR,
  tracking_number    VARCHAR,
  items              VARIANT       NOT NULL,
  total              NUMBER(10, 2) NOT NULL,
  payment_method     VARCHAR
) COMMENT = 'Sample orders, dated relative to the day this script runs';

INSERT INTO ORDERS
  SELECT 'ORD-2847301', 'CUST-001', 'Gold', 'Shipped', CURRENT_DATE - 3, CURRENT_DATE + 3, 'UPS', '1Z999AA10198765432',
         PARSE_JSON('[{"sku":"SKU-0063","name":"NorthStar Outerwear Item 63","qty":1,"price":189.00}]'), 189.00, 'Visa ending 4242'
  UNION ALL
  SELECT 'ORD-1234567', 'CUST-001', 'Gold', 'Shipped', CURRENT_DATE - 5, CURRENT_DATE + 2, 'UPS', '1Z999AA10123456784',
         PARSE_JSON('[{"sku":"SKU-0041","name":"NorthStar Footwear Item 41","qty":1,"price":129.99},{"sku":"SKU-0012","name":"NorthStar Accessories Item 12","qty":2,"price":24.99}]'), 179.97, 'Visa ending 4242'
  UNION ALL
  SELECT 'ORD-9876543', 'CUST-002', 'Platinum', 'Delivered', CURRENT_DATE - 75, CURRENT_DATE - 68, 'USPS', '9400111899223397626001',
         PARSE_JSON('[{"sku":"SKU-0088","name":"NorthStar Activewear Item 88","qty":1,"price":215.00}]'), 215.00, 'Mastercard ending 5555'
  UNION ALL
  SELECT 'ORD-5551234', 'CUST-003', 'Bronze', 'Processing', CURRENT_DATE, CURRENT_DATE + 5, 'FedEx', NULL,
         PARSE_JSON('[{"sku":"SKU-0007","name":"NorthStar Accessories Item 7","qty":3,"price":18.99}]'), 56.97, 'PayPal'
  UNION ALL  -- not in the AWS data: a final-sale order, so that rule can be tested
  SELECT 'ORD-7770001', 'CUST-002', 'Platinum', 'Delivered', CURRENT_DATE - 12, CURRENT_DATE - 8, 'UPS', '1Z999AA10777000111',
         PARSE_JSON('[{"sku":"SKU-0099","name":"NorthStar Clearance Item 99","qty":1,"price":80.00,"final_sale":true}]'), 80.00, 'Mastercard ending 5555';

CREATE TABLE IF NOT EXISTS CREDIT_LEDGER (
  credit_id   VARCHAR       NOT NULL DEFAULT UUID_STRING(),
  customer_id VARCHAR       NOT NULL,
  amount      NUMBER(10, 2) NOT NULL,
  reason      VARCHAR       NOT NULL,
  created_at  TIMESTAMP_LTZ NOT NULL DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Every credit given. The $50 cap is checked against the sum of this table';

CREATE TABLE IF NOT EXISTS RETURNS (
  return_id  VARCHAR       NOT NULL,
  order_id   VARCHAR       NOT NULL,
  reason     VARCHAR,
  status     VARCHAR       NOT NULL,
  created_at TIMESTAMP_LTZ NOT NULL DEFAULT CURRENT_TIMESTAMP()
);

CREATE TABLE IF NOT EXISTS ESCALATIONS (
  ticket_id     VARCHAR       NOT NULL,
  customer_id   VARCHAR       NOT NULL,
  kind          VARCHAR       NOT NULL,   -- 'support' or 'credit_approval'
  priority      VARCHAR       NOT NULL,
  issue_summary VARCHAR       NOT NULL,
  status        VARCHAR       NOT NULL DEFAULT 'Queued',
  created_at    TIMESTAMP_LTZ NOT NULL DEFAULT CURRENT_TIMESTAMP()
) COMMENT = 'Cases waiting for the human service team';

------------------------------------------------------------------------------
-- 2. Tools
------------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE LOOKUP_ORDER(order_id VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Order status, items and tracking'
EXECUTE AS OWNER
AS
$$
DECLARE
  result VARIANT;
BEGIN
  SELECT OBJECT_CONSTRUCT('order_id', o.order_id, 'customer_id', o.customer_id, 'status', o.status,
                          'order_date', o.order_date, 'estimated_delivery', o.estimated_delivery,
                          'carrier', o.carrier, 'tracking_number', o.tracking_number,
                          'items', o.items, 'total', o.total, 'payment_method', o.payment_method)
    INTO :result
    FROM ORDERS o WHERE o.order_id = UPPER(TRIM(:order_id));
  RETURN COALESCE(result, OBJECT_CONSTRUCT('error', 'ORDER_NOT_FOUND',
    'message', 'No order found with that ID. Please check the order ID and try again.')::VARIANT);
END;
$$;

CREATE OR REPLACE PROCEDURE INITIATE_RETURN(order_id VARCHAR, reason VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Start a return, if policy POL-RET-004 allows it'
EXECUTE AS OWNER
AS
$$
DECLARE
  id          VARCHAR DEFAULT UPPER(TRIM(order_id));
  found       INTEGER;
  o_status    VARCHAR;
  o_tier      VARCHAR;
  o_purchased DATE;
  o_delivered DATE;
  o_total     NUMBER(10, 2);
  final_sale  BOOLEAN;
  window_end  DATE;
  fee         NUMBER(10, 2);
  return_id   VARCHAR;
BEGIN
  SELECT COUNT(*), MAX(status), MAX(tier_at_purchase), MAX(order_date), MAX(estimated_delivery), MAX(total),
         MAX(IFF(ARRAY_SIZE(FILTER(items::ARRAY, i -> i:final_sale::BOOLEAN = TRUE)) > 0, 1, 0)) = 1
    INTO :found, :o_status, :o_tier, :o_purchased, :o_delivered, :o_total, :final_sale
    FROM ORDERS WHERE order_id = :id;

  IF (found = 0) THEN
    RETURN OBJECT_CONSTRUCT('error', 'ORDER_NOT_FOUND', 'message', 'No order found with ID ' || id || '.');
  END IF;

  -- Section 4: final sale overrides every tier and every window.
  IF (final_sale) THEN
    RETURN OBJECT_CONSTRUCT('error', 'FINAL_SALE', 'message',
      'Order ' || id || ' contains final sale merchandise. Per POL-RET-004 §4, final sale items cannot be returned or exchanged at any tier.');
  END IF;

  IF (o_status = 'Processing') THEN
    RETURN OBJECT_CONSTRUCT('error', 'ORDER_NOT_ELIGIBLE', 'message',
      'Order ' || id || ' is still being processed and cannot be returned yet.');
  END IF;

  -- Section 1: 30 days from delivery, 60 if Platinum at purchase. Section 1.2: purchases from
  -- Nov 1 to Dec 24 run to Jan 31 if that is later.
  IF (o_status = 'Delivered') THEN
    window_end := DATEADD('day', IFF(o_tier = 'Platinum', 60, 30), o_delivered);
    IF (TO_CHAR(o_purchased, 'MMDD') BETWEEN '1101' AND '1224') THEN
      window_end := GREATEST(window_end, DATE_FROM_PARTS(YEAR(o_purchased) + 1, 1, 31));
    END IF;
    IF (CURRENT_DATE() > window_end) THEN
      RETURN OBJECT_CONSTRUCT('error', 'OUTSIDE_RETURN_WINDOW', 'message',
        'The return window for order ' || id || ' closed on ' || window_end || '. Per POL-RET-004 §1, it is '
        || IFF(o_tier = 'Platinum', '60', '30') || ' days from delivery for a ' || o_tier || ' member. An exception requires a person.');
    END IF;
  END IF;

  fee := IFF(o_tier IN ('Gold', 'Platinum'), 0, 7.95);              -- Section 6.2
  return_id := 'RTN-' || UPPER(LEFT(REPLACE(UUID_STRING(), '-'), 10));
  INSERT INTO RETURNS (return_id, order_id, reason, status) VALUES (:return_id, :id, :reason, 'Initiated');
  RETURN OBJECT_CONSTRUCT('return_id', return_id, 'status', 'Initiated',
                          'return_shipping_fee', fee, 'eligible_refund', o_total - fee);
END;
$$;

CREATE OR REPLACE PROCEDURE ESCALATE_TO_HUMAN(customer_id VARCHAR, issue_summary VARCHAR, priority VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Hand the conversation to a person'
EXECUTE AS OWNER
AS
$$
DECLARE
  ticket VARCHAR DEFAULT 'TKT-' || UPPER(LEFT(REPLACE(UUID_STRING(), '-'), 10));
  level  VARCHAR DEFAULT IFF(LOWER(priority) = 'urgent', 'urgent', 'normal');
BEGIN
  INSERT INTO ESCALATIONS (ticket_id, customer_id, kind, priority, issue_summary)
    VALUES (:ticket, COALESCE(:customer_id, 'UNKNOWN'), 'support', :level, COALESCE(:issue_summary, ''));
  RETURN OBJECT_CONSTRUCT('ticket_id', ticket, 'priority', level,
                          'message', 'Your case is with a specialist (ticket ' || ticket || ').');
END;
$$;

-- The credit cap: $50 per customer in any 30 days, however many requests it is split into.
--
-- On AWS, the policy engine checked each call alone, so two $40 credits both passed. Here the
-- running total decides. The order of steps matters: the UPDATE comes first because it locks
-- the customer's row until COMMIT. Two requests at the same moment therefore queue up, and the
-- second one sees the first one's credit. Adding up first would let both through.
CREATE OR REPLACE PROCEDURE APPLY_LOYALTY_CREDIT(customer_id VARCHAR, amount NUMBER(10, 2), reason VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Give a loyalty credit, up to $50 per customer per 30 days'
EXECUTE AS OWNER
AS
$$
DECLARE
  cap_usd     NUMBER(10, 2) DEFAULT 50;   -- the two numbers to change if the policy changes
  cap_days    INTEGER       DEFAULT 30;
  already     NUMBER(10, 2);
  new_balance INTEGER;
  ticket      VARCHAR;
BEGIN
  IF (amount IS NULL OR amount <= 0) THEN
    RETURN OBJECT_CONSTRUCT('success', FALSE, 'error', 'INVALID_AMOUNT', 'message', 'Credit amount must be positive.');
  END IF;

  BEGIN TRANSACTION;
  UPDATE CUSTOMERS SET last_credit_at = CURRENT_TIMESTAMP() WHERE customer_id = :customer_id;
  IF (SQLROWCOUNT = 0) THEN
    ROLLBACK;
    RETURN OBJECT_CONSTRUCT('success', FALSE, 'error', 'CUSTOMER_NOT_FOUND', 'message', 'No customer found with that ID.');
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO :already FROM CREDIT_LEDGER
    WHERE customer_id = :customer_id AND created_at > DATEADD('day', -1 * :cap_days, CURRENT_TIMESTAMP());

  IF (already + amount > cap_usd) THEN
    ROLLBACK;
    ticket := 'MGR-' || UPPER(LEFT(REPLACE(UUID_STRING(), '-'), 10));
    INSERT INTO ESCALATIONS (ticket_id, customer_id, kind, priority, issue_summary)
      SELECT :ticket, :customer_id, 'credit_approval', 'normal',
             'Credit of $' || :amount || ' requested; $' || :already || ' already given in the last '
             || :cap_days || ' days. Reason: ' || COALESCE(:reason, '(none)');
    RETURN OBJECT_CONSTRUCT('success', FALSE, 'approval_required', TRUE, 'ticket_id', ticket,
      'message', 'This credit needs manager approval. Request ' || ticket || ' has been submitted.');
  END IF;

  INSERT INTO CREDIT_LEDGER (customer_id, amount, reason) VALUES (:customer_id, :amount, COALESCE(:reason, '(none)'));
  UPDATE CUSTOMERS SET loyalty_points = loyalty_points + (:amount * 100) WHERE customer_id = :customer_id;  -- 100 points = $1
  SELECT loyalty_points INTO :new_balance FROM CUSTOMERS WHERE customer_id = :customer_id;
  COMMIT;
  RETURN OBJECT_CONSTRUCT('success', TRUE, 'approval_required', FALSE, 'amount_credited', amount,
                          'points_added', amount * 100, 'new_balance', new_balance);
EXCEPTION
  WHEN OTHER THEN
    ROLLBACK;
    RAISE;
END;
$$;

------------------------------------------------------------------------------
-- 3. Policy documents, one row per section, ready to be searched.
------------------------------------------------------------------------------
CREATE STAGE IF NOT EXISTS POLICY_FILES COMMENT = 'northstar-policy-docs/*.md';
PUT 'file://<% repo %>/snowflake/data/northstar-policy-docs/*.md' @POLICY_FILES AUTO_COMPRESS = FALSE OVERWRITE = TRUE;
CREATE OR REPLACE TEMPORARY FILE FORMAT WHOLE_FILE
  TYPE = CSV FIELD_DELIMITER = NONE RECORD_DELIMITER = NONE ESCAPE_UNENCLOSED_FIELD = NONE;

CREATE OR REPLACE TABLE POLICY_DOCS AS
WITH files AS (
  SELECT METADATA$FILENAME AS file_name, REPLACE($1, '\r') AS body
  FROM @POLICY_FILES (FILE_FORMAT => 'WHOLE_FILE')
),
sections AS (
  -- Start a new section at every "## " or "### " heading.
  SELECT f.file_name,
         REGEXP_SUBSTR(f.body, '\\*\\*Document ID:\\*\\* *([^ \\n]+)', 1, 1, 'e') AS document_id,
         s.index AS section_no, TRIM(s.value, ' \n-') AS section
  FROM files f,
       LATERAL SPLIT_TO_TABLE(REGEXP_REPLACE(f.body, '\\n(#{2,3} )', '\n~~~SECTION~~~\\1'), '~~~SECTION~~~') s
)
SELECT
  COALESCE(document_id, file_name)                          AS document_id,
  section_no,
  TRIM(LTRIM(SPLIT_PART(section, '\n', 1), '#'))            AS heading,
  TRIM(SUBSTR(section, POSITION('\n' IN section)), ' \n')   AS body
FROM sections
WHERE section LIKE '##%' AND POSITION('\n' IN section) > 0 AND LENGTH(body) > 0;

------------------------------------------------------------------------------
-- 4. Access
------------------------------------------------------------------------------
USE ROLE SYSADMIN;
GRANT USAGE ON PROCEDURE NORTHSTAR_DEV.SERVICE.LOOKUP_ORDER(VARCHAR)                          TO ROLE CS_AGENT;
GRANT USAGE ON PROCEDURE NORTHSTAR_DEV.SERVICE.INITIATE_RETURN(VARCHAR, VARCHAR)              TO ROLE CS_AGENT;
GRANT USAGE ON PROCEDURE NORTHSTAR_DEV.SERVICE.ESCALATE_TO_HUMAN(VARCHAR, VARCHAR, VARCHAR)   TO ROLE CS_AGENT;
GRANT USAGE ON PROCEDURE NORTHSTAR_DEV.SERVICE.APPLY_LOYALTY_CREDIT(VARCHAR, NUMBER, VARCHAR) TO ROLE CS_AGENT;
GRANT SELECT, UPDATE ON TABLE NORTHSTAR_DEV.SERVICE.ESCALATIONS TO ROLE CS_TEAM;

SELECT document_id, COUNT(*) AS sections, MAX(LENGTH(body)) AS longest
FROM NORTHSTAR_DEV.SERVICE.POLICY_DOCS GROUP BY document_id ORDER BY document_id;
