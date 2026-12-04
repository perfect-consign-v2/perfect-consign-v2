-- A store whose mail goes only to its owner for now (a store moving from PC1).
-- Mail it sends to its owner passes; mail to anyone else is stopped at the
-- mail check, and only the address and subject are kept, for the owner to
-- read. Another store's mail is untouched, a store reads only its own held
-- mail, and the web cannot set or clear the rule. The script rolls back.

BEGIN;

CREATE FUNCTION pg_temp.refused(attempt text, wanted text, words text) RETURNS void
    LANGUAGE plpgsql
    AS $fn$
BEGIN
    EXECUTE attempt;
    RAISE EXCEPTION 'accepted: %', attempt;
EXCEPTION
    WHEN OTHERS THEN
        IF SQLSTATE <> wanted OR SQLERRM NOT LIKE '%' || words || '%' THEN
            RAISE EXCEPTION 'refused % with % %, wanted % %', attempt, SQLSTATE, SQLERRM, wanted, words;
        END IF;
END;
$fn$;

GRANT EXECUTE ON FUNCTION pg_temp.refused(text, text, text) TO pc2_poster, pc2_app;

-- shop.example stands in for a real mail host.
DELETE FROM platform.mail_reserved_domains WHERE domain = 'example';
DELETE FROM platform.mail_suppressions WHERE address LIKE '%@shop.example';

DO $$
DECLARE
    store_id uuid;
BEGIN
    SELECT tenants.id INTO store_id FROM platform.tenants AS tenants WHERE tenants.schema_name = current_schema();
    DELETE FROM platform.owners WHERE tenant_id = store_id;
    INSERT INTO platform.owners (id, tenant_id, username, password_hash, email)
    VALUES ('01900000-0000-7000-8000-00000000ac01', store_id, 'owner', 'hash', 'becca@shop.example');
    INSERT INTO platform.mail_owner_only (slug, purpose)
    SELECT tenants.slug, 'moving from PC1' FROM platform.tenants AS tenants WHERE tenants.id = store_id;
END $$;

-- As the store: the owner's mail passes, anyone else's is held and listed.
SET ROLE pc2_poster;

DO $$
BEGIN
    IF NOT platform.mail_owner_only_now() THEN
        RAISE EXCEPTION 'the store did not see that its mail goes only to its owner';
    END IF;
    IF platform.mail_refusal(' Becca@Shop.Example ', true, 'Your sales today') IS NOT NULL THEN
        RAISE EXCEPTION 'the owner''s own mail was stopped';
    END IF;
    IF platform.mail_refusal('vendor@shop.example', true, 'Your weekly sales') IS DISTINCT FROM
        'only the store owner gets this store''s mail for now, not sent' THEN
        RAISE EXCEPTION 'mail to a vendor went out while the store''s mail goes only to its owner';
    END IF;
    IF platform.mail_refusal('shopper@shop.example', false, repeat('x', 250)) IS DISTINCT FROM
        'only the store owner gets this store''s mail for now, not sent' THEN
        RAISE EXCEPTION 'mail to a shopper went out while the store''s mail goes only to its owner';
    END IF;
    IF (SELECT count(*) FROM platform.held_mail()) <> 2
        OR NOT EXISTS (SELECT 1 FROM platform.held_mail() WHERE address = 'vendor@shop.example' AND subject = 'Your weekly sales')
        OR NOT EXISTS (SELECT 1 FROM platform.held_mail() WHERE address = 'shopper@shop.example' AND subject = repeat('x', 200)) THEN
        RAISE EXCEPTION 'the store''s held mail list is wrong';
    END IF;
    -- A held mail keeps no words, and the store cannot write the list or the rule.
    PERFORM pg_temp.refused('SELECT * FROM platform.mail_held', '42501', 'permission denied');
    PERFORM pg_temp.refused('DELETE FROM platform.mail_owner_only', '42501', 'permission denied');
    PERFORM pg_temp.refused('INSERT INTO platform.mail_owner_only (slug, purpose) VALUES (''other'', ''x'')', '42501', 'permission denied');
END $$;

RESET ROLE;

-- The web outside a store cannot read held mail or the rule, and its own
-- platform mail is not held.
SET ROLE pc2_app;

DO $$
BEGIN
    PERFORM pg_temp.refused('SELECT * FROM platform.held_mail()', '42501', 'permission denied');
    PERFORM pg_temp.refused('SELECT platform.mail_owner_only_now()', '42501', 'permission denied');
    IF platform.mail_refusal('vendor@shop.example', true, 'Reset your password') IS NOT NULL THEN
        RAISE EXCEPTION 'platform mail was held by a store''s rule';
    END IF;
END $$;

RESET ROLE;

-- Without the rule the same vendor mail goes out, and the outbox can close a
-- held mail with its reason.
DO $$
DECLARE
    held_id uuid;
BEGIN
    DELETE FROM platform.mail_owner_only;
    SET LOCAL ROLE pc2_poster;
    IF platform.mail_refusal('vendor@shop.example', true, 'Your weekly sales') IS NOT NULL THEN
        RAISE EXCEPTION 'vendor mail was stopped without the rule';
    END IF;
    IF platform.mail_owner_only_now() THEN
        RAISE EXCEPTION 'the store still saw the rule';
    END IF;
    RESET ROLE;
    INSERT INTO platform.mail_outbox (tenant, mailbox, purpose, address, subject, body)
    SELECT tenants.slug, 'mall', 'vendor-letter', 'vendor@shop.example', 'Letter', 'Words'
    FROM platform.tenants AS tenants WHERE tenants.schema_name = current_schema()
    RETURNING id INTO held_id;
    UPDATE platform.mail_outbox
    SET closed_at = clock_timestamp(), closed_reason = 'only the store owner gets this store''s mail for now, not sent', body = NULL
    WHERE id = held_id;
END $$;

ROLLBACK;
