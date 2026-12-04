-- post_store_use writes a store use itself: store purchases to the vendor's
-- payable at the agreed price, the store use row, and one fewer on hand. The
-- same form posts once. It refuses an unknown tag, a blank piece or note, a
-- zero price and an expired form. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

SELECT seed_vendor('01900000-0000-7000-8000-00000000f151', 'puse', 'Pat', 'Use');

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES ('01900000-0000-7000-8000-00000000f152', 'PUSE-1', '01900000-0000-7000-8000-00000000f151', 'Shop lamp', 3000, 'BC-PUSE-1', DATE '2043-01-02', 2);

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f153', '01900000-0000-7000-8000-000000000001', '2043-01-01', '2043-12-31', 'open');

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
    vendor uuid := '01900000-0000-7000-8000-00000000f151';
    used uuid;
    again uuid;
BEGIN
    used := post_store_use(vendor, ' puse-1 ', 1800, 'Shop lamp', 'Lamp for the counter', '2043-02-01', repeat('d', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF vendor_open_payable(vendor) <> 1800 THEN
        RAISE EXCEPTION 'the store use did not pay the vendor the agreed price';
    END IF;
    IF (SELECT quantity FROM items WHERE id = '01900000-0000-7000-8000-00000000f152') <> 1 THEN
        RAISE EXCEPTION 'the store use did not take one off the count';
    END IF;
    IF (SELECT amount_minor || '/' || description || '/' || memo FROM store_uses WHERE journal_id = used)
        IS DISTINCT FROM '1800/Shop lamp/Lamp for the counter' THEN
        RAISE EXCEPTION 'the store use row was not written whole';
    END IF;
    again := post_store_use(vendor, 'PUSE-1', 1800, 'Shop lamp', 'Lamp for the counter', '2043-02-01', repeat('d', 32));
    IF again <> used THEN
        RAISE EXCEPTION 'the same form posted twice';
    END IF;

    PERFORM pg_temp.refused(format('SELECT post_store_use(%L, %L, 100, %L, %L, %L, %L)', vendor, 'NOPE', 'x', 'y', '2043-02-02', repeat('e', 32)), '23514', 'a store use needs an item');
    PERFORM pg_temp.refused(format('SELECT post_store_use(%L, %L, 100, %L, %L, %L, %L)', vendor, 'PUSE-1', ' ', 'y', '2043-02-02', repeat('e', 32)), '22023', 'names the piece');
    PERFORM pg_temp.refused(format('SELECT post_store_use(%L, %L, 0, %L, %L, %L, %L)', vendor, 'PUSE-1', 'x', 'y', '2043-02-02', repeat('e', 32)), '22023', 'a positive amount');
    PERFORM pg_temp.refused(format('SELECT post_store_use(%L, %L, 100, %L, %L, %L, %L)', vendor, 'PUSE-1', 'x', 'y', '2043-02-02', 'old'), '23514', 'this form has expired');
END $$;

ROLLBACK;
