-- close_register and drop_cash run a register shift's money in the database.
-- A drop moves drawer cash to the safe once per form, dated inside the shift
-- and not after today. A close checks the bills and coins against the counted
-- cash, refuses a count that differs from what the drawer should hold until it
-- is confirmed, then posts the over or short and closes the shift. The script
-- rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f651', '01900000-0000-7000-8000-000000000001', business_date() - 30, business_date() + 30, 'open');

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
    register uuid := '01900000-0000-7000-8000-000000000d10';
    shift uuid;
    dropped uuid;
    counts jsonb := '{"10000":0,"5000":1,"2000":2,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}';
BEGIN
    INSERT INTO register_sessions (register_id, cashier, opening_counts, opening_cash_minor)
    VALUES (register, 'Ada', counts, 9000)
    RETURNING id INTO shift;

    PERFORM pg_temp.refused(format('SELECT drop_cash(%L, 1000, %L, %L)', register, business_date() + 1, repeat('a', 32)), '22023', 'after today');
    PERFORM pg_temp.refused(format('SELECT drop_cash(%L, 1000, %L, %L)', register, business_date() - 1, repeat('a', 32)), '22023', 'before the register was opened');
    dropped := drop_cash(register, 2000, business_date(), repeat('a', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF drop_cash(register, 2000, business_date(), repeat('a', 32)) <> dropped THEN
        RAISE EXCEPTION 'the same drop form dropped twice';
    END IF;
    IF register_expected_cash(shift) <> 7000 THEN
        RAISE EXCEPTION 'the drop did not leave $70.00 in the drawer';
    END IF;

    PERFORM pg_temp.refused(format('SELECT close_register(%L, %L, 6000, 0, 0, false, %L)', register, '{"10000":0,"5000":1,"2000":0,"1000":1,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', business_date()), '23514', 'does not match the expected drawer');
    PERFORM pg_temp.refused(format('SELECT close_register(%L, %L, 6500, 0, 0, true, %L)', register, '{"10000":0,"5000":1,"2000":0,"1000":1,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', business_date()), '23514', 'counted cash is the bill and coin count');
    IF close_register(register, '{"10000":0,"5000":1,"2000":0,"1000":1,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 6000, 0, 0, true, business_date()) <> shift THEN
        RAISE EXCEPTION 'the close did not name its shift';
    END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
    IF NOT EXISTS (
        SELECT 1
        FROM register_session_posts AS post
        JOIN journals AS journal ON journal.id = post.journal_id
        JOIN journal_lines AS line ON line.journal_id = journal.id
        JOIN chart_roles AS role ON role.account_id = line.account_id
        WHERE post.session_id = shift AND journal.source_type = 'register_variance'
          AND role.role = 'cash_over_short' AND line.debit_minor = 1000
    ) THEN
        RAISE EXCEPTION 'the $10.00 short was not posted';
    END IF;
    IF (SELECT closed_at IS NULL FROM register_sessions WHERE id = shift) THEN
        RAISE EXCEPTION 'the shift did not close';
    END IF;
    PERFORM pg_temp.refused(format('SELECT close_register(%L, %L, 0, 0, 0, true, %L)', register, '{}', business_date()), '23514', 'the register is not open');
END $$;

ROLLBACK;
