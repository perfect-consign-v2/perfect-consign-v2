-- post_settlement and post_disbursement pay a vendor from a settled payout
-- run: the settlement takes the run's settled amount off the payable and onto
-- the open booth rent, the disbursement pays the stored check amount from the
-- bank, safe or drawer, and each links itself to the run and its line. Both
-- post once; a draft run, a changed payable and a drawer pay without an open
-- shift are refused. A paid check run numbers its checks once; a draft run
-- takes links to its own rent charges and clawbacks. A single payout, like the
-- monthly close, leaves draft only with its sign-off in the same transaction.
-- The script rolls back.

BEGIN;

INSERT INTO staff (id, username, display_name, password_hash, role)
VALUES ('01900000-0000-7000-8000-00000000a5fe', 'proofsigner', 'Proof Signer', '$2y$10$proofproofproofproofproofproo', 'cashier');

CREATE FUNCTION pg_temp.signed(wanted text, entity text) RETURNS void
    LANGUAGE sql
    AS $fn$
    SELECT sign_off(wanted, entity, '01900000-0000-7000-8000-00000000a5fe', 'proofsigner', NULL, NULL);
$fn$;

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

CREATE FUNCTION pg_temp.payable(vendor uuid) RETURNS bigint
    LANGUAGE sql
    AS $fn$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)
    FROM journal_lines AS line
    JOIN chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
    WHERE line.subledger_ref = vendor::text
$fn$;

UPDATE mall SET rent_prepaid_from_prior_sales = true;

SELECT seed_vendor('01900000-0000-7000-8000-00000000e201', 'paid', 'Pat', 'Paid');
INSERT INTO booths (id, code, name) VALUES ('01900000-0000-7000-8000-00000000e301', 'P1', 'Pay booth');
INSERT INTO booth_assignments (id, booth_id, vendor_id, starts_on)
VALUES ('01900000-0000-7000-8000-00000000ec01', '01900000-0000-7000-8000-00000000e301',
        '01900000-0000-7000-8000-00000000e201', date_trunc('month', business_date())::date);
INSERT INTO assignment_rent (assignment_id, amount_minor) VALUES ('01900000-0000-7000-8000-00000000ec01', 1000)
ON CONFLICT (assignment_id) DO UPDATE SET amount_minor = 1000;

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES ('01900000-0000-7000-8000-00000000e022', '01900000-0000-7000-8000-000000000001',
        date_trunc('month', business_date())::date - 40, business_date() + 40, 'open');

-- The month's rent (1000 owed on the booth) and 3000 owed to the vendor.
INSERT INTO journals (id, book_id, posting_key, posting_date, occurred_at, period_id, currency,
                      source_type, source_reference, description, debit_total_minor, credit_total_minor)
VALUES ('01900000-0000-7000-8000-00000000e811', '01900000-0000-7000-8000-000000000001', 'rent-charge:01900000-0000-7000-8000-00000000ec01:' || to_char(business_date(), 'YYYY-MM'), business_date(), clock_timestamp(),
        '01900000-0000-7000-8000-00000000e022', 'USD', 'rent_charge', '01900000-0000-7000-8000-00000000ec01:' || to_char(business_date(), 'YYYY-MM'), 'Rent', 1000, 1000);
INSERT INTO journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref)
VALUES ('01900000-0000-7000-8000-00000000e811', '01900000-0000-7000-8000-000000000001', 1,
        (SELECT account_id FROM chart_roles WHERE role = 'booth_rent_receivable'), 1000, 0, 'assignment', '01900000-0000-7000-8000-00000000ec01'),
       ('01900000-0000-7000-8000-00000000e811', '01900000-0000-7000-8000-000000000001', 2,
        '01900000-0000-7000-8000-000000000017', 0, 1000, NULL, NULL);
SELECT post_vendor_memo('01900000-0000-7000-8000-00000000e201', 'credit', 3000, 'Sales owed', business_date(), repeat('a', 32));
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

INSERT INTO payout_runs (id, book_id, kind, cadence, sales_from, sales_to, rent_month, tender, status, posting_date)
VALUES ('01900000-0000-7000-8000-00000000e901', '01900000-0000-7000-8000-000000000001', 'single', 'ad_hoc',
        date_trunc('month', business_date())::date, business_date(), date_trunc('month', business_date())::date,
        'check', 'draft', business_date());
