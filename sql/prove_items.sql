-- Proof for items. One transaction, then ROLLBACK.
-- Run with search_path set to the mall schema. The poster role is pc2_poster.

BEGIN;

DO $$
DECLARE
    extra_money integer;
    price_column integer;
    extra_facts integer;
BEGIN
    SELECT count(*) INTO extra_money
    FROM information_schema.columns
    WHERE table_schema = current_schema()
      AND table_name = 'items'
      AND column_name <> 'price_minor'
      AND column_name <> 'commission_bps'
      AND column_name <> 'quantity'
      AND column_name <> 'cost_minor'
      AND (
          data_type IN ('numeric', 'money', 'bigint', 'integer', 'smallint')
          OR column_name ~* '(amount|balance|minor|rate|price|total)'
      );

    IF extra_money <> 0 THEN
        RAISE EXCEPTION 'item table carries an extra money column';
    END IF;

    SELECT count(*) INTO price_column
    FROM information_schema.columns
    WHERE table_schema = current_schema()
      AND table_name = 'items'
      AND column_name = 'price_minor'
      AND data_type = 'bigint';

    IF price_column <> 1 THEN
        RAISE EXCEPTION 'asking price is missing';
    END IF;

    SELECT count(*) INTO extra_facts
    FROM information_schema.columns
    WHERE table_schema = current_schema()
      AND table_name = 'items'
      AND column_name IN ('status', 'booth_id');

    IF extra_facts <> 0 THEN
        RAISE EXCEPTION 'item table carries a status or a booth';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'items'
          AND column_name = 'quantity'
          AND data_type = 'integer'
          AND is_nullable = 'NO'
          AND column_default = '1'
    ) THEN
        RAISE EXCEPTION 'item quantity is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'items'
          AND column_name = 'barcode'
          AND data_type = 'text'
          AND is_nullable = 'NO'
    ) THEN
        RAISE EXCEPTION 'item barcode is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'items'
          AND column_name = 'commission_bps'
          AND data_type = 'integer'
          AND is_nullable = 'YES'
    ) THEN
        RAISE EXCEPTION 'item store take override is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'items'
          AND column_name = 'intake_on'
          AND data_type = 'date'
          AND is_nullable = 'NO'
    ) THEN
        RAISE EXCEPTION 'item intake date is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'items'
          AND column_name = 'expires_on'
          AND data_type = 'date'
          AND is_nullable = 'YES'
    ) THEN
        RAISE EXCEPTION 'item expire date is missing';
    END IF;
END $$;

SELECT seed_vendor('01900000-0000-7000-8000-000000000c10', 'item-ada', 'Ada', 'Item');

SELECT seed_vendor('01900000-0000-7000-8000-000000000c11', 'item-bee', 'Bee', 'Item');

INSERT INTO brands (id, name)
VALUES ('01900000-0000-7000-8000-000000000c20', 'Item brand');

INSERT INTO brands (id, name)
VALUES ('01900000-0000-7000-8000-000000000c21', 'Other brand');

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'blank tag was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('  padded', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'padded tag was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES (repeat('t', 41), '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'long tag was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c10', '', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'blank description was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c10', '  padded', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'padded description was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c10', repeat('d', 201), 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'long description was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c10', 'Vase', 0, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'zero price was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c10', 'Vase', -1, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'negative price was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', NULL, 'Vase', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'missing vendor was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_store_owner_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Tag', '01900000-0000-7000-8000-000000000c98', 'Vase', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'unknown vendor was accepted';
EXCEPTION
    WHEN SQLSTATE '23503' THEN
        IF SQLERRM NOT LIKE '%items_vendor_id_fkey%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, brand_id, description, price_minor, barcode, intake_on)
    VALUES (
        'Tag',
        '01900000-0000-7000-8000-000000000c10',
        '01900000-0000-7000-8000-000000000c99',
        'Vase',
        100,
        'BC-TRY',
        DATE '2026-09-27'
    );
    RAISE EXCEPTION 'unknown brand was accepted';
EXCEPTION
    WHEN SQLSTATE '23503' THEN
        IF SQLERRM NOT LIKE '%items_brand_id_fkey%' THEN
            RAISE;
        END IF;
END $$;

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on)
VALUES (
    '01900000-0000-7000-8000-000000000c01',
    'Ada',
    '01900000-0000-7000-8000-000000000c10',
    'Blue vase',
    1250,
    'BC-ADA',
    DATE '2026-09-27'
);

