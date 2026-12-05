-- Proof that a vendor code is never used twice (owner 2026-12-04, C23):
-- 1. The add-vendor form's offer (next_vendor_code) is the lowest whole number
--    no vendor ever had; leading zeros count as the number; letter codes are
--    never offered and do not block a number.
-- 2. A code in use is refused as before, also when typed with other letter
--    case (101a for 101A) or other leading zeros (01 or 2 for 1 or 002); a
--    vendor may write their own code with other zeros or case.
-- 3. A code a vendor gave up by renumbering, or that a deleted vendor had, is
--    refused for anyone else; the vendor who had it may take it back.
-- 4. A retired code (retire_vendor_code, as the move from PC1 does for the
--    numbers it leaves behind) is refused and never offered; retiring a code a
--    vendor holds changes nothing.
-- 5. The kept codes cannot be changed, deleted or truncated.
-- One transaction, then ROLLBACK.

BEGIN;

DO $$
DECLARE
    first_id uuid := '01900000-0000-7000-8000-00000000c501';
    second_id uuid := '01900000-0000-7000-8000-00000000c502';
    third_id uuid := '01900000-0000-7000-8000-00000000c503';
    offered text;
    kept text;
BEGIN
    IF EXISTS (SELECT 1 FROM vendors) OR EXISTS (SELECT 1 FROM vendor_codes_used) THEN
        RAISE EXCEPTION 'this proof starts from a store with no vendors';
    END IF;
    IF next_vendor_code() IS DISTINCT FROM '1' THEN
        RAISE EXCEPTION 'an empty store should offer 1, not %', next_vendor_code();
    END IF;

    PERFORM seed_vendor(first_id, '1', 'Ann', 'First');
    PERFORM seed_vendor(second_id, '002', 'Bo', 'Second');
    PERFORM seed_vendor(third_id, '101A', 'Cy', 'Letters');
    offered := next_vendor_code();
    IF offered IS DISTINCT FROM '3' THEN
        RAISE EXCEPTION 'with 1, 002 and 101A taken the offer should be 3, not %', offered;
    END IF;

    -- In use now.
    BEGIN
        UPDATE vendors SET code = '1' WHERE id = second_id;
        RAISE EXCEPTION 'a code in use was taken by another vendor';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'That code is already used.' THEN
                RAISE;
            END IF;
    END;

    -- The same code typed another way.
    BEGIN
        UPDATE vendors SET code = '01' WHERE id = second_id;
        RAISE EXCEPTION 'a code in use was taken with a leading zero';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'That code is already used.' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM seed_vendor('01900000-0000-7000-8000-00000000c505', '2', 'Ed', 'Zeros');
        RAISE EXCEPTION 'a code in use was taken without its leading zeros';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'That code is already used.' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM seed_vendor('01900000-0000-7000-8000-00000000c506', '101a', 'Fay', 'Case');
        RAISE EXCEPTION 'a code in use was taken in other letter case';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'That code is already used.' THEN
                RAISE;
            END IF;
    END;
    UPDATE vendors SET code = '2' WHERE id = second_id;
    UPDATE vendors SET code = '002' WHERE id = second_id;

    -- Given up by renumbering: kept for the vendor who had it, refused for others.
    UPDATE vendors SET code = '7' WHERE id = first_id;
    BEGIN
        UPDATE vendors SET code = '1' WHERE id = second_id;
        RAISE EXCEPTION 'a code another vendor gave up was used again';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'Code 1 was used before. A code is never used twice; pick another.' THEN
                RAISE;
            END IF;
    END;
    IF next_vendor_code() IS DISTINCT FROM '3' THEN
        RAISE EXCEPTION 'a given-up code was offered again: %', next_vendor_code();
    END IF;
    UPDATE vendors SET code = '1' WHERE id = first_id;

    -- A deleted vendor's code stays kept.
    DELETE FROM vendors WHERE id = third_id;
    BEGIN
        UPDATE vendors SET code = '101A' WHERE id = second_id;
        RAISE EXCEPTION 'a deleted vendor''s code was used again';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'Code 101A was used before. A code is never used twice; pick another.' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        UPDATE vendors SET code = '101a' WHERE id = second_id;
        RAISE EXCEPTION 'a deleted vendor''s code was used again in other letter case';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'Code 101a was used before. A code is never used twice; pick another.' THEN
                RAISE;
            END IF;
    END;

    -- Retired codes.
    PERFORM retire_vendor_code('3', 'used in PC1');
    PERFORM retire_vendor_code('1', 'used in PC1');
    SELECT vendor_id::text || ' ' || reason INTO kept FROM vendor_codes_used WHERE code = '1';
    IF kept IS DISTINCT FROM first_id::text || ' vendor' THEN
        RAISE EXCEPTION 'retiring a code a vendor holds changed its record: %', kept;
    END IF;
    IF next_vendor_code() IS DISTINCT FROM '4' THEN
        RAISE EXCEPTION 'a retired code was offered: %', next_vendor_code();
    END IF;
    BEGIN
        PERFORM seed_vendor('01900000-0000-7000-8000-00000000c504', '3', 'Di', 'Retired');
        RAISE EXCEPTION 'a retired code was given to a new vendor';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'Code 3 was used before. A code is never used twice; pick another.' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM seed_vendor('01900000-0000-7000-8000-00000000c507', '03', 'Gus', 'Retired');
        RAISE EXCEPTION 'a retired code was given to a new vendor with a leading zero';
    EXCEPTION
        WHEN unique_violation THEN
            IF SQLERRM <> 'Code 03 was used before. A code is never used twice; pick another.' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM retire_vendor_code('  ', 'used in PC1');
        RAISE EXCEPTION 'an empty code was retired';
    EXCEPTION
        WHEN check_violation THEN
            NULL;
    END;

    -- Kept for good.
    BEGIN
        UPDATE vendor_codes_used SET code = '99' WHERE code = '3';
        RAISE EXCEPTION 'a kept code was changed';
    EXCEPTION
        WHEN read_only_sql_transaction THEN
            NULL;
    END;
    BEGIN
        DELETE FROM vendor_codes_used WHERE code = '3';
        RAISE EXCEPTION 'a kept code was deleted';
    EXCEPTION
        WHEN read_only_sql_transaction THEN
            NULL;
    END;
    BEGIN
        TRUNCATE vendor_codes_used;
        RAISE EXCEPTION 'the kept codes were truncated';
    EXCEPTION
        WHEN read_only_sql_transaction THEN
            NULL;
    END;
END;
$$;

ROLLBACK;
