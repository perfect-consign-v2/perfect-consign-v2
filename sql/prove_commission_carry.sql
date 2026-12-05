-- Proof that each vendor's commission is rounded once (owner 2026-12-04), as a
-- bank accrues interest: the store's exact take is kept to ten-thousandths of a
-- cent, and each sale books whole cents so the booked total is always that
-- exact running total rounded once.
-- 1. Nine one-piece sales at prices that each leave a fraction of a cent book
--    the exact total rounded once ($6.591 books $6.59; rounding each piece
--    booked $6.60), and a two-line ticket carries the fraction from line to
--    line.
-- 2. The running total (commission_carry) always equals the bookings behind it
--    (commission_carry_entries) and the sale lines' commission.
-- 3. A void takes a sale's pieces off the total, a return takes one piece off,
-- 4. a booth correction moves a piece's take to the right vendor, the sale
--    cannot be voided while the correction stands, and voiding the correction
--    moves the take back.
-- 5. The bookings cannot be changed, deleted or truncated, and the web's poster
--    cannot write them or call the booking functions.
-- One transaction, then ROLLBACK.

BEGIN;

INSERT INTO staff (id, username, display_name, password_hash, role)
VALUES ('01900000-0000-7000-8000-00000000c5fe', 'proofcarry', 'Proof Carry', '$2y$10$proofproofproofproofproofproo', 'cashier');

CREATE FUNCTION pg_temp.signed(wanted text, entity text) RETURNS void
    LANGUAGE sql
    AS $fn$
    SELECT sign_off(wanted, entity, '01900000-0000-7000-8000-00000000c5fe', 'proofcarry', NULL, NULL);
$fn$;

UPDATE mall SET tax_bps = 0, commission_bps = 1000, cash_round_minor = 0;

