-- post_expired_buy writes the store's buy of an expired consigned piece:
-- store purchases to the consignor's payable at the owner's price, and the
-- buy row, which turns the piece into store stock at that cost. The same form
-- posts once. A piece still in date, one already bought, a zero price and an
-- expired form are refused. The script rolls back.

BEGIN;

-- This proof posts on fixed days, so it opens a replay as the cutover load does.
SELECT open_replay('proof on fixed days');

UPDATE mall SET store_stock_enabled = true;

SELECT seed_vendor('01900000-0000-7000-8000-00000000f251', 'pbuy', 'Bo', 'Buy');

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES
    ('01900000-0000-7000-8000-00000000f252', 'PBUY-OLD', '01900000-0000-7000-8000-00000000f251', 'Old chair', 4000, 'BC-PBUY-OLD', DATE '2020-01-01', 1),
    ('01900000-0000-7000-8000-00000000f253', 'PBUY-NEW', '01900000-0000-7000-8000-00000000f251', 'New chair', 4000, 'BC-PBUY-NEW', DATE '2020-01-01', 1);
UPDATE items SET expires_on = business_date() - 1 WHERE id = '01900000-0000-7000-8000-00000000f252';
UPDATE items SET expires_on = business_date() + 30 WHERE id = '01900000-0000-7000-8000-00000000f253';

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000f254', '01900000-0000-7000-8000-000000000001', '2043-01-01', '2043-12-31', 'open');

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
    vendor uuid := '01900000-0000-7000-8000-00000000f251';
    bought uuid;
BEGIN
    bought := post_expired_buy('01900000-0000-7000-8000-00000000f252', 1500, '2043-02-01', repeat('f', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    IF vendor_open_payable(vendor) <> 1500 THEN
        RAISE EXCEPTION 'the buy did not pay the consignor';
    END IF;
    IF (SELECT placement || '/' || COALESCE(vendor_id::text, '-') || '/' || cost_minor FROM items WHERE id = '01900000-0000-7000-8000-00000000f252')
        IS DISTINCT FROM 'store/-/1500' THEN
        RAISE EXCEPTION 'the bought piece did not become store stock at its cost';
    END IF;
    IF post_expired_buy('01900000-0000-7000-8000-00000000f252', 1500, '2043-02-01', repeat('f', 32)) <> bought THEN
        RAISE EXCEPTION 'the same form posted twice';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_expired_buy(%L, 1500, %L, %L)', '01900000-0000-7000-8000-00000000f252', '2043-02-02', repeat('a', 32)), '23514', 'a buy takes a consigned piece');
    PERFORM pg_temp.refused(format('SELECT post_expired_buy(%L, 1500, %L, %L)', '01900000-0000-7000-8000-00000000f253', '2043-02-02', repeat('a', 32)), '23514', 'only an expired consigned piece');
    PERFORM pg_temp.refused(format('SELECT post_expired_buy(%L, 0, %L, %L)', '01900000-0000-7000-8000-00000000f253', '2043-02-02', repeat('a', 32)), '22023', 'a positive amount');
    PERFORM pg_temp.refused(format('SELECT post_expired_buy(%L, 1500, %L, %L)', '01900000-0000-7000-8000-00000000f2ff', '2043-02-02', repeat('a', 32)), '23514', 'Choose an item.');
    PERFORM pg_temp.refused(format('SELECT post_expired_buy(%L, 1500, %L, %L)', '01900000-0000-7000-8000-00000000f253', '2043-02-02', 'x'), '23514', 'this form has expired');
END $$;

ROLLBACK;