INSERT INTO items (id, code, vendor_id, brand_id, description, price_minor, barcode, intake_on)
VALUES (
    '01900000-0000-7000-8000-000000000c02',
    'Bee',
    '01900000-0000-7000-8000-000000000c10',
    '01900000-0000-7000-8000-000000000c20',
    'Green vase',
    1500,
    'BC-BEE',
    DATE '2026-09-01'
);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM items
        WHERE id = '01900000-0000-7000-8000-000000000c01'
          AND brand_id IS NULL
    ) THEN
        RAISE EXCEPTION 'an item without a brand was not stored';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM items
        WHERE id = '01900000-0000-7000-8000-000000000c01'
          AND barcode = 'BC-ADA'
          AND commission_bps IS NULL
          AND intake_on = DATE '2026-09-27'
          AND expires_on IS NULL
          AND quantity = 1
    ) THEN
        RAISE EXCEPTION 'an item did not keep an empty expire date and the consignor split';
    END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, NULL, DATE '2026-09-27');
    RAISE EXCEPTION 'a null barcode was accepted';
EXCEPTION
    WHEN SQLSTATE '23502' THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, '', DATE '2026-09-27');
    RAISE EXCEPTION 'a blank barcode was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_barcode_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, '  padded', DATE '2026-09-27');
    RAISE EXCEPTION 'a padded barcode was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_barcode_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, repeat('b', 101), DATE '2026-09-27');
    RAISE EXCEPTION 'a long barcode was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_barcode_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on, commission_bps)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'BC-RANGE', DATE '2026-09-27', -1);
    RAISE EXCEPTION 'a negative store take was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_commission_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on, commission_bps)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'BC-RANGE', DATE '2026-09-27', 10001);
    RAISE EXCEPTION 'a store take over 100 percent was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_commission_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on, expires_on)
    VALUES (
        'Bare',
        '01900000-0000-7000-8000-000000000c10',
        'Vase',
        100,
        'BC-EARLY',
        DATE '2026-09-27',
        DATE '2026-09-01'
    );
    RAISE EXCEPTION 'an expire date before intake was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_dates_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Bare', '01900000-0000-7000-8000-000000000c10', 'Vase', 100, 'bc-ada', DATE '2026-09-27');
    RAISE EXCEPTION 'barcode case collision was accepted';
EXCEPTION
    WHEN SQLSTATE 'P1002' THEN
        IF SQLERRM IS DISTINCT FROM 'That barcode is already used.' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('Ada', '01900000-0000-7000-8000-000000000c10', 'Copy', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'duplicate tag was accepted';
EXCEPTION
    WHEN SQLSTATE 'P1001' THEN
        IF SQLERRM IS DISTINCT FROM 'That tag is already used.' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('ada', '01900000-0000-7000-8000-000000000c11', 'Copy', 100, 'BC-TRY', DATE '2026-09-27');
    RAISE EXCEPTION 'tag case collision was accepted';
EXCEPTION
    WHEN SQLSTATE 'P1001' THEN
        IF SQLERRM IS DISTINCT FROM 'That tag is already used.' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    UPDATE items
    SET code = 'Ada'
    WHERE id = '01900000-0000-7000-8000-000000000c02';
    RAISE EXCEPTION 'tag collision was accepted';
EXCEPTION
    WHEN SQLSTATE 'P1001' THEN
        IF SQLERRM IS DISTINCT FROM 'That tag is already used.' THEN
            RAISE;
        END IF;
END $$;

UPDATE items
SET code = 'Cee',
    barcode = 'BC-CEE',
    vendor_id = '01900000-0000-7000-8000-000000000c11',
    brand_id = '01900000-0000-7000-8000-000000000c21',
    description = 'Moved vase',
    price_minor = 2500,
    commission_bps = 2500,
    intake_on = DATE '2026-09-01',
    expires_on = DATE '2026-10-01'
WHERE id = '01900000-0000-7000-8000-000000000c02';

SELECT change_item_quantity('01900000-0000-7000-8000-000000000c02', 4, NULL, 'staff', 'Proof desk', NULL);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM items
        WHERE id = '01900000-0000-7000-8000-000000000c02'
          AND code = 'Cee'
          AND vendor_id = '01900000-0000-7000-8000-000000000c11'
          AND brand_id = '01900000-0000-7000-8000-000000000c21'
          AND description = 'Moved vase'
          AND price_minor = 2500
          AND barcode = 'BC-CEE'
          AND commission_bps = 2500
          AND intake_on = DATE '2026-09-01'
          AND expires_on = DATE '2026-10-01'
          AND quantity = 4
    ) THEN
        RAISE EXCEPTION 'item fields were not saved';
    END IF;
