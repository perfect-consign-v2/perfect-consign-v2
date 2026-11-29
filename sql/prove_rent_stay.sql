-- Proof that booth rent belongs to the stay, never to whoever holds the booth on a date.
-- Ann holds booth S7 through March 14. Ben moves in on March 15.
-- 1. Ann pays her March rent in April, after she moved out: it lands on Ann's stay and Ben's balance is untouched.
-- 2. The mid-month handover charges both tenants: Ann the full month, Ben his prorated move-in.
-- 3. A manual journal cannot post booth rent that no stay owes.
-- One transaction, then ROLLBACK. Expected refusals are caught. An accepted illegal post aborts the script.

BEGIN;

INSERT INTO accounting_periods (id, book_id, starts_on, ends_on, status)
VALUES (
    '01900000-0000-7000-8000-0000000a7021',
    '01900000-0000-7000-8000-000000000001',
    '2026-01-01',
    '2026-12-31',
    'open'
);

INSERT INTO booths (id, code, name)
VALUES ('01900000-0000-7000-8000-0000000a7201', 'S7', 'Booth S7');

SELECT stall_seed_vendor('01900000-0000-7000-8000-0000000a7101', 'ann-s7', 'Ann', 'Moves');
SELECT stall_seed_vendor('01900000-0000-7000-8000-0000000a7102', 'ben-s7', 'Ben', 'Arrives');

INSERT INTO booth_assignments (id, booth_id, vendor_id, starts_on, ends_on)
VALUES (
    '01900000-0000-7000-8000-0000000a7301',
    '01900000-0000-7000-8000-0000000a7201',
    '01900000-0000-7000-8000-0000000a7101',
    '2026-01-01',
    '2026-03-14'
);
INSERT INTO booth_assignments (id, booth_id, vendor_id, starts_on)
VALUES (
    '01900000-0000-7000-8000-0000000a7302',
    '01900000-0000-7000-8000-0000000a7201',
    '01900000-0000-7000-8000-0000000a7102',
    '2026-03-15'
);
INSERT INTO assignment_rent (assignment_id, amount_minor)
VALUES
    ('01900000-0000-7000-8000-0000000a7301', 31000),
    ('01900000-0000-7000-8000-0000000a7302', 31000);

INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES (
    '01900000-0000-7000-8000-0000000a7d22',
    '01900000-0000-7000-8000-000000000d10',
    'Ann',
    '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb,
    0
);

-- 3. A manual journal (the opening) cannot post an ownerless rent line.
DO $$
DECLARE
    attempt record;
BEGIN
    FOR attempt IN
        SELECT * FROM (VALUES
            ('01900000-0000-7000-8000-000000000015', 'booth', '01900000-0000-7000-8000-0000000a7201', '%a line on a control account requires that subledger%'),
            ('01900000-0000-7000-8000-000000000015', NULL, NULL, '%a line on a control account requires that subledger%'),
            ('01900000-0000-7000-8000-000000000015', 'stay', '01900000-0000-7000-8000-0000000a7201', '%a stay subledger ref must be a booth assignment id%'),
            ('01900000-0000-7000-8000-000000000011', 'stay', '01900000-0000-7000-8000-0000000a7301', '%booth rent receivable lines name a stay, and only they do%')
        ) AS shape(account_id, kind, ref, refusal)
    LOOP
        BEGIN
            INSERT INTO journals (
                id, book_id, posting_key, posting_date, occurred_at, period_id,
                currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
            ) VALUES (
                '01900000-0000-7000-8000-0000000a7600',
                '01900000-0000-7000-8000-000000000001',
                'opening',
                '2026-01-01',
                '2026-01-01 08:00:00+00',
                '01900000-0000-7000-8000-0000000a7021',
                'USD',
                'opening',
                'opening',
                'Opening balance',
                5000,
                5000
            );
            INSERT INTO journal_lines (
                journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
            ) VALUES (
                '01900000-0000-7000-8000-0000000a7600',
                '01900000-0000-7000-8000-000000000001',
                1,
                attempt.account_id::uuid,
                5000,
                0,
                attempt.kind,
                attempt.ref
            );
            RAISE EXCEPTION 'an opening posted booth rent no stay owes (%)', COALESCE(attempt.kind, 'no subledger');
        EXCEPTION
            WHEN SQLSTATE '23514' THEN
                IF SQLERRM NOT LIKE attempt.refusal
                   AND SQLERRM NOT LIKE '%a line on a non-control account must not carry a subledger%' THEN
                    RAISE;
                END IF;
        END;
    END LOOP;
END $$;

