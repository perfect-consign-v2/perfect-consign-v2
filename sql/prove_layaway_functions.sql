-- layaway_hold takes a deposit on the open ticket of the shift in cash, card
-- or a check, below what the ticket owes, and parks it as a layaway;
-- layaway_cancel pays every deposit back the way it came and drops the
-- ticket. Both post on an open shift. The script rolls back.

BEGIN;

UPDATE mall SET tax_bps = 0, commission_bps = 0, cash_round_minor = 0;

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

SELECT seed_vendor('01900000-0000-7000-8000-00000000d192', 'layfn', 'Lee', 'Lay', 0);
INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES ('01900000-0000-7000-8000-00000000d182', 'LayFnCoat', '01900000-0000-7000-8000-00000000d192', 'Wool coat', 1000,
        'BC-LAYFN-COAT', business_date(), 1);
INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000d187', '01900000-0000-7000-8000-000000000001', business_date() - 5, business_date() + 5, 'open');
INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES ('01900000-0000-7000-8000-00000000d12b', '01900000-0000-7000-8000-000000000d10', 'Lee',
        '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 0);
INSERT INTO tickets (id, session_id) VALUES ('01900000-0000-7000-8000-00000000d172', '01900000-0000-7000-8000-00000000d12b');
INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
VALUES ('01900000-0000-7000-8000-00000000d172', 1, '01900000-0000-7000-8000-00000000d182', 1000);

DO $$
DECLARE
    ticket constant uuid := '01900000-0000-7000-8000-00000000d172';
    shift constant uuid := '01900000-0000-7000-8000-00000000d12b';
    held uuid;
    refund uuid;
BEGIN
    IF ticket_due(ticket) <> 1000 THEN
        RAISE EXCEPTION 'the ticket does not owe its price';
    END IF;
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, NULL)', ticket, '{"cash":100}', business_date()), '23514', 'needs an open register');
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, %L)', ticket, '{"store_credit":100}', business_date(), shift), '22023', 'cash, card, or a check');
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, %L)', ticket, '{"cash":-5}', business_date(), shift), '22023', 'cash, card, or a check');
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, %L)', ticket, '{"cash":600,"card":400}', business_date(), shift), '23514', 'cannot pass the amount due');
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, %L)', ticket, '{"cash":0}', business_date(), shift), '23514', 'cannot pass the amount due');
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, %L, %L, %L)', ticket, '{"checks":200}', ' ', business_date(), shift), '22023', 'needs a check number');

    IF layaway_hold(ticket, '{"cash":300,"checks":200}', ' 77 ', business_date(), shift) <> 2 THEN
        RAISE EXCEPTION 'a cash and check layaway is not two deposits';
    END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
    SELECT journal.id INTO held
    FROM journals AS journal JOIN register_checks AS checks ON checks.journal_id = journal.id
    WHERE journal.source_type = 'layaway_deposit' AND journal.source_reference = ticket::text AND checks.check_number = '77';
    IF layaway_balance(ticket) <> 500
       OR (SELECT status FROM tickets WHERE id = ticket) <> 'layaway'
       OR (SELECT count(*) FROM register_session_posts AS post JOIN journals AS journal ON journal.id = post.journal_id
           WHERE post.session_id = shift AND journal.source_type = 'layaway_deposit') <> 2
       OR held IS NULL THEN
        RAISE EXCEPTION 'the deposits were not held on the shift with the check';
    END IF;
    PERFORM pg_temp.refused(format('SELECT layaway_hold(%L, %L, NULL, %L, %L)', ticket, '{"cash":100}', business_date(), shift), '23514', 'no open ticket');

    PERFORM pg_temp.refused(format('SELECT layaway_cancel(%L, %L, NULL)', ticket, business_date()), '23514', 'needs an open register');
    IF layaway_cancel(ticket, business_date(), shift) <> ticket THEN
        RAISE EXCEPTION 'the cancel did not name its ticket';
    END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
    SELECT id INTO refund FROM journals WHERE source_type = 'layaway_refund' AND source_reference = held::text;
    IF layaway_balance(ticket) <> 0
       OR EXISTS (SELECT 1 FROM tickets WHERE id = ticket)
       OR (SELECT check_number FROM register_checks WHERE journal_id = refund) IS DISTINCT FROM '77'
       OR (SELECT sum(line.credit_minor) FROM journal_lines AS line
           JOIN journals AS journal ON journal.id = line.journal_id AND journal.source_type = 'layaway_refund'
           JOIN chart_roles AS role ON role.account_id = line.account_id
           WHERE role.role IN ('cash', 'checks')
             AND EXISTS (SELECT 1 FROM register_session_posts WHERE session_id = shift AND journal_id = journal.id)) <> 500 THEN
        RAISE EXCEPTION 'the cancel did not pay the deposit back the way it came';
    END IF;
    PERFORM pg_temp.refused(format('SELECT layaway_cancel(%L, %L, %L)', ticket, business_date(), shift), '23514', 'not parked');
END $$;

ROLLBACK;
