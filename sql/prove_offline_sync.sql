-- A minted snap posts ticket price and matching tax. Commission comes from the rule engine.
-- Duplicate, closed period, quantity, a missing item, and a closed drawer are refused one at a time.
-- The second register does not post the last unit. journal_no stays empty until the post commits.
-- Poster cannot INSERT a free-form snap.

BEGIN;

SELECT stall_seed_vendor('01900000-0000-7000-8000-000000000101', 'ada', 'Ada', 'Lane', 2000);

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity, commission_bps)
VALUES (
    '01900000-0000-7000-8000-0000000005a1',
    'Coat',
    '01900000-0000-7000-8000-000000000101',
    'Wool coat',
    10000,
    'BC-COAT',
    DATE '2096-03-01',
    1,
    2000
);

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES
    ('01900000-0000-7000-8000-000000000021', '01900000-0000-7000-8000-000000000001', '2096-01-01', '2096-12-31', 'open'),
    ('01900000-0000-7000-8000-000000000022', '01900000-0000-7000-8000-000000000001', '2095-01-01', '2095-12-31', 'closed');

INSERT INTO registers (id, name) VALUES ('01900000-0000-7000-8000-000000000d92', 'Snap proof');

INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES (
    '01900000-0000-7000-8000-000000000d23',
    '01900000-0000-7000-8000-000000000d92',
    'Bea',
    '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb,
    0
);

UPDATE register_sessions
SET closing_counts = '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb,
    counted_cash_minor = 0,
    counted_card_minor = 0,
    counted_checks_minor = 0,
    closed_at = clock_timestamp()
WHERE id = '01900000-0000-7000-8000-000000000d23';

INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES (
    '01900000-0000-7000-8000-000000000d22',
    '01900000-0000-7000-8000-000000000d92',
    'Ada',
    '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb,
    0
);

UPDATE mall SET tax_bps = 0;

INSERT INTO tickets (id, session_id)
VALUES ('01900000-0000-7000-8000-00000000c101', '01900000-0000-7000-8000-000000000d22');

INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor, quantity)
VALUES ('01900000-0000-7000-8000-00000000c101', 1, '01900000-0000-7000-8000-0000000005a1', 10000, 1);

DO $$
DECLARE
    minted text;
    posted bigint;
    again bigint;
BEGIN
    SELECT public.stall_mint_register_snaps(
        '01900000-0000-7000-8000-000000000d22',
        '01900000-0000-7000-8000-00000000c101'
    ) INTO minted;
    IF minted IS NULL OR minted !~ '^[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'mint did not return a posting key';
    END IF;
    UPDATE register_snaps SET business_date = DATE '2096-03-30' WHERE posting_key = minted;
    IF (SELECT journal_no FROM register_snaps WHERE posting_key = minted) IS NOT NULL THEN
        RAISE EXCEPTION 'a waiting snap printed a receipt number';
    END IF;
    IF (SELECT price_minor FROM register_snaps WHERE posting_key = minted) IS DISTINCT FROM 10000 THEN
        RAISE EXCEPTION 'mint did not freeze the ticket price';
    END IF;
    IF (SELECT tax_minor FROM register_snaps WHERE posting_key = minted) IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'mint did not freeze tax';
    END IF;
    posted := public.stall_sync_snap(minted);
    IF posted IS NULL OR (SELECT journal_no FROM register_snaps WHERE posting_key = minted) IS DISTINCT FROM posted THEN
        RAISE EXCEPTION 'the snap did not keep its receipt number';
    END IF;
    IF (SELECT commission_minor FROM sale_lines WHERE journal_id = (SELECT journal_id FROM register_snaps WHERE posting_key = minted)) IS DISTINCT FROM 2000 THEN
        RAISE EXCEPTION 'the snap did not use the rule-engine commission';
    END IF;
    IF (SELECT tax_variance_minor FROM register_snaps WHERE posting_key = minted) IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'the snap kept a tax variance';
    END IF;
    IF (SELECT posting_date FROM journals WHERE posting_key = minted) IS DISTINCT FROM (SELECT business_date FROM register_snaps WHERE posting_key = minted) THEN
        RAISE EXCEPTION 'the snap did not post on its business date';
    END IF;
    again := public.stall_sync_snap(minted);
    IF again IS DISTINCT FROM posted OR (SELECT count(*) FROM journals WHERE posting_key = minted) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'a retry created a second journal';
    END IF;
