-- The store's poster writes the books only through the posting functions: it
-- cannot insert a journal or a line, call post_lines or on_drawer, or write the
-- side tables the functions keep (sale and return lines, drawer and check
-- links, cash handed over, run links, memos, store uses, buys, stored values)
-- or the list of drawer kinds.
-- It can still read them and call a posting function. The script rolls back.

BEGIN;

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000a811', '01900000-0000-7000-8000-000000000001', business_date() - 5, business_date() + 5, 'open');
SELECT seed_vendor('01900000-0000-7000-8000-00000000a821', 'ledgerpost', 'Lee', 'Post');

CREATE FUNCTION pg_temp.denied(attempt text) RETURNS void
    LANGUAGE plpgsql
    AS $fn$
BEGIN
    EXECUTE attempt;
    RAISE EXCEPTION 'the poster was allowed: %', attempt;
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END;
$fn$;

GRANT EXECUTE ON FUNCTION pg_temp.denied(text) TO pc2_poster;

DO $$
DECLARE
    attempt text;
    memo uuid;
BEGIN
    SET LOCAL ROLE pc2_poster;
    FOREACH attempt IN ARRAY ARRAY[
        $q$INSERT INTO journals (book_id, posting_key, posting_date, occurred_at, period_id, currency, source_type, source_reference, description, debit_total_minor, credit_total_minor)
           VALUES ('01900000-0000-7000-8000-000000000001', 'forged', business_date(), clock_timestamp(), '01900000-0000-7000-8000-00000000a811', 'USD', 'adjustment', 'forged', 'Forged', 1, 1)$q$,
        $q$INSERT INTO journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
           SELECT id, book_id, 99, '01900000-0000-7000-8000-000000000010', 1, 0 FROM journals LIMIT 1$q$,
        $q$SELECT post_lines('forged', business_date(), 'adjustment', 'forged', 'Forged',
           jsonb_build_array(posting_line('bank', 1, 0), posting_line('cash', 0, 1)))$q$,
        $q$SELECT on_drawer(uuidv7(), NULL, '1')$q$,
        $q$INSERT INTO sale_lines (journal_id, line_no, item_id, price_minor, quantity, commission_minor, tax_minor) VALUES (uuidv7(), 1, uuidv7(), 1, 1, 0, 0)$q$,
        $q$INSERT INTO item_returns (journal_id, sale_journal_id, item_id, price_minor, commission_minor, tax_minor) VALUES (uuidv7(), uuidv7(), uuidv7(), 1, 0, 0)$q$,
        $q$INSERT INTO register_session_posts (session_id, journal_id) VALUES (uuidv7(), uuidv7())$q$,
        $q$INSERT INTO register_checks (journal_id, check_number) VALUES (uuidv7(), '1')$q$,
        $q$INSERT INTO journal_cash_tendered (journal_id, tendered_minor) VALUES (uuidv7(), 1)$q$,
        $q$INSERT INTO payout_run_journals (run_id, journal_id, role) VALUES (uuidv7(), uuidv7(), 'settlement')$q$,
        $q$DELETE FROM payout_run_journals$q$,
        $q$INSERT INTO stored_values (kind, number) VALUES ('gift_card', 'FORGED')$q$,
        $q$UPDATE stored_values SET number = number$q$,
        $q$INSERT INTO drawer_sources (source_type, always_on_shift) VALUES ('adjustment', false)$q$,
        $q$UPDATE drawer_sources SET always_on_shift = false$q$
    ]
    LOOP
        PERFORM pg_temp.denied(attempt);
    END LOOP;
    memo := post_vendor_memo('01900000-0000-7000-8000-00000000a821', 'credit', 100, 'Owed', business_date(), repeat('a', 32));
    IF NOT EXISTS (SELECT 1 FROM journals WHERE id = memo) OR NOT EXISTS (SELECT 1 FROM vendor_memos WHERE journal_id = memo) THEN
        RAISE EXCEPTION 'the poster could not post through a posting function';
    END IF;
    RESET ROLE;
END $$;

ROLLBACK;
