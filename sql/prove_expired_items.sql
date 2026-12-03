-- Expired and expiring soon each have one definition: stall_expired_items and
-- stall_expiring_items. A piece that expires today is still on the floor. A
-- donated piece is on neither list. The
-- vendor's page and the owner's report read the same list, and the store's
-- buy and a donation take only what stall_expired_items lists.
-- The script rolls back.

BEGIN;

UPDATE mall SET store_stock_enabled = true;

SELECT stall_seed_vendor('01900000-0000-7000-8000-00000000a101', 'expv', 'Eve', 'Pine');

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES
    ('01900000-0000-7000-8000-00000000a201', 'ExpPast', '01900000-0000-7000-8000-00000000a101', 'Past lamp', 1000, 'BC-EXP-PAST', DATE '2020-01-01', 1),
    ('01900000-0000-7000-8000-00000000a202', 'ExpToday', '01900000-0000-7000-8000-00000000a101', 'Today lamp', 1000, 'BC-EXP-TODAY', DATE '2020-01-01', 1),
    ('01900000-0000-7000-8000-00000000a203', 'ExpEdge', '01900000-0000-7000-8000-00000000a101', 'Edge lamp', 1000, 'BC-EXP-EDGE', DATE '2020-01-01', 1),
    ('01900000-0000-7000-8000-00000000a204', 'ExpLater', '01900000-0000-7000-8000-00000000a101', 'Later lamp', 1000, 'BC-EXP-LATER', DATE '2020-01-01', 1),
    ('01900000-0000-7000-8000-00000000a206', 'ExpGiven', '01900000-0000-7000-8000-00000000a101', 'Given lamp', 1000, 'BC-EXP-GIVEN', DATE '2020-01-01', 1);

UPDATE items SET expires_on = stall_business_date() - 1
WHERE id IN ('01900000-0000-7000-8000-00000000a201', '01900000-0000-7000-8000-00000000a206');
UPDATE items SET expires_on = stall_business_date() WHERE id = '01900000-0000-7000-8000-00000000a202';
UPDATE items SET expires_on = stall_expiring_soon_until() WHERE id = '01900000-0000-7000-8000-00000000a203';
UPDATE items SET expires_on = stall_expiring_soon_until() + 1 WHERE id = '01900000-0000-7000-8000-00000000a204';

INSERT INTO item_dispositions (item_id, kind) VALUES ('01900000-0000-7000-8000-00000000a206', 'donate');

DO $$
DECLARE
    expired text;
    expiring text;
    vendor_sees text;
BEGIN
    SELECT string_agg(code, ',' ORDER BY code) INTO expired
    FROM stall_expired_items WHERE vendor_id = '01900000-0000-7000-8000-00000000a101';
    IF expired IS DISTINCT FROM 'ExpPast' THEN
        RAISE EXCEPTION 'expired lists %, not only the piece past its date that is still on the floor', expired;
    END IF;

    SELECT string_agg(code, ',' ORDER BY code) INTO expiring
    FROM stall_expiring_items WHERE vendor_id = '01900000-0000-7000-8000-00000000a101';
    IF expiring IS DISTINCT FROM 'ExpEdge,ExpPast,ExpToday' THEN
        RAISE EXCEPTION 'expiring soon lists %', expiring;
    END IF;

    PERFORM set_config('stall.vendor_id', '01900000-0000-7000-8000-00000000a101', true);
    SELECT string_agg(code, ',' ORDER BY code) INTO vendor_sees FROM stall_vendor_expiring;
    IF vendor_sees IS DISTINCT FROM expiring THEN
        RAISE EXCEPTION 'the vendor sees % but the store lists %', vendor_sees, expiring;
    END IF;
    PERFORM set_config('stall.vendor_id', '', true);

    IF (SELECT string_agg(code, ',' ORDER BY code) FROM stall_report_expiring()
        WHERE code LIKE 'Exp%') IS DISTINCT FROM expiring THEN
        RAISE EXCEPTION 'the owner''s report does not match expiring soon';
    END IF;
END $$;

-- A piece that expires today has not expired: it cannot be donated.
DO $$
BEGIN
    INSERT INTO item_dispositions (item_id, kind) VALUES ('01900000-0000-7000-8000-00000000a202', 'donate');
    RAISE EXCEPTION 'a piece that expires today was donated';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%only an expired consigned piece can leave the floor%' THEN
            RAISE;
        END IF;
END $$;

ROLLBACK;