-- 2. The handover month: Ann's full March and Ben's prorated move-in each post under their own stay.
INSERT INTO journals (
    id, book_id, posting_key, posting_date, occurred_at, period_id,
    currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
) VALUES (
    '01900000-0000-7000-8000-0000000a7701',
    '01900000-0000-7000-8000-000000000001',
    'rent-charge:01900000-0000-7000-8000-0000000a7301:2026-03',
    '2026-03-01',
    '2026-03-01 08:00:00+00',
    '01900000-0000-7000-8000-0000000a7021',
    'USD',
    'rent_charge',
    '01900000-0000-7000-8000-0000000a7301:2026-03',
    'March rent, Ann',
    31000,
    31000
);
INSERT INTO journal_lines (
    journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
) VALUES
    ('01900000-0000-7000-8000-0000000a7701', '01900000-0000-7000-8000-000000000001', 1,
     '01900000-0000-7000-8000-000000000015', 31000, 0, 'stay', '01900000-0000-7000-8000-0000000a7301'),
    ('01900000-0000-7000-8000-0000000a7701', '01900000-0000-7000-8000-000000000001', 2,
     '01900000-0000-7000-8000-000000000017', 0, 31000, NULL, NULL);

INSERT INTO journals (
    id, book_id, posting_key, posting_date, occurred_at, period_id,
    currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
) VALUES (
    '01900000-0000-7000-8000-0000000a7702',
    '01900000-0000-7000-8000-000000000001',
    'rent-charge:01900000-0000-7000-8000-0000000a7302:2026-03',
    '2026-03-15',
    '2026-03-15 08:00:00+00',
    '01900000-0000-7000-8000-0000000a7021',
    'USD',
    'rent_charge',
    '01900000-0000-7000-8000-0000000a7302:2026-03',
    'March move-in rent, Ben',
    17000,
    17000
);
INSERT INTO journal_lines (
    journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
) VALUES
    ('01900000-0000-7000-8000-0000000a7702', '01900000-0000-7000-8000-000000000001', 1,
     '01900000-0000-7000-8000-000000000015', 17000, 0, 'stay', '01900000-0000-7000-8000-0000000a7302'),
    ('01900000-0000-7000-8000-0000000a7702', '01900000-0000-7000-8000-000000000001', 2,
     '01900000-0000-7000-8000-000000000017', 0, 17000, NULL, NULL);

SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

-- A second March charge for a stay, a charge keyed to the other stay, and a charge after the move-out are refused.
DO $$
DECLARE
    attempt record;
BEGIN
    FOR attempt IN
        SELECT * FROM (VALUES
            ('rent-charge:01900000-0000-7000-8000-0000000a7302:2026-03', '2026-03-20', '01900000-0000-7000-8000-0000000a7302', 0, '%'),
            ('rent-charge:01900000-0000-7000-8000-0000000a7301:2026-04', '2026-04-01', '01900000-0000-7000-8000-0000000a7302', 31000, '%a rent charge posting key is one stay and one month%'),
            ('rent-charge:01900000-0000-7000-8000-0000000a7301:2026-04', '2026-04-01', '01900000-0000-7000-8000-0000000a7301', 31000, '%a rent charge requires an assignment that covers the charge date%')
        ) AS shape(posting_key, posting_date, stay, amount, refusal)
    LOOP
        BEGIN
            INSERT INTO journals (
                id, book_id, posting_key, posting_date, occurred_at, period_id,
                currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
            ) VALUES (
                '01900000-0000-7000-8000-0000000a7703',
                '01900000-0000-7000-8000-000000000001',
                attempt.posting_key,
                attempt.posting_date::date,
                (attempt.posting_date || ' 09:00:00+00')::timestamptz,
                '01900000-0000-7000-8000-0000000a7021',
                'USD',
                'rent_charge',
                attempt.stay || ':bad',
                'Bad rent charge',
                GREATEST(attempt.amount, 1),
                GREATEST(attempt.amount, 1)
            );
            INSERT INTO journal_lines (
                journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
            ) VALUES
                ('01900000-0000-7000-8000-0000000a7703', '01900000-0000-7000-8000-000000000001', 1,
                 '01900000-0000-7000-8000-000000000015', GREATEST(attempt.amount, 1), 0, 'stay', attempt.stay),
                ('01900000-0000-7000-8000-0000000a7703', '01900000-0000-7000-8000-000000000001', 2,
                 '01900000-0000-7000-8000-000000000017', 0, GREATEST(attempt.amount, 1), NULL, NULL);
            SET CONSTRAINTS ALL IMMEDIATE;
            RAISE EXCEPTION 'a bad rent charge was accepted: %', attempt.posting_key;
        EXCEPTION
            WHEN SQLSTATE '23505' OR SQLSTATE '23514' THEN
                IF SQLERRM NOT LIKE attempt.refusal THEN
                    RAISE;
                END IF;
        END;
    END LOOP;
