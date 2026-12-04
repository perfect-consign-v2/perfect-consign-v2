-- post_adjustment and post_opening post lines a person typed. Each line names
-- a postable chart account, a side and an amount; a vendor or booth stay may
-- ride on an opening line. An adjustment touches only the accounts
-- chart_source_rules allows it and uses its reference once. Opening amounts
-- go only into an empty book, once. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f451', '01900000-0000-7000-8000-000000000001', '2043-01-01', '2043-12-31', 'open');

SELECT seed_vendor('01900000-0000-7000-8000-00000000f452', 'padj', 'Ann', 'Adjust');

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

CREATE FUNCTION pg_temp.account(wanted text) RETURNS text
    LANGUAGE sql
    AS $fn$ SELECT account_id::text FROM chart_roles WHERE role = wanted $fn$;

-- Opening amounts, while the book is empty.
DO $$
DECLARE
    opened uuid;
BEGIN
    IF EXISTS (SELECT 1 FROM journals) THEN
        RAISE EXCEPTION 'the proof store should start with an empty book';
    END IF;
    IF NOT opening_allowed() THEN
        RAISE EXCEPTION 'an empty book did not allow opening amounts';
    END IF;
    opened := post_opening('2043-01-01', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'debit', 'amount', 50000),
        jsonb_build_object('account', pg_temp.account('vendor_payable'), 'side', 'credit', 'amount', 20000,
            'subledger_type', 'vendor', 'subledger_ref', '01900000-0000-7000-8000-00000000f452'),
        jsonb_build_object('account', pg_temp.account('retained_earnings'), 'side', 'credit', 'amount', 30000)
    ));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF vendor_open_payable('01900000-0000-7000-8000-00000000f452') <> 20000 THEN
        RAISE EXCEPTION 'the opening did not carry the vendor';
    END IF;
    IF opening_allowed() THEN
        RAISE EXCEPTION 'a second opening was allowed';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_opening(%L, %L)', '2043-01-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'debit', 'amount', 1),
        jsonb_build_object('account', pg_temp.account('bank'), 'side', 'credit', 'amount', 1))), '23514', 'only while the book has no other journal');
END $$;

-- Fix a mistake.
DO $$
DECLARE
    fixed uuid;
BEGIN
    fixed := post_adjustment(' FIX-1 ', 'Moved to the bank', '2043-02-01', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('bank'), 'side', 'debit', 'amount', 1000),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1000)
    ));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT posting_key || '/' || description FROM journals WHERE id = fixed) <> 'adjustment:FIX-1/Moved to the bank' THEN
        RAISE EXCEPTION 'the adjustment did not keep its reference and words';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-1', 'again', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('bank'), 'side', 'debit', 'amount', 1),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1))), '23505', 'already on an adjustment');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-2', 'payable', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('vendor_payable'), 'side', 'debit', 'amount', 1,
            'subledger_type', 'vendor', 'subledger_ref', '01900000-0000-7000-8000-00000000f452'),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1))), '23514', '');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-3', 'one line', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1))), '22023', 'at least two lines');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-4', 'sideways', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('bank'), 'side', 'up', 'amount', 1),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1))), '22023', 'a debit or a credit');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-5', 'no account', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', '01900000-0000-7000-8000-00000000ffff', 'side', 'debit', 'amount', 1),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 1))), '22023', 'an account and an amount');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'FIX-6', 'zero', '2043-02-02', jsonb_build_array(
        jsonb_build_object('account', pg_temp.account('bank'), 'side', 'debit', 'amount', 0),
        jsonb_build_object('account', pg_temp.account('cash'), 'side', 'credit', 'amount', 0))), '22023', 'an account and an amount');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', '  ', 'blank', '2043-02-02', '[]'), '22023', 'a source reference is required');
END $$;

ROLLBACK;
