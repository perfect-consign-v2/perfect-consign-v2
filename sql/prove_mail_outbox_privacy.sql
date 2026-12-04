-- The outbox holds every store's mail, and a consignor's sign-in link is a
-- live key for 30 minutes. So:
-- - The web login (pc2_app) cannot read or write platform.mail_outbox or
--   platform.jobs. Admin -> Mail worker reads two counts through
--   platform.queue_status(), which a store's poster cannot call.
-- - A mail's body is erased once it is sent, closed on purpose, or given up.
--   An open mail always has a body, and a finished one never keeps it.
-- The script rolls back.

BEGIN;

DO $$
BEGIN
    IF has_table_privilege('pc2_app', 'platform.mail_outbox', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE')
        OR has_table_privilege('pc2_app', 'platform.jobs', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE') THEN
        RAISE EXCEPTION 'the web login can still reach the outbox or the job queue';
    END IF;
    IF NOT has_function_privilege('pc2_app', 'platform.queue_status()', 'EXECUTE') THEN
        RAISE EXCEPTION 'the web login cannot read the queue counts';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_proc AS proc, aclexplode(proc.proacl) AS acl
        WHERE proc.oid = 'platform.queue_status()'::regprocedure
          AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION 'everyone can read the queue counts';
    END IF;
END $$;

SELECT set_config(
    'proof.sent',
    platform.file_outbound_mail('platform', 'platform', 'proof privacy', 'ops@privacy.test', 'Sent', 'a live link')::text,
    true
);
SELECT set_config(
    'proof.closed',
    platform.file_outbound_mail('platform', 'platform', 'proof privacy', 'ops@privacy.test', 'Closed', 'a live link')::text,
    true
);
SELECT set_config(
    'proof.given_up',
    platform.file_outbound_mail('platform', 'platform', 'proof privacy', 'ops@privacy.test', 'Given up', 'a live link')::text,
    true
);

DO $$
DECLARE
    sent_id uuid := current_setting('proof.sent')::uuid;
    closed_id uuid := current_setting('proof.closed')::uuid;
    given_up_id uuid := current_setting('proof.given_up')::uuid;
    counts record;
    outcome record;
BEGIN
    SELECT * INTO counts FROM platform.queue_status();
    IF counts.waiting_mail < 3 THEN
        RAISE EXCEPTION 'the waiting mail count misses the three new mails';
    END IF;

    IF NOT platform.mark_mail_sent(sent_id) THEN
        RAISE EXCEPTION 'the mail was not marked sent';
    END IF;
    IF (SELECT body FROM platform.mail_outbox WHERE id = sent_id) IS NOT NULL THEN
        RAISE EXCEPTION 'a sent mail kept its body';
    END IF;

    IF NOT platform.close_outbound_mail(closed_id, 'test address, not sent') THEN
        RAISE EXCEPTION 'the mail was not closed';
    END IF;
    IF (SELECT body FROM platform.mail_outbox WHERE id = closed_id) IS NOT NULL THEN
        RAISE EXCEPTION 'a closed mail kept its body';
    END IF;

    UPDATE platform.mail_outbox SET created_at = clock_timestamp() - interval '100 hours' WHERE id = given_up_id;
    SELECT * INTO outcome FROM platform.retry_outbound_mail(given_up_id, 'smtp send failed');
    IF NOT outcome.gave_up THEN
        RAISE EXCEPTION 'the old mail was not given up';
    END IF;
    IF (SELECT body FROM platform.mail_outbox WHERE id = given_up_id) IS NOT NULL THEN
        RAISE EXCEPTION 'a given-up mail kept its body';
    END IF;

    BEGIN
        UPDATE platform.mail_outbox SET body = 'put back' WHERE id = sent_id;
        RAISE EXCEPTION 'a sent mail took a body back';
    EXCEPTION
        WHEN check_violation THEN
            NULL;
    END;
END $$;

DO $$
BEGIN
    BEGIN
        INSERT INTO platform.mail_outbox (tenant, mailbox, purpose, address, subject, body)
        VALUES ('platform', 'platform', 'proof privacy', 'ops@privacy.test', 'No body', NULL);
        RAISE EXCEPTION 'an open mail was filed with no body';
    EXCEPTION
        WHEN check_violation THEN
            NULL;
    END;
END $$;

-- A store's poster cannot read the platform-wide counts.
DO $$
DECLARE
    poster text;
BEGIN
    SELECT 'poster_' || substr(tenants.schema_name, length('tenant_') + 1)
    INTO poster
    FROM platform.tenants AS tenants
    WHERE tenants.schema_name = current_schema();
    IF poster IS NULL THEN
        RAISE EXCEPTION 'the proof store is missing';
    END IF;
    EXECUTE format('SET LOCAL ROLE %I', poster);
    BEGIN
        PERFORM * FROM platform.queue_status();
        RAISE EXCEPTION 'a store read the platform queue counts';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;
    RESET ROLE;
END $$;

ROLLBACK;