END $$;

SET CONSTRAINTS ALL DEFERRED;

-- 1. Ann pays her March rent on April 10, after her move-out. The receipt names Ann and credits Ann's stay.
INSERT INTO journals (
    id, book_id, posting_key, posting_date, occurred_at, period_id,
    currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
) VALUES (
    '01900000-0000-7000-8000-0000000a7801',
    '01900000-0000-7000-8000-000000000001',
    'rent-payment:a7801',
    '2026-04-10',
    '2026-04-10 12:00:00+00',
    '01900000-0000-7000-8000-0000000a7021',
    'USD',
    'rent_payment',
    '01900000-0000-7000-8000-0000000a7101',
    'Ann pays March after moving out',
    31000,
    31000
);
INSERT INTO journal_lines (
    journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
) VALUES
    ('01900000-0000-7000-8000-0000000a7801', '01900000-0000-7000-8000-000000000001', 1,
     '01900000-0000-7000-8000-000000000010', 31000, 0, NULL, NULL),
    ('01900000-0000-7000-8000-0000000a7801', '01900000-0000-7000-8000-000000000001', 2,
     '01900000-0000-7000-8000-000000000015', 0, 31000, 'stay', '01900000-0000-7000-8000-0000000a7301');
INSERT INTO register_session_posts (session_id, journal_id)
VALUES ('01900000-0000-7000-8000-0000000a7d22', '01900000-0000-7000-8000-0000000a7801');

-- Ann's late fee for March, posted after she left, stays on Ann's stay.
INSERT INTO journals (
    id, book_id, posting_key, posting_date, occurred_at, period_id,
    currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
) VALUES (
    '01900000-0000-7000-8000-0000000a7802',
    '01900000-0000-7000-8000-000000000001',
    'late-fee:01900000-0000-7000-8000-0000000a7301:2026-03:1',
    '2026-03-20',
    '2026-03-20 12:00:00+00',
    '01900000-0000-7000-8000-0000000a7021',
    'USD',
    'late_fee',
    '01900000-0000-7000-8000-0000000a7301:2026-03:1',
    'Late fee, Ann',
    2500,
    2500
);
INSERT INTO journal_lines (
    journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
) VALUES
    ('01900000-0000-7000-8000-0000000a7802', '01900000-0000-7000-8000-000000000001', 1,
     '01900000-0000-7000-8000-000000000015', 2500, 0, 'stay', '01900000-0000-7000-8000-0000000a7301'),
    ('01900000-0000-7000-8000-0000000a7802', '01900000-0000-7000-8000-000000000001', 2,
     '01900000-0000-7000-8000-000000000023', 0, 2500, NULL, NULL);

SET CONSTRAINTS ALL IMMEDIATE;

DO $$
DECLARE
    ann bigint;
    ben bigint;
    roll text;
BEGIN
    SELECT COALESCE(sum(debit_minor - credit_minor), 0) INTO ann
    FROM journal_lines
    WHERE subledger_type = 'stay' AND subledger_ref = '01900000-0000-7000-8000-0000000a7301';
    SELECT COALESCE(sum(debit_minor - credit_minor), 0) INTO ben
    FROM journal_lines
    WHERE subledger_type = 'stay' AND subledger_ref = '01900000-0000-7000-8000-0000000a7302';
    IF ann <> 2500 THEN
        RAISE EXCEPTION 'Ann''s stay owes % after paying March, not just her late fee', ann;
    END IF;
    IF ben <> 17000 THEN
        RAISE EXCEPTION 'Ben''s stay owes % instead of his untouched move-in rent', ben;
    END IF;
    SELECT string_agg(rent.booth || '/' || rent.vendor || '/' || rent.open_minor, ',' ORDER BY rent.vendor) INTO roll
    FROM stall_report_rent() AS rent
    WHERE rent.booth = 'S7';
    IF roll IS DISTINCT FROM 'S7/Ann Moves/2500,S7/Ben Arrives/17000' THEN
        RAISE EXCEPTION 'the rent roll names the wrong owers: %', roll;
    END IF;
    PERFORM stall_refuse_rent_roll();
    IF (
        SELECT COALESCE(sum(statement.debit_minor - statement.credit_minor), 0)
        FROM vendor_statement AS statement
        WHERE statement.vendor_id = '01900000-0000-7000-8000-0000000a7102'
          AND statement.role = 'booth_rent_receivable'
    ) <> 17000 THEN
        RAISE EXCEPTION 'Ben''s statement carries rent that is not his';
    END IF;
END $$;

SET CONSTRAINTS ALL DEFERRED;

