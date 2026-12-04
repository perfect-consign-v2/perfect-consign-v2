-- return_item takes one sold item back: it gives back the tax, commission,
-- store deal and the vendor's share (from the open payable first, the rest as
-- a clawback), pays the buyer what they paid for it in one register tender or
-- stored value, keeps the return row, and posts once. A sale void is the exact
-- reverse through void_journal on an open shift, with its sign-off, and only
-- from its receipt. The script rolls back.

BEGIN;

INSERT INTO staff (id, username, display_name, password_hash, role)
VALUES ('01900000-0000-7000-8000-00000000a5fe', 'proofsigner', 'Proof Signer', '$2y$10$proofproofproofproofproofproo', 'cashier');

-- A void, waive, booth correction, payout close or return in another tender
-- stands only with its sign-off in the same transaction; this cashier signs.
CREATE FUNCTION pg_temp.signed(wanted text, entity text) RETURNS void
    LANGUAGE sql
    AS $fn$
    SELECT sign_off(wanted, entity, '01900000-0000-7000-8000-00000000a5fe', 'proofsigner', NULL, NULL);
$fn$;

CREATE FUNCTION pg_temp.sign_drafts() RETURNS void
    LANGUAGE sql
    AS $fn$
    SELECT sign_off('payout.close', run.id::text, '01900000-0000-7000-8000-00000000a5fe', 'proofsigner', NULL, NULL)
    FROM payout_runs AS run
    WHERE run.status = 'draft' AND run.kind = 'batch' AND NOT signed_off('payout.close', run.id::text);
$fn$;

GRANT EXECUTE ON FUNCTION pg_temp.signed(text, text) TO pc2_poster;

UPDATE mall SET tax_bps = 800, commission_bps = 2500, cash_round_minor = 0;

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

CREATE FUNCTION pg_temp.role_total(journal uuid, wanted text, debit boolean) RETURNS bigint
    LANGUAGE sql
    AS $fn$
    SELECT COALESCE(sum(CASE WHEN debit THEN line.debit_minor ELSE line.credit_minor END), 0)
    FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = journal AND role.role = wanted
$fn$;

SELECT seed_vendor('01900000-0000-7000-8000-00000000b201', 'reta', 'Rae', 'Able');
INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES ('01900000-0000-7000-8000-00000000b301', 'RetLamp', '01900000-0000-7000-8000-00000000b201', 'Lamp', 1000, 'BC-RET-LAMP', business_date(), 1),
       ('01900000-0000-7000-8000-00000000b302', 'RetVase', '01900000-0000-7000-8000-00000000b201', 'Vase', 2000, 'BC-RET-VASE', business_date(), 1),
       ('01900000-0000-7000-8000-00000000b303', 'RetBowl', '01900000-0000-7000-8000-00000000b201', 'Bowl', 400, 'BC-RET-BOWL', business_date(), 1);
INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000b022', '01900000-0000-7000-8000-000000000001', business_date() - 5, business_date() + 5, 'open');
INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES ('01900000-0000-7000-8000-00000000b12b', '01900000-0000-7000-8000-000000000d10', 'Rae',
        '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 0);
INSERT INTO tickets (id, session_id) VALUES ('01900000-0000-7000-8000-00000000b401', '01900000-0000-7000-8000-00000000b12b');
INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
VALUES ('01900000-0000-7000-8000-00000000b401', 1, '01900000-0000-7000-8000-00000000b301', 1000),
       ('01900000-0000-7000-8000-00000000b401', 2, '01900000-0000-7000-8000-00000000b302', 2000);
SELECT post_sale('01900000-0000-7000-8000-00000000b401',
                 jsonb_build_array(jsonb_build_object('role', 'card', 'amount', ticket_due('01900000-0000-7000-8000-00000000b401'))),
                 NULL, NULL, NULL, business_date(), '01900000-0000-7000-8000-00000000b12b');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

DO $$
DECLARE
    shift constant uuid := '01900000-0000-7000-8000-00000000b12b';
    vendor constant uuid := '01900000-0000-7000-8000-00000000b201';
    sale uuid := (SELECT id FROM journals WHERE posting_key = 'sale:01900000-0000-7000-8000-00000000b401');
    line record;
    payable_before bigint;
    back uuid;
    clawed uuid;
BEGIN
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, NULL, NULL, %L, %L)', sale, '01900000-0000-7000-8000-00000000b303', 'cash', business_date(), shift), '23514', 'not on the ticket');
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, NULL, NULL, %L, %L)', sale, '01900000-0000-7000-8000-00000000b301', 'vendor_draw', business_date(), shift), '22023', 'credits one tender');
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, NULL, %L, %L, %L)', sale, '01900000-0000-7000-8000-00000000b301', 'checks', ' ', business_date(), shift), '22023', 'needs a check number');
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, %L, NULL, %L, %L)', sale, '01900000-0000-7000-8000-00000000b301', 'store_credit', sale, business_date(), shift), '23514', 'store credit number is not on file');
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, NULL, NULL, %L, NULL)', sale, '01900000-0000-7000-8000-00000000b301', 'cash', business_date()), '23514', 'needs an open register');

    SELECT * INTO line FROM sale_lines WHERE journal_id = sale AND item_id = '01900000-0000-7000-8000-00000000b301';
    payable_before := vendor_open_payable(vendor);
    PERFORM pg_temp.refused(format('SELECT return_item(%L, %L, %L, NULL, NULL, %L, %L)', sale, '01900000-0000-7000-8000-00000000b301', 'cash', business_date(), shift), '23514', 'needs its sign-off');
    PERFORM pg_temp.signed('sale.return_tender', sale::text);
    back := return_item(sale, '01900000-0000-7000-8000-00000000b301', 'cash', NULL, NULL, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF pg_temp.role_total(back, 'cash', false) <> line.price_minor - line.discount_minor - line.store_discount_minor + line.tax_minor
       OR vendor_open_payable(vendor) <> payable_before - (line.price_minor - line.discount_minor - line.commission_minor)
       OR pg_temp.role_total(back, 'commission_revenue', true) <> line.commission_minor
       OR pg_temp.role_total(back, 'sales_tax_payable', true) <> line.tax_minor
       OR NOT EXISTS (SELECT 1 FROM item_returns WHERE journal_id = back AND sale_journal_id = sale)
       OR NOT EXISTS (SELECT 1 FROM register_session_posts WHERE session_id = shift AND journal_id = back) THEN
        RAISE EXCEPTION 'the return did not give back the lamp from the payable';
    END IF;
    IF return_item(sale, '01900000-0000-7000-8000-00000000b301', 'card', NULL, NULL, business_date(), shift) <> back THEN
        RAISE EXCEPTION 'the same item was returned twice';
    END IF;

    PERFORM post_vendor_memo(vendor, 'debit', vendor_open_payable(vendor) - 100, 'Paid out', business_date(), repeat('c', 32));
    SET CONSTRAINTS ALL IMMEDIATE;
    SELECT * INTO line FROM sale_lines WHERE journal_id = sale AND item_id = '01900000-0000-7000-8000-00000000b302';
    clawed := return_item(sale, '01900000-0000-7000-8000-00000000b302', 'checks', NULL, ' 9001 ', business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF pg_temp.role_total(clawed, 'vendor_payable', true) <> 100
       OR pg_temp.role_total(clawed, 'vendor_receivable', true) <> line.price_minor - line.discount_minor - line.commission_minor - 100
       OR (SELECT check_number FROM register_checks WHERE journal_id = clawed) IS DISTINCT FROM '9001' THEN
        RAISE EXCEPTION 'the return past the open payable was not a clawback';
    END IF;
END $$;

-- A sale void is the exact reverse, on an open shift.
INSERT INTO tickets (id, session_id) VALUES ('01900000-0000-7000-8000-00000000b402', '01900000-0000-7000-8000-00000000b12b');
INSERT INTO ticket_lines (ticket_id, line_no, item_id, price_minor)
VALUES ('01900000-0000-7000-8000-00000000b402', 1, '01900000-0000-7000-8000-00000000b303', 400);

DO $$
DECLARE
    shift constant uuid := '01900000-0000-7000-8000-00000000b12b';
    sale uuid;
    voided uuid;
BEGIN
    sale := post_sale('01900000-0000-7000-8000-00000000b402',
                      jsonb_build_array(jsonb_build_object('role', 'card', 'amount', ticket_due('01900000-0000-7000-8000-00000000b402'))),
                      NULL, NULL, NULL, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF books_voidable(sale) OR NOT journal_voidable(sale) THEN
        RAISE EXCEPTION 'a sale is voided at its receipt, never from the money record';
    END IF;
    PERFORM pg_temp.refused(format('SELECT void_journal(%L, %L, %L)', sale, business_date(), shift), '23514', 'sale void needs its sign-off');
    PERFORM pg_temp.signed('sale.void', sale::text);
    PERFORM pg_temp.refused(format('SELECT void_journal(%L, %L, NULL)', sale, business_date()), '23514', 'needs an open register');
    voided := void_journal(sale, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT is_reversal AND reverses_journal_id = sale FROM journals WHERE id = voided) IS NOT TRUE
       OR journal_voidable(sale) THEN
        RAISE EXCEPTION 'the sale void is not the exact reverse';
    END IF;
END $$;

ROLLBACK;
