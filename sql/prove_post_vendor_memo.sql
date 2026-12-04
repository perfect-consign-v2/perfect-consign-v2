-- post_vendor_memo writes a vendor memo itself: the lines come from the
-- direction and amount, the memo row names the vendor and the reason, and a
-- second press of the same form returns the first journal. It refuses a
-- missing vendor, a bad direction, a zero amount, a blank reason and an
-- expired form. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

SELECT seed_vendor('01900000-0000-7000-8000-00000000e351', 'pmemo', 'Pia', 'Memo', 0);

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000e352', '01900000-0000-7000-8000-000000000001', '2043-01-01', '2043-12-31', 'open');

CREATE FUNCTION pg_temp.refused(attempt text, wanted text, words text) RETURNS void
    LANGUAGE plpgsql
    AS $fn$
BEGIN
    EXECUTE attempt;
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
    vendor uuid := '01900000-0000-7000-8000-00000000e351';
    credit uuid;
    debit uuid;
    again uuid;
BEGIN
    credit := post_vendor_memo(vendor, 'credit', 2500, '  Price tag was wrong  ', '2043-03-02', repeat('a', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF vendor_open_payable(vendor) <> 2500 THEN
        RAISE EXCEPTION 'a credit memo did not add to what the store owes';
    END IF;
    IF (SELECT reason || '/' || direction || '/' || amount_minor FROM vendor_memos WHERE journal_id = credit)
        IS DISTINCT FROM 'Price tag was wrong/credit/2500' THEN
        RAISE EXCEPTION 'the memo row was not written whole';
    END IF;

    again := post_vendor_memo(vendor, 'credit', 9999, 'Other', '2043-03-02', repeat('a', 32));
    IF again <> credit OR (SELECT count(*) FROM journals WHERE posting_key = 'vendor-memo:' || repeat('a', 32)) <> 1 THEN
        RAISE EXCEPTION 'a second press posted again';
    END IF;

    debit := post_vendor_memo(vendor, 'debit', 1000, 'Broken lamp', '2043-03-03', repeat('b', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF vendor_open_payable(vendor) <> 1500 THEN
        RAISE EXCEPTION 'a debit memo did not take from what the store owes';
    END IF;
    IF (SELECT string_agg(role.role || ':' || line.debit_minor || ':' || line.credit_minor, ' ' ORDER BY line.line_no)
        FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = debit) IS DISTINCT FROM 'vendor_payable:1000:0 vendor_charge:0:1000' THEN
        RAISE EXCEPTION 'the debit memo lines are wrong';
    END IF;

    PERFORM pg_temp.refused(format('SELECT post_vendor_memo(%L, %L, 100, %L, %L, %L)', '01900000-0000-7000-8000-00000000e3ff', 'credit', 'x', '2043-03-04', repeat('c', 32)), '23514', 'a vendor memo needs a vendor');
    PERFORM pg_temp.refused(format('SELECT post_vendor_memo(%L, %L, 100, %L, %L, %L)', vendor, 'sideways', 'x', '2043-03-04', repeat('c', 32)), '22023', 'credits or debits');
    PERFORM pg_temp.refused(format('SELECT post_vendor_memo(%L, %L, 0, %L, %L, %L)', vendor, 'credit', 'x', '2043-03-04', repeat('c', 32)), '22023', 'a positive amount');
    PERFORM pg_temp.refused(format('SELECT post_vendor_memo(%L, %L, 100, %L, %L, %L)', vendor, 'credit', '   ', '2043-03-04', repeat('c', 32)), '22023', 'needs a reason');
    PERFORM pg_temp.refused(format('SELECT post_vendor_memo(%L, %L, 100, %L, %L, %L)', vendor, 'credit', 'x', '2043-03-04', 'short'), '23514', 'this form has expired');
END $$;

ROLLBACK;
