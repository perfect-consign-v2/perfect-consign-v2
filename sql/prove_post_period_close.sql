-- post_period_close closes a year itself: each revenue and expense account's
-- movement goes to retained earnings and the period closes. An empty period
-- closes quietly with no journal. A closed period, and a date that is neither
-- the last day nor today inside the period, are refused. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES
    ('01900000-0000-7000-8000-00000000f551', '01900000-0000-7000-8000-000000000001', '2044-01-01', '2044-12-31', 'open'),
    ('01900000-0000-7000-8000-00000000f552', '01900000-0000-7000-8000-000000000001', '2045-01-01', '2045-12-31', 'open'),
    ('01900000-0000-7000-8000-00000000f553', '01900000-0000-7000-8000-000000000001', '2046-01-01', '2046-12-31', 'open');

SELECT post_adjustment('YEAR-REV', 'Commission', '2044-03-01', jsonb_build_array(
    jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'cash'), 'side', 'debit', 'amount', 9000),
    jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'commission_revenue'), 'side', 'credit', 'amount', 9000)));
SELECT post_adjustment('YEAR-EXP', 'Supplies', '2044-04-01', jsonb_build_array(
    jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'operating_expense'), 'side', 'debit', 'amount', 2500),
    jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'cash'), 'side', 'credit', 'amount', 2500)));
SET CONSTRAINTS ALL IMMEDIATE;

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
    closed uuid;
BEGIN
    PERFORM pg_temp.refused(format('SELECT post_period_close(%L, %L)', '01900000-0000-7000-8000-00000000f551', '2044-06-30'), '22023', 'dated its last day');
    closed := post_period_close('01900000-0000-7000-8000-00000000f551', NULL);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT posting_date FROM journals WHERE id = closed) <> DATE '2044-12-31' THEN
        RAISE EXCEPTION 'the close was not dated the last day';
    END IF;
    IF (SELECT string_agg(role.role || ':' || line.debit_minor || ':' || line.credit_minor, ' ' ORDER BY role.role)
        FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = closed)
        IS DISTINCT FROM 'commission_revenue:9000:0 operating_expense:0:2500 retained_earnings:0:6500' THEN
        RAISE EXCEPTION 'the close lines are wrong';
    END IF;
    IF (SELECT status FROM accounting_periods WHERE id = '01900000-0000-7000-8000-00000000f551') <> 'closed' THEN
        RAISE EXCEPTION 'the period did not close';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_period_close(%L, NULL)', '01900000-0000-7000-8000-00000000f551'), '23514', 'already closed');

    IF post_period_close('01900000-0000-7000-8000-00000000f552', NULL) IS NOT NULL THEN
        RAISE EXCEPTION 'an empty year posted a journal';
    END IF;
    IF (SELECT status FROM accounting_periods WHERE id = '01900000-0000-7000-8000-00000000f552') <> 'closed' THEN
        RAISE EXCEPTION 'an empty year did not close';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_period_close(%L, NULL)', '01900000-0000-7000-8000-00000000f5ff'), '23503', 'does not exist');
END $$;

ROLLBACK;
