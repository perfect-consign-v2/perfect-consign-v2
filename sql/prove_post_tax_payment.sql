-- post_tax_payment pays the state its sales tax: sales tax payable to the
-- bank, never more than the store holds, and each reference once. It refuses
-- a blank reference and a zero amount. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f351', '01900000-0000-7000-8000-000000000001', '2043-01-01', '2043-12-31', 'open');

-- $250.00 of sales tax held, put there by an adjustment.
SELECT post_lines('adjustment:proof-tax', '2043-03-31', 'adjustment', 'proof-tax', 'Tax held',
    jsonb_build_array(posting_line('cash', 25000, 0), posting_line('sales_tax_payable', 0, 25000)));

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
    held bigint;
    paid uuid;
BEGIN
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0) INTO held
    FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
    WHERE role.role = 'sales_tax_payable';
    PERFORM pg_temp.refused(format('SELECT post_tax_payment(%L, %s, %L)', 'TOO-MUCH', held + 1, '2043-04-15'), '23514', 'cannot be more than the sales tax the store holds');
    IF held < 25000 THEN
        RAISE EXCEPTION 'the proof holds no tax to pay';
    END IF;
    IF held > 0 THEN
        paid := post_tax_payment(' CA-2043-Q1 ', held, '2043-04-15');
        SET CONSTRAINTS ALL IMMEDIATE;
        IF (SELECT source_reference FROM journals WHERE id = paid) <> 'CA-2043-Q1' THEN
            RAISE EXCEPTION 'the reference was not kept trimmed';
        END IF;
        PERFORM pg_temp.refused(format('SELECT post_tax_payment(%L, 1, %L)', 'CA-2043-Q1', '2043-04-16'), '23505', 'already on a tax payment');
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_tax_payment(%L, 100, %L)', '  ', '2043-04-15'), '22023', 'a source reference is required');
    PERFORM pg_temp.refused(format('SELECT post_tax_payment(%L, 0, %L)', 'X', '2043-04-15'), '22023', 'a positive amount');
END $$;

ROLLBACK;
