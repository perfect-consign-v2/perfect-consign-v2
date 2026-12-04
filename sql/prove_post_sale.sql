-- post_sale sells the shift's open ticket: the lines come from ticket_quote,
-- layaway deposits from layaway_balance, the cash step from the mall, a
-- vendor draw only from the buyer's own open payable, and a stored value only
-- by its kind. It keeps the cash handed over, writes the sale lines, links the
-- shift and the check, closes the ticket, and posts the ticket once. The
-- script rolls back.

BEGIN;

UPDATE mall SET tax_bps = 800, commission_bps = 2500, cash_round_minor = 5;

CREATE FUNCTION pg_temp.refused(attempt text, wanted text, words text) RETURNS void
    LANGUAGE plpgsql
    AS $fn$
BEGIN
    EXECUTE attempt;
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'accepted: %', attempt;
EXCEPTION
    WHEN OTHERS THEN
        IF SQLSTATE <> wanted OR SQLERRM NOT LIKE '%' || words || '%' THEN
            RAISE EXCEPTION 'refused % with % %, wanted % %', attempt, SQLSTATE, SQLERRM, wanted, words;
        END IF;
END;
$fn$;

SELECT seed_vendor('01900000-0000-7000-8000-00000000c201', 'salea', 'Sal', 'Able');
SELECT seed_vendor('01900000-0000-7000-8000-00000000c202', 'saleb', 'Sam', 'Baker');
INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES ('01900000-0000-7000-8000-00000000c301', 'SaleLamp', '01900000-0000-7000-8000-00000000c201', 'Lamp', 1003, 'BC-SALE-LAMP', business_date(), 1),
       ('01900000-0000-7000-8000-00000000c302', 'SaleVase', '01900000-0000-7000-8000-00000000c202', 'Vase', 2500, 'BC-SALE-VASE', business_date(), 1),
       ('01900000-0000-7000-8000-00000000c303', 'SaleBowl', '01900000-0000-7000-8000-00000000c202', 'Bowl', 700, 'BC-SALE-BOWL', business_date(), 1);
INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000c022', '01900000-0000-7000-8000-000000000001', business_date() - 5, business_date() + 5, 'open');
INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES ('01900000-0000-7000-8000-00000000c12b', '01900000-0000-7000-8000-000000000d10', 'Sal',
        '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 0);
INSERT INTO stored_values (id, kind, number) VALUES ('01900000-0000-7000-8000-00000000c501', 'gift_card', 'GD-SALE-PROOF');
SELECT post_vendor_memo('01900000-0000-7000-8000-00000000c201', 'credit', 300, 'Owed', business_date(), repeat('a', 32));
SELECT issue_stored_value('gift_card', 'GD-SALE-FUNDED', 2000, 'card', NULL, business_date(), '01900000-0000-7000-8000-00000000c12b', repeat('b', 32));
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

INSERT INTO tickets (id, session_id) VALUES ('01900000-0000-7000-8000-00000000c401', '01900000-0000-7000-8000-00000000c12b');
INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
VALUES ('01900000-0000-7000-8000-00000000c401', 1, '01900000-0000-7000-8000-00000000c301', 1003);

DO $$
DECLARE
    ticket constant uuid := '01900000-0000-7000-8000-00000000c401';
    shift constant uuid := '01900000-0000-7000-8000-00000000c12b';
    due bigint := ticket_due('01900000-0000-7000-8000-00000000c401');
    rounded bigint;
    sold uuid;
BEGIN
    rounded := due + cash_round_delta(due, 5);
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, NULL)', ticket, '[{"role":"cash","amount":5000}]', business_date()), '23514', 'needs an open register');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, %L, %L, %L)', ticket, '[{"role":"cash","amount":5000}]', 'sale:nope', business_date(), shift), '23514', 'key does not match');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, '[{"role":"layaway_deposit","amount":5000}]', business_date(), shift), '22023', 'each tender once');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, '[{"role":"card","amount":5},{"role":"card","amount":5}]', business_date(), shift), '22023', 'each tender once');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, format('[{"role":"card","amount":%s}]', due - 1), business_date(), shift), '23514', 'add up to the amount due');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, '[{"role":"checks","amount":1}]', business_date(), shift), '22023', 'needs a check number');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, 100, NULL, %L, %L)', ticket, format('[{"role":"cash","amount":%s}]', rounded), business_date(), shift), '23514', 'less than the cash due');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, '[{"role":"vendor_draw","amount":1,"ref":"01900000-0000-7000-8000-00000000c201"}]', business_date(), shift), '23514', 'Choose a vendor');
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket, '[{"role":"gift_card","amount":1,"ref":"01900000-0000-7000-8000-00000000c301"}]', business_date(), shift), '23514', 'gift card number is not on file');

    sold := post_sale(ticket, '[{"role":"cash","amount":5000}]', NULL, NULL, 'sale:' || ticket::text, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT sum(line.debit_minor) FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = sold AND role.role = 'cash') <> rounded
       OR (SELECT tendered_minor FROM journal_cash_tendered WHERE journal_id = sold) <> 5000 THEN
        RAISE EXCEPTION 'cash was not posted at the step with the handed amount kept';
    END IF;
    IF (SELECT status FROM tickets WHERE id = ticket) <> 'posted'
       OR NOT EXISTS (SELECT 1 FROM sale_lines WHERE journal_id = sold AND item_id = '01900000-0000-7000-8000-00000000c301')
       OR NOT EXISTS (SELECT 1 FROM register_session_posts WHERE session_id = shift AND journal_id = sold) THEN
        RAISE EXCEPTION 'the sale did not close the ticket on the shift';
    END IF;
    IF post_sale(ticket, '[{"role":"card","amount":1}]', NULL, NULL, NULL, business_date(), shift) <> sold THEN
        RAISE EXCEPTION 'the same ticket sold twice';
    END IF;
