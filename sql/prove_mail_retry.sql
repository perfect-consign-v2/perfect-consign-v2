-- A mail that fails for a passing reason is tried again by platform.mail_rules:
-- each try is a new job after the next wait, the last wait repeats, the
-- platform admin is told once it has been failing past alert_after_minutes,
-- and it is given up when give_up_after_hours has passed since it was
-- written. A mail closed on purpose keeps its plain-words reason and is never
-- tried or sent again. A store's poster reaches only its own store's mail.
-- The script rolls back.

BEGIN;

UPDATE platform.mail_rules
SET retry_after_minutes = ARRAY[1, 5],
    give_up_after_hours = 72,
    alert_after_minutes = 15;

SELECT set_config(
    'proof.mail',
    platform.file_outbound_mail('platform', 'platform', 'proof retry', 'ops@retry.test', 'Retry', 'Body')::text,
    true
);

-- The first failure waits one minute, the second five, and the third five again.
DO $$
DECLARE
    mail_id uuid := current_setting('proof.mail')::uuid;
    outcome record;
    step integer;
    waits integer[] := ARRAY[1, 5, 5];
    job platform.jobs%ROWTYPE;
    mail platform.mail_outbox%ROWTYPE;
BEGIN
    FOR step IN 1..3 LOOP
        SELECT * INTO outcome FROM platform.retry_outbound_mail(mail_id, '  smtp send failed  ');
        IF outcome.gave_up OR outcome.alert THEN
            RAISE EXCEPTION 'try % gave up or alerted too soon', step;
        END IF;
        IF outcome.next_try_at < clock_timestamp() + make_interval(mins => waits[step]) - interval '5 seconds'
            OR outcome.next_try_at > clock_timestamp() + make_interval(mins => waits[step]) THEN
            RAISE EXCEPTION 'try % does not wait % minutes', step, waits[step];
        END IF;
        SELECT * INTO job
        FROM platform.jobs
        WHERE kind = 'outbound-mail'
          AND payload ->> 'mail' = mail_id::text
          AND payload ->> 'try' = step::text;
        IF NOT FOUND OR job.tenant <> 'platform' OR job.run_at <> outcome.next_try_at
            OR job.error <> 'smtp send failed' OR job.finished_at IS NOT NULL THEN
            RAISE EXCEPTION 'try % was not filed as its own job', step;
        END IF;
    END LOOP;
    SELECT * INTO mail FROM platform.mail_outbox WHERE id = mail_id;
    IF mail.tries <> 3 OR mail.first_failed_at IS NULL OR mail.last_error <> 'smtp send failed'
        OR mail.sent_at IS NOT NULL OR mail.closed_at IS NOT NULL THEN
        RAISE EXCEPTION 'the mail did not keep its tries';
    END IF;
    IF (SELECT count(*) FROM platform.jobs WHERE payload ->> 'mail' = mail_id::text) <> 4 THEN
        RAISE EXCEPTION 'the first try and three retries are not four jobs';
    END IF;
END $$;

-- A mail failing longer than alert_after_minutes asks for the platform admin.
DO $$
DECLARE
    mail_id uuid := current_setting('proof.mail')::uuid;
    outcome record;
BEGIN
    UPDATE platform.mail_outbox SET first_failed_at = clock_timestamp() - interval '16 minutes' WHERE id = mail_id;
    SELECT * INTO outcome FROM platform.retry_outbound_mail(mail_id, '');
    IF outcome.gave_up OR NOT outcome.alert THEN
        RAISE EXCEPTION 'mail failing for sixteen minutes did not ask for the platform admin';
    END IF;
    IF (SELECT last_error FROM platform.mail_outbox WHERE id = mail_id) <> 'the mail could not be sent' THEN
        RAISE EXCEPTION 'an empty error was stored as it came';
    END IF;
END $$;

-- Past give_up_after_hours the mail is closed with its reason and filed no more.
DO $$
DECLARE
    mail_id uuid := current_setting('proof.mail')::uuid;
    outcome record;
    jobs_before integer;
BEGIN
    UPDATE platform.mail_outbox SET created_at = clock_timestamp() - interval '73 hours' WHERE id = mail_id;
    SELECT count(*) INTO jobs_before FROM platform.jobs WHERE payload ->> 'mail' = mail_id::text;
    SELECT * INTO outcome FROM platform.retry_outbound_mail(mail_id, 'smtp send failed');
    IF NOT outcome.gave_up OR outcome.next_try_at IS NOT NULL THEN
        RAISE EXCEPTION 'a mail past its time was not given up';
    END IF;
    IF (SELECT closed_reason FROM platform.mail_outbox WHERE id = mail_id)
        IS DISTINCT FROM 'kept failing until the retry time ran out, not sent' THEN
        RAISE EXCEPTION 'a given-up mail does not say why';
    END IF;
    IF (SELECT count(*) FROM platform.jobs WHERE payload ->> 'mail' = mail_id::text) <> jobs_before THEN
        RAISE EXCEPTION 'a given-up mail filed another try';
    END IF;
    IF platform.mark_mail_sent(mail_id) THEN
        RAISE EXCEPTION 'a given-up mail was marked sent';
    END IF;
    IF platform.close_outbound_mail(mail_id, 'test address, not sent') THEN
        RAISE EXCEPTION 'a given-up mail was closed twice';
    END IF;
    IF EXISTS (SELECT 1 FROM platform.jobs AS job WHERE job.payload ->> 'mail' = mail_id::text AND platform.job_open(job)) THEN
        RAISE EXCEPTION 'a given-up mail still has an open job';
    END IF;
