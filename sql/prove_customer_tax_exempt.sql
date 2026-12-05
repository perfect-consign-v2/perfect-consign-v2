-- Proof that a tax-exempt customer's sales are tax-free with their permit
-- number (owner 2026-12-04, C27):
-- 1. Recording an exemption needs the tax-free sign-off for that customer;
--    removing one does not.
-- 2. Adding the customer to an open sale makes it tax-free with their reason
--    and number; taking them off takes it off.
-- 3. An exemption past its date is not applied.
-- 4. A sale staff already made tax-free keeps the staff's reason.
-- 5. A permit number that is not the sale's customer's current exemption is
--    refused, even with a tax-free sign-off for the shift.
-- One transaction, then ROLLBACK.

BEGIN;

INSERT INTO staff (id, username, display_name, password_hash, role)
VALUES ('01900000-0000-7000-8000-00000000e7f1', 'proofexempt', 'Proof Exempt', '$2y$10$proofproofproofproofproofproo', 'cashier');
INSERT INTO registers (id, name) VALUES ('01900000-0000-7000-8000-00000000e792', 'Exempt proof');
INSERT INTO register_sessions (id, register_id, cashier, opening_counts, opening_cash_minor)
VALUES (
    '01900000-0000-7000-8000-00000000e722',
    '01900000-0000-7000-8000-00000000e792',
    'Ann',
    '{"10000":0,"5000":0,"2000":0,"1000":0,"500":0,"100":0,"25":0,"10":0,"5":0,"1":0}'::jsonb,
    0
);
INSERT INTO parties (id) VALUES ('01900000-0000-7000-8000-00000000e7a1'), ('01900000-0000-7000-8000-00000000e7a2');
INSERT INTO party_roles (party_id, role_type)
VALUES ('01900000-0000-7000-8000-00000000e7a1', 'customer'), ('01900000-0000-7000-8000-00000000e7a2', 'customer');
INSERT INTO tickets (id, session_id) VALUES ('01900000-0000-7000-8000-00000000e7c1', '01900000-0000-7000-8000-00000000e722');

DO $$
DECLARE
    shift text := '01900000-0000-7000-8000-00000000e722';
    exempt uuid := '01900000-0000-7000-8000-00000000e7a1';
    plain uuid := '01900000-0000-7000-8000-00000000e7a2';
    ticket uuid := '01900000-0000-7000-8000-00000000e7c1';
    got text;
BEGIN
    BEGIN
        INSERT INTO customer_tax_exemptions (party_id, reason, number) VALUES (exempt, 'resale', 'STS-1');
        RAISE EXCEPTION 'an exemption was recorded without a sign-off';
    EXCEPTION
        WHEN check_violation THEN
            IF SQLERRM <> 'a tax-exempt customer needs the signed-in account''s sign-off' THEN
                RAISE;
            END IF;
    END;

    INSERT INTO sign_offs (action, entity_id, actor_account, actor_username, amount)
    VALUES ('sale.tax_free', exempt::text, '01900000-0000-7000-8000-00000000e7f1', 'proofexempt', 1);
    INSERT INTO customer_tax_exemptions (party_id, reason, number) VALUES (exempt, 'resale', 'STS-1');

    -- Added to a sale: tax-free with their number, no shift sign-off needed.
    UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
    SELECT tax_waiver_reason || ' ' || tax_waiver_number INTO got FROM tickets WHERE id = ticket;
    IF got IS DISTINCT FROM 'resale STS-1' THEN
        RAISE EXCEPTION 'an exempt customer did not make the sale tax-free: %', got;
    END IF;

    -- Changed to a customer who pays tax: the exemption goes with the first.
    UPDATE tickets SET customer_party_id = plain WHERE id = ticket;
    SELECT COALESCE(tax_waiver_reason, '-') || ' ' || COALESCE(tax_waiver_number, '-') INTO got FROM tickets WHERE id = ticket;
    IF got IS DISTINCT FROM '- -' THEN
        RAISE EXCEPTION 'the exemption stayed after the customer changed: %', got;
    END IF;
    UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
    UPDATE tickets SET customer_party_id = NULL WHERE id = ticket;
    IF (SELECT tax_waiver_reason FROM tickets WHERE id = ticket) IS NOT NULL THEN
        RAISE EXCEPTION 'the exemption stayed after the customer was taken off';
    END IF;

    -- A planted number is refused, even with the shift's tax-free sign-off.
    INSERT INTO sign_offs (action, entity_id, actor_account, actor_username, amount)
    VALUES ('sale.tax_free', shift, '01900000-0000-7000-8000-00000000e7f1', 'proofexempt', 1);
    BEGIN
        UPDATE tickets SET customer_party_id = plain, tax_waiver_reason = 'resale', tax_waiver_number = 'STS-1' WHERE id = ticket;
        RAISE EXCEPTION 'a permit number was put on another customer''s sale';
    EXCEPTION
        WHEN check_violation THEN
            IF SQLERRM <> 'a tax-exempt number on a sale must be its customer''s current exemption' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
        UPDATE tickets SET tax_waiver_number = 'STS-2' WHERE id = ticket;
        RAISE EXCEPTION 'a sale''s permit number was changed to one that is not on file';
    EXCEPTION
        WHEN check_violation THEN
            IF SQLERRM <> 'a tax-exempt number on a sale must be its customer''s current exemption' THEN
                RAISE;
            END IF;
    END;
    UPDATE tickets SET customer_party_id = NULL WHERE id = ticket;

    -- A sale staff made tax-free keeps the staff's reason.
    UPDATE tickets SET tax_waiver_reason = 'charity' WHERE id = ticket;
    UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
    SELECT tax_waiver_reason || ' ' || COALESCE(tax_waiver_number, '-') INTO got FROM tickets WHERE id = ticket;
    IF got IS DISTINCT FROM 'charity -' THEN
        RAISE EXCEPTION 'a customer''s exemption replaced the staff''s waiver: %', got;
    END IF;
    UPDATE tickets SET customer_party_id = NULL, tax_waiver_reason = NULL WHERE id = ticket;

    -- An exemption past its date is not applied.
    UPDATE customer_tax_exemptions SET expires_on = business_date() - 1 WHERE party_id = exempt;
    UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
    IF (SELECT tax_waiver_reason FROM tickets WHERE id = ticket) IS NOT NULL THEN
        RAISE EXCEPTION 'an expired exemption made the sale tax-free';
    END IF;
    UPDATE tickets SET customer_party_id = NULL WHERE id = ticket;
    UPDATE customer_tax_exemptions SET expires_on = business_date() WHERE party_id = exempt;
    UPDATE tickets SET customer_party_id = exempt WHERE id = ticket;
    IF (SELECT tax_waiver_number FROM tickets WHERE id = ticket) IS DISTINCT FROM 'STS-1' THEN
        RAISE EXCEPTION 'an exemption good through today was not applied';
    END IF;

    -- Removing an exemption needs no sign-off.
    DELETE FROM customer_tax_exemptions WHERE party_id = exempt;
END;
$$;

ROLLBACK;
