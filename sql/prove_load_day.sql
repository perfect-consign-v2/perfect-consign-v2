-- A cutover load day. While a transaction holds one, business_date() answers
-- that day for every rule, and its postings may carry it. Only the schema
-- owner opens one; the web's poster role can neither open nor read one, and a
-- load day written in another transaction does not count. The script rolls
-- back.

BEGIN;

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

GRANT EXECUTE ON FUNCTION pg_temp.refused(text, text, text) TO pc2_poster;

-- The web cannot open a load day or read one.
DO $$
BEGIN
    SET LOCAL ROLE pc2_poster;
    PERFORM pg_temp.refused('SELECT open_load_day(''2026-11-15'', ''sneak'')', '42501', 'permission denied');
    PERFORM pg_temp.refused('SELECT day FROM load_days', '42501', 'permission denied');
    PERFORM pg_temp.refused('INSERT INTO load_days (day, reason) VALUES (''2026-11-15'', ''sneak'')', '42501', 'permission denied');
    RESET ROLE;
END $$;

-- A load day from another transaction does not count.
INSERT INTO load_days (day, reason, written_xid) VALUES ('2001-01-01', 'old load', '1'::xid8);

DO $$
DECLARE
    real_day constant date := business_date();
BEGIN
    IF real_day = DATE '2001-01-01' THEN
        RAISE EXCEPTION 'another transaction''s load day was used';
    END IF;
END $$;

-- The owner opens November 15th: every rule, and the web's poster in the
-- same transaction, sees that day, and a posting may carry it.
DO $$
DECLARE
    posted uuid;
BEGIN
    PERFORM open_load_day('2026-11-15', 'cutover load: PC1 sale 123');
    IF business_date() <> DATE '2026-11-15' THEN
        RAISE EXCEPTION 'the load day did not become the store''s day';
    END IF;
    SET LOCAL ROLE pc2_poster;
    IF business_date() <> DATE '2026-11-15' THEN
        RAISE EXCEPTION 'the poster did not see the load day';
    END IF;
    posted := post_adjustment('LOAD-1', 'Loaded', '2026-11-15', jsonb_build_array(
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'bank'), 'side', 'debit', 'amount', 100),
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'cash'), 'side', 'credit', 'amount', 100)
    ));
    RESET ROLE;
    IF (SELECT posting_date FROM journals WHERE id = posted) <> DATE '2026-11-15' THEN
        RAISE EXCEPTION 'the loaded posting did not carry its day';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM posting_backdates WHERE kind = 'replay' AND written_xid = pg_current_xact_id()) THEN
        RAISE EXCEPTION 'opening a load day did not open a replay';
    END IF;
    -- One load day per transaction, and its record is kept as written.
    PERFORM pg_temp.refused('SELECT open_load_day(''2026-11-16'', ''second'')', '23505', 'load_days_pkey');
    PERFORM pg_temp.refused('UPDATE load_days SET day = ''2026-11-16''', '25006', 'cannot be changed');
    PERFORM pg_temp.refused('DELETE FROM load_days', '25006', 'cannot be changed');
    PERFORM pg_temp.refused('TRUNCATE load_days', '25006', '');
    PERFORM pg_temp.refused('SELECT open_load_day(NULL, ''none'')', '22023', 'Enter the day being loaded');
END $$;

ROLLBACK;