END $$;

DO $$
BEGIN
    PERFORM platform.retry_outbound_mail(current_setting('proof.mail')::uuid, 'smtp send failed');
    RAISE EXCEPTION 'a given-up mail was tried again';
EXCEPTION
    WHEN undefined_object THEN
        NULL;
END $$;

-- A mail a safety check stopped is closed with that reason and never sent.
DO $$
DECLARE
    mail_id uuid := platform.file_outbound_mail('platform', 'platform', 'proof close', 'ops@close.test', 'Close', 'Body');
BEGIN
    IF NOT platform.close_outbound_mail(mail_id, 'test address, not sent') THEN
        RAISE EXCEPTION 'a stopped mail was not closed';
    END IF;
    IF platform.mark_mail_sent(mail_id) THEN
        RAISE EXCEPTION 'a closed mail was marked sent';
    END IF;
    IF EXISTS (SELECT 1 FROM platform.job_attention('open') AS open_job WHERE open_job.id IN (
        SELECT job.id::text FROM platform.jobs AS job WHERE job.payload ->> 'mail' = mail_id::text
    )) THEN
        RAISE EXCEPTION 'a closed mail is still listed as waiting';
    END IF;
END $$;

DO $$
DECLARE
    mail_id uuid := platform.file_outbound_mail('platform', 'platform', 'proof reason', 'ops@reason.test', 'Reason', 'Body');
BEGIN
    PERFORM platform.close_outbound_mail(mail_id, 'because I said so');
    RAISE EXCEPTION 'a mail was closed with a reason that is not on the list';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
DECLARE
    mail_id uuid := platform.file_outbound_mail('platform', 'platform', 'proof both', 'ops@both.test', 'Both', 'Body');
BEGIN
    PERFORM platform.mark_mail_sent(mail_id);
    UPDATE platform.mail_outbox
    SET closed_at = clock_timestamp(), closed_reason = 'test address, not sent'
    WHERE id = mail_id;
    RAISE EXCEPTION 'a mail was both sent and closed';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

-- With no rules row there is no guessing: the retry refuses.
DO $$
DECLARE
    mail_id uuid := platform.file_outbound_mail('platform', 'platform', 'proof rules', 'ops@rules.test', 'Rules', 'Body');
BEGIN
    DELETE FROM platform.mail_rules;
    PERFORM platform.retry_outbound_mail(mail_id, 'smtp send failed');
    RAISE EXCEPTION 'a retry ran without rules';
EXCEPTION
    WHEN object_not_in_prerequisite_state THEN
        NULL;
END $$;

-- A store's poster tries again and closes only its own store's mail.
SELECT set_config('proof.slug', (SELECT slug FROM platform.tenants WHERE schema_name = current_schema()), true);
SELECT set_config(
    'proof.platform',
    platform.file_outbound_mail('platform', 'platform', 'proof platform', 'ops@platform.test', 'Platform', 'Body')::text,
    true
);

SET ROLE stall_poster;

DO $$
DECLARE
    own uuid := platform.file_outbound_mail(current_setting('proof.slug'), 'mall', 'proof poster', 'ada@poster.test', 'Own', 'Body');
    outcome record;
BEGIN
    SELECT * INTO outcome FROM platform.retry_outbound_mail(own, 'smtp send failed');
    IF outcome.gave_up THEN
        RAISE EXCEPTION 'a poster could not file its own retry';
    END IF;
    IF NOT platform.close_outbound_mail(own, 'refused by the receiving mail server, not sent') THEN
        RAISE EXCEPTION 'a poster could not close its own mail';
    END IF;
END $$;

DO $$
BEGIN
    PERFORM platform.retry_outbound_mail(current_setting('proof.platform')::uuid, 'smtp send failed');
    RAISE EXCEPTION 'a poster reached platform mail';
EXCEPTION
    WHEN undefined_object THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_outbox SET tries = 0;
    RAISE EXCEPTION 'a poster wrote the outbox directly';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

RESET ROLE;

-- The web role neither tries again nor closes mail; only the worker does.
SET ROLE stall_app;

DO $$
BEGIN
    PERFORM platform.retry_outbound_mail(current_setting('proof.platform')::uuid, 'smtp send failed');
    RAISE EXCEPTION 'the web role filed a retry';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM platform.close_outbound_mail(current_setting('proof.platform')::uuid, 'test address, not sent');
    RAISE EXCEPTION 'the web role closed a mail';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

RESET ROLE;

ROLLBACK;
