-- Posting dates. Every posting function checks the day the app sends it: the
-- store's today always; an earlier day only with evidence written in the same
-- transaction, either a replay the schema owner opens (the cutover load, a
-- demo load, a proof or a test) or the owner's backdate for that very day,
-- with a reason that is kept. A later day is refused without a replay. The
-- web's poster role cannot open a replay, cannot write evidence by hand, and a
-- backdate record cannot be changed. The script rolls back.

BEGIN;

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

GRANT EXECUTE ON FUNCTION pg_temp.refused(text, text, text) TO pc2_poster;

CREATE FUNCTION pg_temp.lines(amount bigint) RETURNS jsonb
    LANGUAGE sql
    AS $fn$
    SELECT jsonb_build_array(
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'bank'), 'side', 'debit', 'amount', amount),
        jsonb_build_object('account', (SELECT account_id::text FROM chart_roles WHERE role = 'cash'), 'side', 'credit', 'amount', amount)
    );
$fn$;

GRANT EXECUTE ON FUNCTION pg_temp.lines(bigint) TO pc2_poster;

DO $$
DECLARE
    mall_id uuid;
BEGIN
    SELECT id INTO mall_id FROM platform.tenants WHERE schema_name = current_schema();
    DELETE FROM platform.owners WHERE tenant_id = mall_id;
    INSERT INTO platform.owners (id, tenant_id, username, password_hash)
    VALUES ('01900000-0000-7000-8000-00000000bd01', mall_id, 'owner', 'hash');
END $$;

INSERT INTO staff (id, username, display_name, password_hash, role)
VALUES ('01900000-0000-7000-8000-00000000bd02', 'bdmanager', 'Back Manager', '$2y$10$proofproofproofproofproofproo', 'manager');

-- As the web's poster: today posts; yesterday and tomorrow do not; the poster
-- cannot open a replay or write a backdate record by hand.
DO $$
DECLARE
    yesterday constant date := business_date() - 1;
    tomorrow constant date := business_date() + 1;
    posted uuid;
BEGIN
    SET LOCAL ROLE pc2_poster;
    posted := post_adjustment('BD-TODAY', 'Today', business_date(), pg_temp.lines(100));
    IF (SELECT posting_date FROM journals WHERE id = posted) <> business_date() THEN
        RAISE EXCEPTION 'today did not post on today';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'BD-PAST', 'Past', yesterday, pg_temp.lines(100)),
        '23514', 'Only the owner can date an entry before today, with a reason');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'BD-NEXT', 'Next', tomorrow, pg_temp.lines(100)),
        '22023', 'cannot be dated after today');
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, NULL, %L)', 'BD-NULL', 'None', pg_temp.lines(100)),
        '22023', 'Enter the date');
    PERFORM pg_temp.refused('SELECT open_replay(''sneak'')', '42501', 'permission denied');
    PERFORM pg_temp.refused(
        format('INSERT INTO posting_backdates (kind, reason) VALUES (%L, %L)', 'replay', 'sneak'),
        '42501', 'permission denied'
    );
    -- A manager is not the owner, the owner needs a reason, and today needs
    -- nothing: none of these records anything, so the earlier day stays refused.
    IF owner_backdate(yesterday, 'late', '01900000-0000-7000-8000-00000000bd02', 'bdmanager') IS NOT NULL
       OR owner_backdate(yesterday, '  ', '01900000-0000-7000-8000-00000000bd01', 'owner') IS NOT NULL
       OR owner_backdate(business_date(), 'not needed', '01900000-0000-7000-8000-00000000bd01', 'owner') IS NOT NULL THEN
        RAISE EXCEPTION 'a backdate was recorded without the owner, a reason and an earlier day';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'BD-PAST2', 'Past', yesterday, pg_temp.lines(100)),
        '23514', 'Only the owner can date an entry before today, with a reason');
    PERFORM pg_temp.refused(
        format('SELECT owner_backdate(%L, %L, %L, %L)', yesterday, repeat('x', 501), '01900000-0000-7000-8000-00000000bd01', 'owner'),
        '22023', 'Enter a shorter reason'
    );
    RESET ROLE;
END $$;

-- The owner's backdate covers that one earlier day, in this transaction, and
-- keeps who and why. Another earlier day still needs its own.
DO $$
DECLARE
    yesterday constant date := business_date() - 1;
    kept uuid;
    posted uuid;
