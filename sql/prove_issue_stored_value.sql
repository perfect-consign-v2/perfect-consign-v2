-- issue_stored_value sells a gift certificate, gift card or store credit at a
-- register: the tender to the stored value's account on the open shift, with
-- a check's number kept. A typed number is used as is and only once per kind;
-- with none, the database makes one (GC-, GD- or SC- and ten characters) and
-- the form token posts it once. The script rolls back.

BEGIN;

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f851', '01900000-0000-7000-8000-000000000001', business_date() - 30, business_date() + 30, 'open');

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

DO $$
DECLARE
    shift uuid;
    typed uuid;
    made uuid;
    again uuid;
    by_check uuid;
BEGIN
    INSERT INTO register_sessions (register_id, cashier, opening_counts, opening_cash_minor)
    VALUES ('01900000-0000-7000-8000-000000000d10', 'Ada',
            '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 0)
    RETURNING id INTO shift;
    PERFORM pg_temp.refused(format('SELECT issue_stored_value(%L, %L, 2500, %L, NULL, %L, NULL, %L)', 'gift_card', '', 'cash', business_date(), repeat('a', 32)), '23514', 'needs an open register');

    typed := issue_stored_value('gift_certificate', ' GC-PAPER-1 ', 2500, 'cash', NULL, business_date(), shift, repeat('a', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT number FROM stored_values AS held JOIN journal_lines AS line ON line.subledger_ref = held.id::text WHERE line.journal_id = typed)
        IS DISTINCT FROM 'GC-PAPER-1' THEN
        RAISE EXCEPTION 'the typed number was not kept';
    END IF;
    PERFORM pg_temp.refused(format('SELECT issue_stored_value(%L, %L, 100, %L, NULL, %L, %L, %L)', 'gift_certificate', 'gc-paper-1', 'cash', business_date(), shift, repeat('b', 32)), 'P1003', 'already used');

    made := issue_stored_value('gift_card', '', 1000, 'card', NULL, business_date(), shift, repeat('c', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT source_reference FROM journals WHERE id = made) !~ '^GD-[A-HJ-NP-Z2-9]{10}$' THEN
        RAISE EXCEPTION 'the made gift card number is not GD- and ten characters';
    END IF;
    again := issue_stored_value('gift_card', '', 1000, 'card', NULL, business_date(), shift, repeat('c', 32));
    IF again <> made THEN
        RAISE EXCEPTION 'the same form sold two gift cards';
    END IF;

    PERFORM pg_temp.refused(format('SELECT issue_stored_value(%L, %L, 100, %L, NULL, %L, %L, %L)', 'store_credit', '', 'checks', business_date(), shift, repeat('d', 32)), '22023', 'needs a check number');
    by_check := issue_stored_value('store_credit', '', 500, 'checks', ' 1042 ', business_date(), shift, repeat('d', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT check_number FROM register_checks WHERE journal_id = by_check) IS DISTINCT FROM '1042' THEN
        RAISE EXCEPTION 'the check number was not kept';
    END IF;
    PERFORM pg_temp.refused(format('SELECT issue_stored_value(%L, %L, 0, %L, NULL, %L, %L, %L)', 'gift_card', '', 'cash', business_date(), shift, repeat('e', 32)), '22023', 'cash, card, or a check');
    PERFORM pg_temp.refused(format('SELECT issue_stored_value(%L, %L, 100, %L, NULL, %L, %L, %L)', 'coupon', '', 'cash', business_date(), shift, repeat('e', 32)), '22023', 'Choose a gift certificate');
END $$;

ROLLBACK;
