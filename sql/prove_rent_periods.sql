-- Rent periods are worked out in one place, the database. payout_window names
-- the sales period that just closed and the rent period those sales pay, and
-- rent_partial_cover names the days a move-in charge covers. The screens ask
-- these two instead of doing the date math themselves. The script rolls back.

BEGIN;

CREATE TEMP TABLE proof_window (on_date date, cycle_day integer, sales_from date, sales_to date, rent_from date) ON COMMIT DROP;
INSERT INTO proof_window VALUES
    ('2026-03-15', 1, '2026-02-01', '2026-02-28', '2026-03-01'),
    ('2024-03-10', 1, '2024-02-01', '2024-02-29', '2024-03-01'),
    ('2026-03-01', 1, '2026-02-01', '2026-02-28', '2026-03-01'),
    ('2026-01-05', 1, '2025-12-01', '2025-12-31', '2026-01-01'),
    ('2026-03-20', 15, '2026-02-15', '2026-03-14', '2026-03-15'),
    ('2026-03-15', 15, '2026-02-15', '2026-03-14', '2026-03-15'),
    ('2026-03-14', 15, '2026-01-15', '2026-02-14', '2026-02-15'),
    ('2026-02-28', 28, '2026-01-28', '2026-02-27', '2026-02-28'),
    ('2026-03-10', 28, '2026-01-28', '2026-02-27', '2026-02-28');

CREATE TEMP TABLE proof_cover (cycle_day integer, posting_date date, starts_on date, cover_from date, cover_to date) ON COMMIT DROP;
INSERT INTO proof_cover VALUES
    (1, '2026-10-01', '2026-06-01', NULL, NULL),
    (1, '2026-10-01', '2026-10-01', NULL, NULL),
    (1, '2026-10-15', '2026-10-15', '2026-10-15', '2026-10-31'),
    (1, '2026-09-15', '2026-09-15', '2026-09-15', '2026-09-30'),
    (15, '2026-03-20', '2026-03-20', '2026-03-20', '2026-04-14'),
    (1, '2026-10-20', '2026-10-31', '2026-10-31', '2026-10-31'),
    (28, '2026-03-01', '2026-03-01', '2026-03-01', '2026-03-27'),
    (1, '2026-10-20', '2026-11-02', NULL, NULL);

DO $$
DECLARE
    expected record;
    found record;
BEGIN
    FOR expected IN SELECT * FROM proof_window ORDER BY cycle_day, on_date LOOP
        UPDATE mall SET rent_cycle_day = expected.cycle_day;
        SELECT * INTO found FROM payout_window(expected.on_date);
        IF found.sales_from IS DISTINCT FROM expected.sales_from
            OR found.sales_to IS DISTINCT FROM expected.sales_to
            OR found.rent_from IS DISTINCT FROM expected.rent_from THEN
            RAISE EXCEPTION 'day % on rent day % gave % to %, rent %; expected % to %, rent %',
                expected.on_date, expected.cycle_day, found.sales_from, found.sales_to, found.rent_from,
                expected.sales_from, expected.sales_to, expected.rent_from;
        END IF;
    END LOOP;

    FOR expected IN SELECT * FROM proof_cover LOOP
        UPDATE mall SET rent_cycle_day = expected.cycle_day;
        found := NULL;
        SELECT * INTO found FROM rent_partial_cover(expected.posting_date, expected.starts_on);
        IF found.cover_from IS DISTINCT FROM expected.cover_from OR found.cover_to IS DISTINCT FROM expected.cover_to THEN
            RAISE EXCEPTION 'a stay from % charged % on rent day % covers % to %; expected % to %',
                expected.starts_on, expected.posting_date, expected.cycle_day, found.cover_from, found.cover_to,
                expected.cover_from, expected.cover_to;
        END IF;
    END LOOP;

    IF EXISTS (SELECT 1 FROM rent_partial_cover(NULL, '2026-10-15')) THEN
        RAISE EXCEPTION 'a charge with no day named a cover';
    END IF;
    BEGIN
        PERFORM * FROM payout_window(NULL);
        RAISE EXCEPTION 'a payout with no day was worked out';
    EXCEPTION
        WHEN invalid_parameter_value THEN
            NULL;
    END;
END $$;

ROLLBACK;