BEGIN
    SET LOCAL ROLE pc2_poster;
    kept := owner_backdate(yesterday, ' Forgot to enter the bank deposit ', '01900000-0000-7000-8000-00000000bd01', 'owner');
    posted := post_adjustment('BD-OWNER', 'Late deposit', yesterday, pg_temp.lines(200));
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'BD-OTHER', 'Other day', yesterday - 1, pg_temp.lines(100)),
        '23514', 'Only the owner can date an entry before today');
    RESET ROLE;
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT posting_date FROM journals WHERE id = posted) <> yesterday THEN
        RAISE EXCEPTION 'the owner backdate did not post on its day';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM posting_backdates
        WHERE id = kept AND kind = 'owner' AND on_date = yesterday
          AND reason = 'Forgot to enter the bank deposit'
          AND actor_account = '01900000-0000-7000-8000-00000000bd01' AND actor_username = 'owner'
    ) THEN
        RAISE EXCEPTION 'the owner backdate did not keep who and why';
    END IF;
END $$;

-- Evidence from another transaction does not count.
DO $$
DECLARE
    yesterday constant date := business_date() - 2;
BEGIN
    INSERT INTO posting_backdates (kind, on_date, reason, actor_account, actor_username, written_xid)
    VALUES ('owner', yesterday, 'old', '01900000-0000-7000-8000-00000000bd01', 'owner', '1'::xid8);
    INSERT INTO posting_backdates (kind, reason, written_xid) VALUES ('replay', 'old', '1'::xid8);
    PERFORM pg_temp.refused(format('SELECT post_adjustment(%L, %L, %L, %L)', 'BD-STALE', 'Stale', yesterday, pg_temp.lines(100)),
        '23514', 'Only the owner can date an entry before today');
END $$;

-- A backdate record is kept as written.
DO $$
BEGIN
    PERFORM pg_temp.refused('UPDATE posting_backdates SET reason = ''changed''', '25006', 'cannot be changed');
    PERFORM pg_temp.refused('DELETE FROM posting_backdates', '25006', 'cannot be changed');
    PERFORM pg_temp.refused('TRUNCATE posting_backdates', '25006', '');
    PERFORM pg_temp.refused(
        format('INSERT INTO posting_backdates (kind, on_date, reason) VALUES (%L, %L, %L)', 'owner', business_date() - 1, 'nobody'),
        '23514', 'posting_backdates_shape_chk'
    );
END $$;

-- A rent charge may carry the day the database gives its month for that stay
-- (the month's first day, or the move-in day) without evidence.
INSERT INTO booths (id, code, name) VALUES ('01900000-0000-7000-8000-00000000bd21', 'bd1', 'Backdate booth');
SELECT seed_vendor('01900000-0000-7000-8000-00000000bd22', 'bdv', 'Bea', 'Date');
INSERT INTO booth_assignments (id, booth_id, vendor_id, starts_on)
VALUES ('01900000-0000-7000-8000-00000000bd23', '01900000-0000-7000-8000-00000000bd21', '01900000-0000-7000-8000-00000000bd22',
        rent_period_start(business_date()) - interval '1 month');
INSERT INTO assignment_rent (assignment_id, amount_minor) VALUES ('01900000-0000-7000-8000-00000000bd23', 5000);

DO $$
DECLARE
    last_month constant date := (rent_period_start(business_date()) - interval '1 month')::date;
    posted uuid;
BEGIN
    SET LOCAL ROLE pc2_poster;
    PERFORM pg_temp.refused(
        format('SELECT post_rent_charge(%L, %L, %L)', '01900000-0000-7000-8000-00000000bd23', last_month, last_month + 3),
        '23514', 'Only the owner can date an entry before today'
    );
    posted := post_rent_charge('01900000-0000-7000-8000-00000000bd23', last_month, last_month);
    RESET ROLE;
    IF (SELECT posting_date FROM journals WHERE id = posted) <> last_month THEN
        RAISE EXCEPTION 'the rent charge did not keep its month''s day';
    END IF;
END $$;

-- A replay opened by the schema owner covers any day in its transaction.
DO $$
DECLARE
    earlier constant date := business_date() - 40;
    later constant date := business_date() + 3;
    first_posted uuid;
    second_posted uuid;
BEGIN
    PERFORM open_replay('cutover load');
    first_posted := post_adjustment('BD-REPLAY-1', 'Replayed', earlier, pg_temp.lines(100));
    second_posted := post_adjustment('BD-REPLAY-2', 'Replayed', later, pg_temp.lines(100));
    IF (SELECT posting_date FROM journals WHERE id = first_posted) <> earlier
       OR (SELECT posting_date FROM journals WHERE id = second_posted) <> later THEN
        RAISE EXCEPTION 'a replay did not post on its days';
    END IF;
    PERFORM pg_temp.refused('SELECT open_replay(''   '')', '23514', 'posting_backdates_reason_chk');
END $$;

ROLLBACK;