UPDATE payout_runs SET reviewed_checksum = pack_checksum(id), reviewed_at = clock_timestamp()
WHERE id = '01900000-0000-7000-8000-00000000e901';
INSERT INTO payout_run_lines (
    run_id, vendor_id, mode, sales_minor, commission_minor, tax_minor, discount_minor,
    return_minor, void_minor, draw_minor, check_paid_minor, settlement_applied_minor,
    rent_minor, rent_charged_minor, rent_brought_forward_minor, rent_paid_since_minor,
    adjustment_minor, brought_forward_minor, carried_payable_minor, carried_rent_minor,
    settled_minor, check_minor, owes_minor, net_minor
)
SELECT run_id, vendor_id, mode, sales_minor, commission_minor, tax_minor, discount_minor,
       return_minor, void_minor, draw_minor, check_paid_minor, settlement_applied_minor,
       rent_minor, rent_charged_minor, rent_brought_forward_minor, rent_paid_since_minor,
       adjustment_minor, brought_forward_minor, carried_payable_minor, carried_rent_minor,
       settled_minor, check_minor, owes_minor, net_minor
FROM payout_pack
WHERE run_id = '01900000-0000-7000-8000-00000000e901' AND vendor_id = '01900000-0000-7000-8000-00000000e201';

DO $$
DECLARE
    run constant uuid := '01900000-0000-7000-8000-00000000e901';
    vendor constant uuid := '01900000-0000-7000-8000-00000000e201';
    settled uuid;
    paid uuid;
