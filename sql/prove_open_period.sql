-- A posting function opens the year its day falls in when no period holds it:
-- the calendar year, trimmed to the days between the periods around it. A day
-- inside a closed period is refused. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

SELECT seed_vendor('01900000-0000-7000-8000-00000000a931', 'yearopen', 'Yolanda', 'Open');
INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000a911', '01900000-0000-7000-8000-000000000001', '2091-03-01', '2091-06-30', 'open'),
       ('01900000-0000-7000-8000-00000000a912', '01900000-0000-7000-8000-000000000001', '2089-01-01', '2089-12-31', 'closed');

DO $$
DECLARE
    early uuid;
    late uuid;
BEGIN
    early := post_vendor_memo('01900000-0000-7000-8000-00000000a931', 'credit', 100, 'January', '2091-01-15', repeat('a', 32));
    late := post_vendor_memo('01900000-0000-7000-8000-00000000a931', 'credit', 100, 'August', '2091-08-01', repeat('b', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT starts_on || ' ' || ends_on FROM accounting_periods AS period JOIN journals AS journal ON journal.period_id = period.id WHERE journal.id = early)
           <> '2091-01-01 2091-02-28'
       OR (SELECT starts_on || ' ' || ends_on FROM accounting_periods AS period JOIN journals AS journal ON journal.period_id = period.id WHERE journal.id = late)
           <> '2091-07-01 2091-12-31' THEN
        RAISE EXCEPTION 'the opened years were not trimmed to their neighbours';
    END IF;
    IF open_period('01900000-0000-7000-8000-000000000001', '2091-04-01') <> '01900000-0000-7000-8000-00000000a911' THEN
        RAISE EXCEPTION 'an open period was not reused';
    END IF;
    BEGIN
        PERFORM post_vendor_memo('01900000-0000-7000-8000-00000000a931', 'credit', 100, 'Closed', '2089-05-01', repeat('c', 32));
        RAISE EXCEPTION 'a closed day took a journal';
    EXCEPTION
        WHEN SQLSTATE '23514' THEN
            IF SQLERRM NOT LIKE '%already closed%' THEN
                RAISE;
            END IF;
    END;
END $$;

ROLLBACK;