END $$;

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on)
VALUES (
    '01900000-0000-7000-8000-000000000c03',
    'Gone',
    '01900000-0000-7000-8000-000000000c10',
    'Sold vase',
    100,
    'BC-GONE',
    DATE '2026-09-27'
);

DELETE FROM items WHERE id = '01900000-0000-7000-8000-000000000c03';

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM items WHERE id = '01900000-0000-7000-8000-000000000c03'
    ) THEN
        RAISE EXCEPTION 'unreferenced item was not deleted';
    END IF;
END $$;

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on)
VALUES (
    '01900000-0000-7000-8000-000000000c04',
    'Held',
    '01900000-0000-7000-8000-000000000c10',
    'Held vase',
    100,
    'BC-HELD',
    DATE '2026-09-27'
);

CREATE TABLE item_hold (
    item_id uuid NOT NULL REFERENCES items (id)
);

INSERT INTO item_hold (item_id)
VALUES ('01900000-0000-7000-8000-000000000c04');

DO $$
BEGIN
    DELETE FROM items WHERE id = '01900000-0000-7000-8000-000000000c04';
    RAISE EXCEPTION 'referenced item delete was accepted';
EXCEPTION
    WHEN SQLSTATE '23503' THEN
        IF SQLERRM NOT LIKE '%item_hold_item_id_fkey%' THEN
            RAISE;
        END IF;
END $$;

DROP TABLE item_hold;

DO $$
BEGIN
    DELETE FROM vendors WHERE id = '01900000-0000-7000-8000-000000000c10';
    RAISE EXCEPTION 'vendor delete with inventory was accepted';
EXCEPTION
    WHEN SQLSTATE '23503' THEN
        IF SQLERRM NOT LIKE '%items_vendor_id_fkey%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    DELETE FROM brands WHERE id = '01900000-0000-7000-8000-000000000c21';
    RAISE EXCEPTION 'brand delete with inventory was accepted';
EXCEPTION
    WHEN SQLSTATE '23503' THEN
        IF SQLERRM NOT LIKE '%items_brand_id_fkey%' THEN
            RAISE;
        END IF;
END $$;

-- The count change above is checked now, so its table can be altered below.
SET CONSTRAINTS item_quantity_changes_used_sealed IMMEDIATE;
SET CONSTRAINTS item_quantity_changes_used_sealed DEFERRED;

ALTER TABLE ticket_lines DROP CONSTRAINT ticket_lines_item_id_fkey;
ALTER TABLE sale_lines DROP CONSTRAINT sale_lines_item_id_fkey;
ALTER TABLE item_returns DROP CONSTRAINT item_returns_item_id_fkey;
ALTER TABLE payout_run_sales DROP CONSTRAINT payout_run_sales_item_id_fkey;
ALTER TABLE item_photos DROP CONSTRAINT item_photos_item_id_fkey;
ALTER TABLE item_buys DROP CONSTRAINT item_buys_item_id_fkey;
ALTER TABLE missed_sales DROP CONSTRAINT missed_sales_item_id_fkey;
ALTER TABLE store_uses DROP CONSTRAINT store_uses_item_id_fkey;
ALTER TABLE floor_findings DROP CONSTRAINT floor_findings_item_id_fkey;
ALTER TABLE pickups DROP CONSTRAINT pickups_item_id_fkey;
ALTER TABLE item_dispositions DROP CONSTRAINT item_dispositions_item_id_fkey;
ALTER TABLE item_price_events DROP CONSTRAINT item_price_events_item_id_fkey;
ALTER TABLE item_quantity_changes DROP CONSTRAINT item_quantity_changes_item_id_fkey;
ALTER TABLE commission_carry_entries DROP CONSTRAINT commission_carry_entries_item_id_fkey;