BEGIN
    IF (SELECT settled_minor = 1000 AND check_minor = 2000 FROM payout_run_lines WHERE run_id = run AND vendor_id = vendor) IS NOT TRUE THEN
        RAISE EXCEPTION 'the pack is not 1000 of rent and a 2000 check';
    END IF;
    IF post_settlement(run, '01900000-0000-7000-8000-00000000e202', business_date()) IS NOT NULL THEN
        RAISE EXCEPTION 'a vendor not on the run was settled';
    END IF;

    BEGIN
        SET CONSTRAINTS ALL DEFERRED;
        INSERT INTO journals (id, book_id, posting_key, posting_date, occurred_at, period_id, currency,
                              source_type, source_reference, description, debit_total_minor, credit_total_minor)
        VALUES ('01900000-0000-7000-8000-00000000e813', '01900000-0000-7000-8000-000000000001', 'proof-part-rent', business_date(),
                clock_timestamp(), '01900000-0000-7000-8000-00000000e022', 'USD', 'rent_payment', 'proof-part-rent', 'Part rent', 400, 400);
        INSERT INTO journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref)
        VALUES ('01900000-0000-7000-8000-00000000e813', '01900000-0000-7000-8000-000000000001', 1,
                (SELECT account_id FROM chart_roles WHERE role = 'vendor_payable'), 400, 0, 'vendor', vendor::text),
               ('01900000-0000-7000-8000-00000000e813', '01900000-0000-7000-8000-000000000001', 2,
                (SELECT account_id FROM chart_roles WHERE role = 'booth_rent_receivable'), 0, 400, 'assignment', '01900000-0000-7000-8000-00000000ec01');
        PERFORM pg_temp.refused(format('SELECT post_settlement(%L, %L, %L)', run, vendor, business_date()), '23514', 'does not match the open booth rent');
        RAISE EXCEPTION USING ERRCODE = 'P0099', MESSAGE = 'undo';
    EXCEPTION
        WHEN SQLSTATE 'P0099' THEN
            NULL;
    END;
    settled := post_settlement(run, vendor, business_date());
    SET CONSTRAINTS ALL IMMEDIATE;
    IF pg_temp.payable(vendor) <> 2000 THEN
        RAISE EXCEPTION 'the settlement did not take the rent off the payable';
    END IF;
    IF EXISTS (SELECT 1 FROM journal_lines WHERE subledger_ref = '01900000-0000-7000-8000-00000000ec01'
               GROUP BY subledger_ref HAVING sum(debit_minor - credit_minor) <> 0) THEN
        RAISE EXCEPTION 'the booth rent is still open after the settlement';
    END IF;
    IF post_settlement(run, vendor, business_date()) <> settled THEN
        RAISE EXCEPTION 'the same vendor settled twice';
    END IF;
    IF (SELECT settlement_journal_id FROM payout_run_lines WHERE run_id = run AND vendor_id = vendor) IS DISTINCT FROM settled
       OR NOT EXISTS (SELECT 1 FROM payout_run_journals WHERE run_id = run AND journal_id = settled AND role = 'settlement') THEN
        RAISE EXCEPTION 'the settlement is not linked to the run';
    END IF;

    PERFORM pg_temp.refused(format('SELECT post_disbursement(%L, %L, %L, NULL)', run, vendor, business_date()), '23514', 'only while the run is settled');
    PERFORM pg_temp.refused(
        format('UPDATE payout_runs SET status = %L, settled_at = clock_timestamp() WHERE id = %L', 'settled', run),
        '23514', 'closing a payout run needs its sign-off'
    );
    PERFORM pg_temp.signed('payout.close', run::text);
    UPDATE payout_runs SET status = 'settled', settled_at = clock_timestamp() WHERE id = run;

    BEGIN
        SET CONSTRAINTS ALL DEFERRED;
        PERFORM post_vendor_memo(vendor, 'credit', 5, 'Late sale', business_date(), repeat('b', 32));
        PERFORM pg_temp.refused(format('SELECT post_disbursement(%L, %L, %L, NULL)', run, vendor, business_date()), '23514', 'changed after review');
        RAISE EXCEPTION USING ERRCODE = 'P0099', MESSAGE = 'undo';
    EXCEPTION
        WHEN SQLSTATE 'P0099' THEN
            NULL;
    END;

    paid := post_disbursement(run, vendor, business_date(), NULL);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF pg_temp.payable(vendor) <> 0 THEN
        RAISE EXCEPTION 'the check did not clear the payable';
    END IF;
    IF (SELECT source_type FROM journals WHERE id = paid) <> 'check_disbursement'
       OR NOT EXISTS (SELECT 1 FROM journal_lines AS line JOIN chart_roles AS role ON role.account_id = line.account_id
                      WHERE line.journal_id = paid AND role.role = 'bank' AND line.credit_minor = 2000) THEN
        RAISE EXCEPTION 'the check was not paid from the bank';
    END IF;
    IF post_disbursement(run, vendor, business_date(), NULL) <> paid THEN
        RAISE EXCEPTION 'the same check was paid twice';
    END IF;
    IF (SELECT disbursement_journal_id FROM payout_run_lines WHERE run_id = run AND vendor_id = vendor) IS DISTINCT FROM paid
       OR NOT EXISTS (SELECT 1 FROM payout_run_journals WHERE run_id = run AND journal_id = paid AND role = 'disbursement') THEN
        RAISE EXCEPTION 'the check is not linked to the run';
    END IF;

    PERFORM pg_temp.refused(format('SELECT number_run_checks(%L, 1001)', run), '23514', 'not ready to print');
    UPDATE payout_runs SET status = 'paid', paid_at = clock_timestamp() WHERE id = run;
    PERFORM pg_temp.refused(format('SELECT number_run_checks(%L, 0)', run), '22023', 'first check');
    IF number_run_checks(run, 1001) <> 1 THEN
        RAISE EXCEPTION 'the paid check run did not number one check';
    END IF;
    IF (SELECT check_number FROM payout_run_lines WHERE run_id = run AND vendor_id = vendor) IS DISTINCT FROM '1001'
       OR (SELECT check_number FROM register_checks WHERE journal_id = paid) IS DISTINCT FROM '1001' THEN
        RAISE EXCEPTION 'the paid check was not numbered with its journal';
    END IF;
    IF number_run_checks(run, 2001) <> 0 THEN
        RAISE EXCEPTION 'a numbered check was numbered again';
    END IF;
    PERFORM pg_temp.refused(format('SELECT payout_run_link(%L, %L, %L)', run, paid, 'rent_charge'), '23514', 'only while it is a draft');
END $$;

-- A drawer payout with no rent: nothing to settle, and the cash leaves an open shift.
SELECT seed_vendor('01900000-0000-7000-8000-00000000e202', 'cash', 'Cy', 'Cash');
SELECT post_vendor_memo('01900000-0000-7000-8000-00000000e202', 'credit', 500, 'Sales owed', business_date(), repeat('c', 32));
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO payout_runs (id, book_id, kind, cadence, sales_from, sales_to, rent_month, tender, status, posting_date)
VALUES ('01900000-0000-7000-8000-00000000e902', '01900000-0000-7000-8000-000000000001', 'single', 'ad_hoc',
        date_trunc('month', business_date())::date, business_date(), date_trunc('month', business_date())::date,
        'drawer_cash', 'draft', business_date());