-- A receipt that names Ben but pays Ann's stay, a late fee keyed to Ben's stay that debits Ann's,
-- and a receipt that credits the booth instead of a stay are all refused.
DO $$
BEGIN
    INSERT INTO journals (
        id, book_id, posting_key, posting_date, occurred_at, period_id,
        currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
    ) VALUES (
        '01900000-0000-7000-8000-0000000a7803', '01900000-0000-7000-8000-000000000001', 'rent-payment:a7803',
        '2026-04-11', '2026-04-11 12:00:00+00', '01900000-0000-7000-8000-0000000a7021', 'USD',
        'rent_payment', '01900000-0000-7000-8000-0000000a7102', 'Ben pays Ann''s rent', 1000, 1000
    );
    INSERT INTO journal_lines (
        journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
    ) VALUES
        ('01900000-0000-7000-8000-0000000a7803', '01900000-0000-7000-8000-000000000001', 1,
         '01900000-0000-7000-8000-000000000010', 1000, 0, NULL, NULL),
        ('01900000-0000-7000-8000-0000000a7803', '01900000-0000-7000-8000-000000000001', 2,
         '01900000-0000-7000-8000-000000000015', 0, 1000, 'stay', '01900000-0000-7000-8000-0000000a7301');
    INSERT INTO register_session_posts (session_id, journal_id)
    VALUES ('01900000-0000-7000-8000-0000000a7d22', '01900000-0000-7000-8000-0000000a7803');
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'a receipt paid another vendor''s stay';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%a rent receipt credits only the paying vendor''s stays%' THEN
            RAISE;
        END IF;
END $$;

SET CONSTRAINTS ALL DEFERRED;

DO $$
BEGIN
    INSERT INTO journals (
        id, book_id, posting_key, posting_date, occurred_at, period_id,
        currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
    ) VALUES (
        '01900000-0000-7000-8000-0000000a7804', '01900000-0000-7000-8000-000000000001',
        'late-fee:01900000-0000-7000-8000-0000000a7302:2026-03:1',
        '2026-03-25', '2026-03-25 12:00:00+00', '01900000-0000-7000-8000-0000000a7021', 'USD',
        'late_fee', '01900000-0000-7000-8000-0000000a7302:2026-03:1', 'Late fee on the wrong stay', 2500, 2500
    );
    INSERT INTO journal_lines (
        journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
    ) VALUES
        ('01900000-0000-7000-8000-0000000a7804', '01900000-0000-7000-8000-000000000001', 1,
         '01900000-0000-7000-8000-000000000015', 2500, 0, 'stay', '01900000-0000-7000-8000-0000000a7301'),
        ('01900000-0000-7000-8000-0000000a7804', '01900000-0000-7000-8000-000000000001', 2,
         '01900000-0000-7000-8000-000000000023', 0, 2500, NULL, NULL);
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'a late fee landed on a stay its key does not name';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%a late fee debits one stay''s rent and credits late fee income%' THEN
            RAISE;
        END IF;
END $$;

SET CONSTRAINTS ALL DEFERRED;

DO $$
BEGIN
    INSERT INTO journals (
        id, book_id, posting_key, posting_date, occurred_at, period_id,
        currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
    ) VALUES (
        '01900000-0000-7000-8000-0000000a7805', '01900000-0000-7000-8000-000000000001', 'rent-payment:a7805',
        '2026-04-12', '2026-04-12 12:00:00+00', '01900000-0000-7000-8000-0000000a7021', 'USD',
        'rent_payment', '01900000-0000-7000-8000-0000000a7102', 'Rent on the booth', 1000, 1000
    );
    INSERT INTO journal_lines (
        journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
    ) VALUES
        ('01900000-0000-7000-8000-0000000a7805', '01900000-0000-7000-8000-000000000001', 2,
         '01900000-0000-7000-8000-000000000015', 0, 1000, 'booth', '01900000-0000-7000-8000-0000000a7201');
    RAISE EXCEPTION 'a receipt credited the booth instead of a stay';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%a line on a control account requires that subledger%' THEN
            RAISE;
        END IF;
END $$;

-- Ann's stay end cannot move back over her own March charge, but it already sits past her April payment.
DO $$
BEGIN
    UPDATE booth_assignments SET ends_on = '2026-02-28'
    WHERE id = '01900000-0000-7000-8000-0000000a7301';
    RAISE EXCEPTION 'a stay end moved over its own rent charge';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        IF SQLERRM NOT LIKE '%an assignment end cannot uncover rent already posted%'
           AND SQLERRM NOT LIKE '%a booth assignment end date is frozen once set%' THEN
            RAISE;
        END IF;
END $$;

ROLLBACK;