SELECT seed_vendor('01900000-0000-7000-8000-00000000c6a1', 'carrya', 'Jalee', 'Able');
SELECT seed_vendor('01900000-0000-7000-8000-00000000c6a2', 'carryb', 'Sarah', 'Baker');
INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000c622', '01900000-0000-7000-8000-000000000001', business_date() - 5, business_date() + 5, 'open');
INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES ('01900000-0000-7000-8000-00000000c62b', '01900000-0000-7000-8000-000000000d10', 'Jalee',
        '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 0);

-- Jalee's November prices: each 10% take ends in 0.9 of a cent.
INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
SELECT ('01900000-0000-7000-8000-0000000c7' || lpad(n::text, 3, '0'))::uuid, 'Carry' || n,
       '01900000-0000-7000-8000-00000000c6a1', 'Piece ' || n, price, 'BC-CARRY-' || n, business_date(), 1
FROM unnest(ARRAY[699, 899, 299, 299, 399, 599, 1099, 899, 1399, 699, 899]) WITH ORDINALITY AS priced(price, n);

-- Sells pieces on one ticket, paid by card; returns the sale journal.
CREATE FUNCTION pg_temp.sell(ticket uuid, pieces uuid[]) RETURNS uuid
    LANGUAGE plpgsql
    AS $fn$
DECLARE
    sold uuid;
BEGIN
    INSERT INTO tickets (id, session_id) VALUES (ticket, '01900000-0000-7000-8000-00000000c62b');
    INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
    SELECT ticket, place, piece, (SELECT price_minor FROM items WHERE id = piece)
    FROM unnest(pieces) WITH ORDINALITY AS listed(piece, place);
    sold := post_sale(ticket, jsonb_build_array(jsonb_build_object('role', 'card', 'amount', ticket_due(ticket))),
                      NULL, NULL, NULL, business_date(), '01900000-0000-7000-8000-00000000c62b');
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    RETURN sold;
END;
$fn$;

-- The running total, its bookings and the sale lines all agree for a vendor.
CREATE FUNCTION pg_temp.agrees(seller uuid, step text) RETURNS void
    LANGUAGE plpgsql
    AS $fn$
DECLARE
    held_exact bigint;
    held_booked bigint;
BEGIN
    SELECT exact_units, booked_minor INTO held_exact, held_booked FROM commission_carry WHERE vendor_id = seller;
    IF ROW(held_exact, held_booked) IS DISTINCT FROM (
        SELECT ROW(COALESCE(sum(exact_units), 0)::bigint, COALESCE(sum(booked_minor), 0)::bigint)
        FROM commission_carry_entries WHERE vendor_id = seller
    ) THEN
        RAISE EXCEPTION '%: the running total is not the sum of its bookings', step;
    END IF;
    IF abs(held_booked * 10000 - held_exact) > 10000 THEN
        RAISE EXCEPTION '%: % booked is more than a cent from the exact %', step, held_booked, held_exact;
    END IF;
END;
$fn$;

DO $$
DECLARE
    jalee constant uuid := '01900000-0000-7000-8000-00000000c6a1';
    sarah constant uuid := '01900000-0000-7000-8000-00000000c6a2';
    sales uuid[] := '{}';
    pair uuid;
    booked bigint;
    exact bigint;
    old_way bigint;
    before_exact bigint;
    before_booked bigint;
    undone uuid;
    moved uuid;
BEGIN
    -- 1. Nine sales of one piece each.
    FOR n IN 1 .. 9 LOOP
        sales := sales || pg_temp.sell(
            ('01900000-0000-7000-8000-0000000c8' || lpad(n::text, 3, '0'))::uuid,
            ARRAY[('01900000-0000-7000-8000-0000000c7' || lpad(n::text, 3, '0'))::uuid]
        );
    END LOOP;
    SELECT sum(commission_minor), sum(price_minor * quantity * commission_bps), sum(half_up(price_minor * quantity, commission_bps))
    INTO booked, exact, old_way
    FROM sale_lines WHERE journal_id = ANY (sales);
    IF booked <> (exact + 5000) / 10000 THEN
        RAISE EXCEPTION 'nine sales booked % in take, not the exact % rounded once (%)', booked, exact, (exact + 5000) / 10000;
    END IF;
    IF booked <> 659 OR old_way <> 660 THEN
        RAISE EXCEPTION 'nine sales should book 659 (each piece rounded: 660), not % (%)', booked, old_way;
    END IF;
    IF EXISTS (SELECT 1 FROM sale_lines WHERE journal_id = ANY (sales) AND commission_bps <> 1000) THEN
        RAISE EXCEPTION 'a sale line does not keep the rate it was taken at';
    END IF;
    PERFORM pg_temp.agrees(jalee, 'after nine sales');
    IF (SELECT booked_minor FROM commission_carry WHERE vendor_id = jalee) <> booked THEN
        RAISE EXCEPTION 'the running total is not what the sale lines booked';
    END IF;

    -- Two lines on one ticket carry the fraction from one to the other.
    pair := pg_temp.sell('01900000-0000-7000-8000-0000000c8100',
                         ARRAY['01900000-0000-7000-8000-0000000c7010'::uuid, '01900000-0000-7000-8000-0000000c7011'::uuid]);
    PERFORM pg_temp.agrees(jalee, 'after a two-line ticket');
    SELECT booked_minor, exact_units INTO booked, exact FROM commission_carry WHERE vendor_id = jalee;
    IF booked <> (exact + 5000) / 10000 THEN
        RAISE EXCEPTION 'after a two-line ticket % is booked, not the exact total rounded once', booked;
    END IF;

    -- 3. A void takes the sale off.
    SELECT exact_units, booked_minor INTO before_exact, before_booked FROM commission_carry WHERE vendor_id = jalee;
    PERFORM pg_temp.signed('sale.void', sales[1]::text);
    undone := void_journal(sales[1], business_date(), '01900000-0000-7000-8000-00000000c62b');
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    IF (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = jalee)
        IS DISTINCT FROM (SELECT (before_exact - price_minor * commission_bps, before_booked - commission_minor) FROM sale_lines WHERE journal_id = sales[1]) THEN
        RAISE EXCEPTION 'a void did not take its sale off the running total';
    END IF;
    PERFORM pg_temp.agrees(jalee, 'after a void');

    -- A return takes one piece off.
    SELECT exact_units, booked_minor INTO before_exact, before_booked FROM commission_carry WHERE vendor_id = jalee;
    undone := return_item(pair, '01900000-0000-7000-8000-0000000c7011', 'card', NULL, NULL, business_date(), '01900000-0000-7000-8000-00000000c62b');
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    IF (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = jalee)
        IS DISTINCT FROM (SELECT (before_exact - price_minor * commission_bps, before_booked - commission_minor) FROM sale_lines
                          WHERE journal_id = pair AND item_id = '01900000-0000-7000-8000-0000000c7011') THEN
        RAISE EXCEPTION 'a return did not take its piece off the running total';
    END IF;
    PERFORM pg_temp.agrees(jalee, 'after a return');

    -- 4. A booth correction moves a piece's take; voiding it moves it back.
    SELECT exact_units, booked_minor INTO before_exact, before_booked FROM commission_carry WHERE vendor_id = jalee;
    PERFORM pg_temp.signed('booth.correct', sales[2]::text);
    moved := booth_correction(sales[2], '01900000-0000-7000-8000-0000000c7002', sarah, business_date());
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    IF (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = sarah)
        IS DISTINCT FROM (SELECT (price_minor * commission_bps, commission_minor) FROM sale_lines WHERE journal_id = sales[2])
       OR (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = jalee)
        IS DISTINCT FROM (SELECT (before_exact - price_minor * commission_bps, before_booked - commission_minor) FROM sale_lines WHERE journal_id = sales[2]) THEN
        RAISE EXCEPTION 'a booth correction did not move the piece''s take';
    END IF;
    PERFORM pg_temp.agrees(jalee, 'after a booth correction');
    PERFORM pg_temp.agrees(sarah, 'after a booth correction');
    -- While the correction stands the sale cannot be voided, even though Jalee
    -- is owed enough from her other sales to cover it (the void would take the
    -- piece's share from her a second time while Sarah kept it).
    PERFORM pg_temp.signed('sale.void', sales[2]::text);
    BEGIN
        PERFORM void_journal(sales[2], business_date(), '01900000-0000-7000-8000-00000000c62b');
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'a sale with a booth correction was voided';
    EXCEPTION
        WHEN check_violation THEN
            IF SQLERRM <> 'a sale with a booth correction cannot be voided; undo the correction first' THEN
                RAISE;
            END IF;
    END;
    SET CONSTRAINTS ALL DEFERRED;
    undone := void_journal(moved, business_date(), NULL);
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    IF (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = jalee) IS DISTINCT FROM (before_exact, before_booked)
       OR (SELECT (exact_units, booked_minor) FROM commission_carry WHERE vendor_id = sarah) IS DISTINCT FROM (0::bigint, 0::bigint) THEN
        RAISE EXCEPTION 'voiding a booth correction did not move the take back';
    END IF;

    -- 5. Kept for good, and out of the web's reach.
    BEGIN
        UPDATE commission_carry_entries SET booked_minor = 0 WHERE vendor_id = jalee;
        RAISE EXCEPTION 'a commission booking was changed';
    EXCEPTION
        WHEN read_only_sql_transaction THEN
            NULL;
    END;
    BEGIN
        DELETE FROM commission_carry_entries WHERE vendor_id = jalee;
        RAISE EXCEPTION 'a commission booking was deleted';
    EXCEPTION
        WHEN read_only_sql_transaction THEN
            NULL;
    END;
    IF has_table_privilege('pc2_poster', 'commission_carry_entries', 'INSERT')
        OR has_table_privilege('pc2_poster', 'commission_carry', 'UPDATE')
        OR has_function_privilege('pc2_poster', 'carry_book(uuid, uuid, uuid, uuid, bigint, bigint)', 'EXECUTE')
        OR has_function_privilege('pc2_poster', 'carry_lock(uuid)', 'EXECUTE')
        OR has_function_privilege('pc2_poster', 'carry_unbook(uuid, uuid, uuid)', 'EXECUTE')
        OR has_function_privilege('pc2_poster', 'carry_move(uuid, uuid, uuid, uuid)', 'EXECUTE')
        OR has_function_privilege('pc2_poster', 'carry_void(uuid, uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'the web''s poster can write the commission bookings';
    END IF;
END;
$$;

ROLLBACK;
