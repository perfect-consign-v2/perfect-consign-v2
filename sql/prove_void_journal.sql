-- void_journal voids an entry from Money record with its exact reverse, dated
-- the original day or today. A register entry is voided on an open shift.
-- Reversals, entries already voided, and kinds with their own way back are not
-- voidable (journal_voidable). The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f751', '01900000-0000-7000-8000-000000000001', business_date() - 30, business_date() + 30, 'open');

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
    fixed uuid;
    voided uuid;
    shift uuid;
    dropped uuid;
BEGIN
    fixed := post_adjustment('VOID-ME', 'Wrong account', business_date() - 2, jsonb_build_array(
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'bank'), 'side', 'debit', 'amount', 700),
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'cash'), 'side', 'credit', 'amount', 700)));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF NOT journal_voidable(fixed) THEN
        RAISE EXCEPTION 'a fresh adjustment was not voidable';
    END IF;
    BEGIN
        SET CONSTRAINTS ALL DEFERRED;
        INSERT INTO journals (book_id, posting_key, posting_date, occurred_at, period_id, currency,
                              source_type, source_reference, description, debit_total_minor, credit_total_minor)
        SELECT journal.book_id, 'fixed-kind:' || kind.source, journal.posting_date, journal.occurred_at,
               journal.period_id, journal.currency, kind.source, journal.source_reference, journal.description, 700, 700
        FROM journals AS journal
        CROSS JOIN LATERAL unnest(ARRAY['period_close', 'check_disbursement', 'cash_disbursement', 'safe_disbursement', 'settlement',
                                        'rent_write_off', 'clawback_write_off', 'rent_write_off_recovery', 'clawback_write_off_recovery'])
             AS kind(source)
        WHERE journal.id = fixed;
        IF (SELECT count(*) FROM journals WHERE posting_key LIKE 'fixed-kind:%') <> 9 THEN
            RAISE EXCEPTION 'the closing, payout and write-off entries were not made';
        END IF;
        IF EXISTS (SELECT 1 FROM journals WHERE posting_key LIKE 'fixed-kind:%' AND journal_voidable(id)) THEN
            RAISE EXCEPTION 'a close, payout or write-off entry was voidable: %',
                (SELECT string_agg(source_type, ', ') FROM journals WHERE posting_key LIKE 'fixed-kind:%' AND journal_voidable(id));
        END IF;
        RAISE EXCEPTION USING ERRCODE = 'P0099', MESSAGE = 'undo';
    EXCEPTION
        WHEN SQLSTATE 'P0099' THEN
            NULL;
    END;
    PERFORM pg_temp.refused(format('SELECT void_journal(%L, %L, NULL)', fixed, business_date() - 1), '22023', 'the original date or today');
    voided := void_journal(fixed, business_date(), NULL);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT is_reversal AND reverses_journal_id = fixed AND posting_date = business_date() FROM journals WHERE id = voided) IS NOT TRUE THEN
        RAISE EXCEPTION 'the void is not a reversal of the entry dated today';
    END IF;
    IF journal_voidable(fixed) OR journal_voidable(voided) THEN
        RAISE EXCEPTION 'a voided entry or its void stayed voidable';
    END IF;
    PERFORM pg_temp.refused(format('SELECT void_journal(%L, NULL, NULL)', fixed), '23514', 'cannot be voided');

    INSERT INTO register_sessions (register_id, cashier, opening_counts, opening_cash_minor)
    VALUES ('01900000-0000-7000-8000-000000000d10', 'Ada',
            '{"10000":0,"5000":1,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 5000)
    RETURNING id INTO shift;
    dropped := drop_cash('01900000-0000-7000-8000-000000000d10', 1000, business_date(), repeat('9', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    PERFORM pg_temp.refused(format('SELECT void_journal(%L, NULL, NULL)', dropped), '23514', 'needs an open register');
    voided := void_journal(dropped, NULL, shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF NOT EXISTS (SELECT 1 FROM register_session_posts WHERE session_id = shift AND journal_id = voided) THEN
        RAISE EXCEPTION 'the drawer void was not put on the shift';
    END IF;
    IF register_expected_cash(shift) <> 5000 THEN
        RAISE EXCEPTION 'voiding the drop did not put the cash back in the drawer';
    END IF;
END $$;

ROLLBACK;