END $$;

-- Each snap below stands on a real open ticket holding its line, as a minted
-- snap does, so the ticket checks pass and the named rule is the one that
-- refuses. The store piece is on a ticket but is not a consigned sale line.
INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity, commission_bps, placement)
VALUES
    ('01900000-0000-7000-8000-0000000005a2', 'Scarf', '01900000-0000-7000-8000-000000000101', 'Silk scarf', 10000, 'BC-SCARF', DATE '2096-03-01', 1, 2000, 'consigned'),
    ('01900000-0000-7000-8000-0000000005a3', 'Lamp', '01900000-0000-7000-8000-000000000101', 'Brass lamp', 10000, 'BC-LAMP', DATE '2096-03-01', 1, 2000, 'consigned'),
    ('01900000-0000-7000-8000-0000000005a4', 'Vase', '01900000-0000-7000-8000-000000000101', 'Glass vase', 10000, 'BC-VASE', DATE '2096-03-01', 1, 2000, 'consigned');

UPDATE mall SET store_stock_enabled = true;

INSERT INTO items (id, code, description, price_minor, barcode, intake_on, quantity, placement, cost_minor)
VALUES ('01900000-0000-7000-8000-0000000005a9', 'Stock', 'Store stock', 10000, 'BC-STOCK', DATE '2096-03-01', 1, 'store', 4000);

INSERT INTO registers (id, name)
VALUES
    ('01900000-0000-7000-8000-000000000d93', 'Snap lamp'),
    ('01900000-0000-7000-8000-000000000d94', 'Snap vase');

INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES
    ('01900000-0000-7000-8000-000000000d24', '01900000-0000-7000-8000-000000000d93', 'Cy', '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb, 0),
    ('01900000-0000-7000-8000-000000000d25', '01900000-0000-7000-8000-000000000d94', 'Di', '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb, 0);

INSERT INTO tickets (id, session_id)
VALUES
    ('01900000-0000-7000-8000-00000000c102', '01900000-0000-7000-8000-000000000d22'),
    ('01900000-0000-7000-8000-00000000c103', '01900000-0000-7000-8000-000000000d24'),
    ('01900000-0000-7000-8000-00000000c104', '01900000-0000-7000-8000-000000000d25');

INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor, quantity)
VALUES
    ('01900000-0000-7000-8000-00000000c102', 1, '01900000-0000-7000-8000-0000000005a2', 10000, 1),
    ('01900000-0000-7000-8000-00000000c102', 2, '01900000-0000-7000-8000-0000000005a9', 10000, 1),
    ('01900000-0000-7000-8000-00000000c103', 1, '01900000-0000-7000-8000-0000000005a3', 10000, 1),
    ('01900000-0000-7000-8000-00000000c104', 1, '01900000-0000-7000-8000-0000000005a4', 10000, 1);

INSERT INTO ticket_tenders (ticket_id, role, amount_minor)
VALUES ('01900000-0000-7000-8000-00000000c104', 'card', 5000);

-- a102 replays the coat after its ticket was posted and cleared. a106 asks for
-- more scarves than are on hand. a107 names no ticket. a109 is on a ticket that
-- already holds a card tender. a110 waits on the lamp ticket until it is parked.
INSERT INTO register_snaps (
    posting_key, session_id, business_date, item_id, price_minor, tax_minor, commission_minor, commission_bps, tax_bps, quantity,
    ticket_id, line_no
) VALUES
    ('01900000-0000-7000-8000-00000000a102', '01900000-0000-7000-8000-000000000d22', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a1', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c101', 1),
    ('01900000-0000-7000-8000-00000000a103', '01900000-0000-7000-8000-000000000d22', DATE '2095-03-30', '01900000-0000-7000-8000-0000000005a2', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c102', 1),
    ('01900000-0000-7000-8000-00000000a104', '01900000-0000-7000-8000-000000000d22', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a9', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c102', 2),
    ('01900000-0000-7000-8000-00000000a105', '01900000-0000-7000-8000-000000000d23', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a1', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c101', 1),
    ('01900000-0000-7000-8000-00000000a106', '01900000-0000-7000-8000-000000000d22', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a2', 10000, 0, 0, 0, 0, 2, '01900000-0000-7000-8000-00000000c102', 1),
    ('01900000-0000-7000-8000-00000000a107', '01900000-0000-7000-8000-000000000d22', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a2', 10000, 0, 0, 0, 0, 1, NULL, NULL),
    ('01900000-0000-7000-8000-00000000a109', '01900000-0000-7000-8000-000000000d25', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a4', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c104', 1),
    ('01900000-0000-7000-8000-00000000a110', '01900000-0000-7000-8000-000000000d24', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a3', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c103', 1);

-- Parking the lamp ticket retires its waiting snap. A snap that still arrives
-- for it afterward is refused, never posted as cash.
UPDATE tickets SET status = 'parked', park_label = 'Hold' WHERE id = '01900000-0000-7000-8000-00000000c103';

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a110') THEN
        RAISE EXCEPTION 'a waiting snap outlived its parked ticket';
    END IF;
END $$;

INSERT INTO register_snaps (
    posting_key, session_id, business_date, item_id, price_minor, tax_minor, commission_minor, commission_bps, tax_bps, quantity,
    ticket_id, line_no
) VALUES
    ('01900000-0000-7000-8000-00000000a108', '01900000-0000-7000-8000-000000000d24', DATE '2096-03-30', '01900000-0000-7000-8000-0000000005a3', 10000, 0, 0, 0, 0, 1, '01900000-0000-7000-8000-00000000c103', 1);

DO $$
BEGIN
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a102') IS NOT NULL THEN
        RAISE EXCEPTION 'the last unit posted twice';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a102') IS DISTINCT FROM 'the ticket was paid or changed at the till' THEN
        RAISE EXCEPTION 'the second snap was not refused';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a106') IS NOT NULL THEN
        RAISE EXCEPTION 'a snap above the on-hand quantity posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a106') IS DISTINCT FROM 'there are not enough on hand' THEN
        RAISE EXCEPTION 'the short quantity was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a107') IS NOT NULL THEN
        RAISE EXCEPTION 'a snap without a ticket posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a107') IS DISTINCT FROM 'a snap needs its ticket' THEN
        RAISE EXCEPTION 'the missing ticket was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a108') IS NOT NULL THEN
        RAISE EXCEPTION 'a snap on a parked ticket posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a108') IS DISTINCT FROM 'the ticket was paid or changed at the till' THEN
        RAISE EXCEPTION 'the parked ticket was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a109') IS NOT NULL THEN
        RAISE EXCEPTION 'a snap on a ticket with a card tender posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a109') IS DISTINCT FROM 'a ticket with another tender is paid at the till' THEN
        RAISE EXCEPTION 'the held tender was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a103') IS NOT NULL THEN
        RAISE EXCEPTION 'a closed period posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a103') IS DISTINCT FROM 'a closed period refuses a new journal' THEN
        RAISE EXCEPTION 'the closed period was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a104') IS NOT NULL THEN
        RAISE EXCEPTION 'a missing item posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a104') IS DISTINCT FROM 'a sale line needs an item' THEN
        RAISE EXCEPTION 'the missing item was not named';
    END IF;
    IF public.stall_sync_snap('01900000-0000-7000-8000-00000000a105') IS NOT NULL THEN
        RAISE EXCEPTION 'a closed drawer posted';
    END IF;
    IF (SELECT refusal FROM register_snaps WHERE posting_key = '01900000-0000-7000-8000-00000000a105') IS DISTINCT FROM 'a register session is required' THEN
        RAISE EXCEPTION 'the closed drawer was not named';
    END IF;
END $$;

DO $$
BEGIN
    SET LOCAL ROLE stall_poster;
    BEGIN
        INSERT INTO register_snaps (
            posting_key, session_id, business_date, item_id, price_minor, tax_minor, commission_minor, quantity
        ) VALUES (
            '01900000-0000-7000-8000-00000000a199',
            '01900000-0000-7000-8000-000000000d22',
            DATE '2096-03-30',
            '01900000-0000-7000-8000-0000000005a1',
            1,
            0,
            0,
            1
        );
        RAISE EXCEPTION 'poster inserted a free-form snap';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
    RESET ROLE;
END $$;

ROLLBACK;