DO $$
BEGIN
    TRUNCATE items;
    RAISE EXCEPTION 'item truncate was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        NULL;
END $$;

DO $$
BEGIN
    ALTER TABLE items DISABLE TRIGGER items_no_truncate;
    RAISE EXCEPTION 'disabling the item trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be disabled%' THEN
            RAISE;
        END IF;
END $$;

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on)
VALUES (
    '01900000-0000-7000-8000-000000000c05',
    'Poster',
    '01900000-0000-7000-8000-000000000c10',
    'Poster vase',
    100,
    'BC-POSTER',
    DATE '2026-09-27'
);

DO $$
BEGIN
    SET LOCAL ROLE pc2_poster;
    DELETE FROM items WHERE id = '01900000-0000-7000-8000-000000000c05';
    IF EXISTS (
        SELECT 1 FROM items WHERE id = '01900000-0000-7000-8000-000000000c05'
    ) THEN
        RAISE EXCEPTION 'poster did not delete the item';
    END IF;
    BEGIN
        TRUNCATE items;
        RAISE EXCEPTION 'poster truncate was accepted';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;
    RESET ROLE;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on, quantity)
    VALUES ('Neg', '01900000-0000-7000-8000-000000000c10', 'Bad count', 100, 'BC-NEG', DATE '2026-09-27', -1);
    RAISE EXCEPTION 'a negative quantity was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_quantity_chk%' THEN
            RAISE;
        END IF;
END $$;


-- Instant Add needs a description, a price, a seller, and a quantity of at least one.
-- The form and the app refuse a blank or spaced field first; these rules stop it again here.
DO $$
DECLARE
    tried text;
BEGIN
    FOREACH tried IN ARRAY ARRAY['', '   ', ' Vase', E'Vase\t', E'\t', E'\n\r', E'Vase\x0B'] LOOP
        BEGIN
            INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
            VALUES ('RQ-DESC', '01900000-0000-7000-8000-000000000c10', tried, 100, 'BC-RQ-DESC', DATE '2026-09-27');
            RAISE EXCEPTION 'description % was accepted', quote_literal(tried);
        EXCEPTION
            WHEN SQLSTATE '23514' THEN
                IF SQLERRM NOT LIKE '%items_description_chk%' THEN
                    RAISE;
                END IF;
        END;
    END LOOP;
END $$;

DO $$
BEGIN
    INSERT INTO items (code, vendor_id, description, price_minor, barcode, intake_on)
    VALUES ('RQ-PRICE', '01900000-0000-7000-8000-000000000c10', 'Vase', 0, 'BC-RQ-PRICE', DATE '2026-09-27');
    RAISE EXCEPTION 'a zero price was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%items_price_chk%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint AS rule
        WHERE rule.conrelid = 'ticket_lines'::regclass
          AND rule.conname = 'ticket_lines_quantity_chk'
          AND rule.contype = 'c'
          AND rule.convalidated
          AND pg_get_constraintdef(rule.oid) = 'CHECK ((quantity > 0))'
    ) THEN
        RAISE EXCEPTION 'a ticket line can hold a quantity below one';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'ticket_lines'
          AND column_name = 'quantity'
          AND is_nullable = 'YES'
    ) THEN
        RAISE EXCEPTION 'a ticket line can hold no quantity';
    END IF;
    IF to_regclass('ticket_draft_lines') IS NOT NULL THEN
        RAISE EXCEPTION 'incomplete Instant Add lines still have a table';
    END IF;
END $$;

ROLLBACK;