END $$;

-- Two vendors, a layaway deposit, a gift card, a check and the buyer's own draw.
INSERT INTO tickets (id, session_id, buyer_id)
VALUES ('01900000-0000-7000-8000-00000000c402', '01900000-0000-7000-8000-00000000c12b', '01900000-0000-7000-8000-00000000c201');
INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
VALUES ('01900000-0000-7000-8000-00000000c402', 1, '01900000-0000-7000-8000-00000000c302', 2500),
       ('01900000-0000-7000-8000-00000000c402', 2, '01900000-0000-7000-8000-00000000c303', 700);

DO $$
DECLARE
    ticket constant uuid := '01900000-0000-7000-8000-00000000c402';
    shift constant uuid := '01900000-0000-7000-8000-00000000c12b';
    funded uuid := (SELECT id FROM stored_values WHERE number = 'GD-SALE-FUNDED');
    due bigint;
    draw bigint := vendor_open_payable('01900000-0000-7000-8000-00000000c201');
    sold uuid;
BEGIN
    PERFORM layaway_hold(ticket, '{"card":1000}', NULL, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    UPDATE tickets SET status = 'open' WHERE id = ticket;
    due := ticket_due(ticket);
    PERFORM pg_temp.refused(format('SELECT post_sale(%L, %L, NULL, NULL, NULL, %L, %L)', ticket,
        format('[{"role":"vendor_draw","amount":%s,"ref":"01900000-0000-7000-8000-00000000c201"}]', draw + 1), business_date(), shift), '23514', 'limited to the open payable');

    sold := post_sale(ticket, format('[{"role":"vendor_draw","amount":%s,"ref":"01900000-0000-7000-8000-00000000c201"},{"role":"gift_card","amount":500,"ref":"%s"},{"role":"checks","amount":%s}]',
        draw, funded, due - 1000 - draw - 500)::jsonb, ' 4410 ', NULL, NULL, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF layaway_balance(ticket) <> 0
       OR vendor_open_payable('01900000-0000-7000-8000-00000000c201') <> 0
       OR (SELECT check_number FROM register_checks WHERE journal_id = sold) IS DISTINCT FROM '4410'
       OR (SELECT count(*) FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
           WHERE line.journal_id = sold AND role.role = 'vendor_payable' AND line.credit_minor > 0) <> 1
       OR (SELECT count(*) FROM sale_lines WHERE journal_id = sold) <> 2
       OR EXISTS (SELECT 1 FROM journal_cash_tendered WHERE journal_id = sold) THEN
        RAISE EXCEPTION 'the mixed sale did not clear the deposit, the draw, the card and the check';
    END IF;
END $$;

ROLLBACK;