UPDATE payout_runs SET reviewed_checksum = pack_checksum(id), reviewed_at = clock_timestamp()
WHERE id = '01900000-0000-7000-8000-00000000e902';
INSERT INTO payout_run_lines (
    run_id, vendor_id, mode, sales_minor, commission_minor, tax_minor, discount_minor,
    return_minor, void_minor, draw_minor, check_paid_minor, settlement_applied_minor,
    rent_minor, rent_charged_minor, rent_brought_forward_minor, rent_paid_since_minor,
    adjustment_minor, brought_forward_minor, carried_payable_minor, carried_rent_minor,
    settled_minor, check_minor, owes_minor, net_minor
)
SELECT run_id, vendor_id, mode, sales_minor, commission_minor, tax_minor, discount_minor,
       return_minor, void_minor, draw_minor, check_paid_minor, settlement_applied_minor,
       rent_minor, rent_charged_minor, rent_brought_forward_minor, rent_paid_since_minor,
       adjustment_minor, brought_forward_minor, carried_payable_minor, carried_rent_minor,
       settled_minor, check_minor, owes_minor, net_minor
FROM payout_pack
WHERE run_id = '01900000-0000-7000-8000-00000000e902' AND vendor_id = '01900000-0000-7000-8000-00000000e202';
DO $$
DECLARE
    charge uuid := (SELECT id FROM journals WHERE source_type = 'rent_charge' ORDER BY journal_no DESC LIMIT 1);
    memo uuid := (SELECT id FROM journals WHERE source_type = 'vendor_memo' ORDER BY journal_no DESC LIMIT 1);
BEGIN
    PERFORM pg_temp.refused(format('SELECT payout_run_link(%L, %L, %L)', '01900000-0000-7000-8000-00000000e902', charge, 'settlement'), '22023', 'only its rent charges and clawbacks');
    PERFORM pg_temp.refused(format('SELECT payout_run_link(%L, %L, %L)', '01900000-0000-7000-8000-00000000e902', memo, 'rent_charge'), '23514', 'not a rent charge');
    PERFORM payout_run_link('01900000-0000-7000-8000-00000000e902', charge, 'rent_charge');
    IF NOT EXISTS (SELECT 1 FROM payout_run_journals WHERE run_id = '01900000-0000-7000-8000-00000000e902' AND journal_id = charge AND role = 'rent_charge') THEN
        RAISE EXCEPTION 'the draft run did not take its rent charge';
    END IF;
END $$;
SELECT pg_temp.signed('payout.close', '01900000-0000-7000-8000-00000000e902');
UPDATE payout_runs SET status = 'settled', settled_at = clock_timestamp() WHERE id = '01900000-0000-7000-8000-00000000e902';

DO $$
DECLARE
    run constant uuid := '01900000-0000-7000-8000-00000000e902';
    vendor constant uuid := '01900000-0000-7000-8000-00000000e202';
    shift uuid;
    paid uuid;
BEGIN
    IF post_settlement(run, vendor, business_date()) IS NOT NULL THEN
        RAISE EXCEPTION 'a vendor with no rent was settled';
    END IF;
    PERFORM pg_temp.refused(format('SELECT post_disbursement(%L, %L, %L, NULL)', run, vendor, business_date()), '23514', 'needs an open register');
    INSERT INTO register_sessions (register_id, cashier, opening_counts, opening_cash_minor)
    VALUES ('01900000-0000-7000-8000-000000000d10', 'Ada',
            '{"10000":0,"5000":0,"2000":0,"1000":1,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}', 1000)
    RETURNING id INTO shift;
    paid := post_disbursement(run, vendor, business_date(), shift);
    SET CONSTRAINTS ALL IMMEDIATE;
    IF (SELECT source_type FROM journals WHERE id = paid) <> 'cash_disbursement'
       OR NOT EXISTS (SELECT 1 FROM register_session_posts WHERE session_id = shift AND journal_id = paid)
       OR pg_temp.payable(vendor) <> 0 THEN
        RAISE EXCEPTION 'the drawer payout was not taken from the shift';
    END IF;
END $$;

ROLLBACK;
