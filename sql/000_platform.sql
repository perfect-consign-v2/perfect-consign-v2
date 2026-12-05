-- The platform schema. Apply once to an empty database.
-- An existing database is not upgraded.

SET check_function_bodies = false;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_app') THEN
        CREATE ROLE pc2_app NOINHERIT NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_backup') THEN
        CREATE ROLE pc2_backup NOINHERIT LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_worker') THEN
        CREATE ROLE pc2_worker NOINHERIT NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_vendor') THEN
        CREATE ROLE pc2_vendor NOINHERIT NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
END $$;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO pc2_backup', current_database());
END $$;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO pc2_worker', current_database());
END $$;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_app') THEN
        GRANT pc2_vendor TO pc2_app;
    END IF;
    EXECUTE format('GRANT pc2_vendor TO %I', current_user);
END $$;

-- Shared role for consignor magic-link entry (not the mall poster).
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_vendor_entry') THEN
        CREATE ROLE pc2_vendor_entry NOLOGIN;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_app') THEN
        GRANT pc2_vendor_entry TO pc2_app;
    END IF;
    EXECUTE format('GRANT pc2_vendor_entry TO %I', current_user);
END $$;

-- Store signups
--
-- A public signup writes one pending row and nothing else: no store, no owner,
-- no sign-in directory entry, no reserved address. The store is built only
-- after the owner opens the emailed link, and it is built by the worker as
-- pc2_provisioner, which is not a superuser. The web request never holds
-- the superuser password.
--
-- platform.signup_rules holds the limits. A one-time proof-of-work challenge
-- makes each request cost the sender about a second of work.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_provisioner') THEN
        CREATE ROLE pc2_provisioner NOINHERIT NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
    ALTER ROLE pc2_provisioner NOCREATEROLE;
    EXECUTE format('GRANT CREATE ON DATABASE %I TO pc2_provisioner', current_database());
END;
$$;

-- The worker builds a store under SET ROLE pc2_provisioner. It does not
-- inherit the role's rights for anything else it runs.
GRANT pc2_provisioner TO pc2_worker WITH INHERIT FALSE, SET TRUE;
CREATE SCHEMA extensions;

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;

CREATE SCHEMA platform;

CREATE FUNCTION platform.add_mall_owner(mall_id uuid, owner_username text, owner_password_hash text, owner_email text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    new_id uuid;
    cleaned_username text;
    cleaned_email text;
BEGIN
    IF mall_id IS NULL THEN
        RAISE EXCEPTION 'a mall is required'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM platform.tenants WHERE id = mall_id) THEN
        RAISE EXCEPTION 'that mall was not found'
            USING ERRCODE = 'P0002';
    END IF;
    cleaned_username := lower(btrim(owner_username));
    IF cleaned_username IS NULL OR cleaned_username !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RAISE EXCEPTION 'Use a sign-in name of letters, numbers, and hyphens.'
            USING ERRCODE = '23514';
    END IF;
    IF owner_password_hash IS NULL OR owner_password_hash = '' THEN
        RAISE EXCEPTION 'a password is required'
            USING ERRCODE = '23514';
    END IF;
    cleaned_email := lower(btrim(owner_email));
    IF cleaned_email IS NULL
        OR char_length(cleaned_email) > 200
        OR cleaned_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Enter a usable email.'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM platform.owners
        WHERE tenant_id = mall_id AND username = cleaned_username
    ) THEN
        RAISE EXCEPTION 'That sign-in name is already used.'
            USING ERRCODE = '23505';
    END IF;
    INSERT INTO platform.owners (id, tenant_id, username, password_hash, email, email_verified_at)
    VALUES (uuidv7(), mall_id, cleaned_username, owner_password_hash, cleaned_email, clock_timestamp())
    RETURNING id INTO new_id;
    RETURN new_id;
END;
$_$;

-- The first owner of a store the worker is building. Only a store whose row
-- was written in this same transaction, and that has no owner yet, can take
-- one, so the builder cannot plant a sign-in in any other store.
CREATE FUNCTION platform.add_signup_owner(p_tenant uuid, p_username text, p_hash text, p_email text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    new_id uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM platform.tenants AS tenants
        WHERE tenants.id = p_tenant
          AND tenants.xmin::text::bigint = (pg_current_xact_id()::text::bigint % 4294967296)
    ) THEN
        RAISE EXCEPTION 'a store owner is added only while that store is built'
            USING ERRCODE = '42501';
    END IF;
    IF EXISTS (SELECT 1 FROM platform.owners AS owners WHERE owners.tenant_id = p_tenant) THEN
        RAISE EXCEPTION 'a new store already has an owner'
            USING ERRCODE = '42501';
    END IF;
    INSERT INTO platform.owners (id, tenant_id, username, password_hash, email, email_verified_at)
    VALUES (uuidv7(), p_tenant, p_username, p_hash, p_email, clock_timestamp())
    RETURNING id INTO new_id;
    RETURN new_id;
END;
$$;

CREATE FUNCTION platform.admins_expire_password_resets() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    UPDATE platform.admin_password_resets
    SET used_at = clock_timestamp()
    WHERE account_id = NEW.id
      AND used_at IS NULL;
    RETURN NEW;
END;
$$;

-- A poster session may only name its own store. Sessions that are not acting
-- as a store (the platform admin, the worker) are not limited by this check.
CREATE FUNCTION platform.assert_own_tenant(p_tenant uuid) RETURNS void
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    poster text;
BEGIN
    poster := nullif(current_setting('role', true), 'none');
    IF poster IS NULL OR poster = '' OR poster !~ '^poster_[0-9a-f]{32}$' THEN
        RETURN;
    END IF;
    IF p_tenant IS NULL OR p_tenant IS DISTINCT FROM platform.poster_tenant() THEN
        RAISE EXCEPTION 'a store may only reach its own records'
            USING ERRCODE = '42501';
    END IF;
END;
$_$;

-- Every platform right a store's poster role must hold. The builder checks it
-- after the store is built, because a GRANT that cannot be made only warns.
CREATE FUNCTION platform.assert_poster_grants(poster text) RETURNS void
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    missing text[] := ARRAY[]::text[];
BEGIN
    IF poster IS NULL OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = poster) THEN
        RAISE EXCEPTION 'poster role % is missing', poster
            USING ERRCODE = '42704';
    END IF;
    IF NOT has_schema_privilege(poster, 'platform', 'USAGE') THEN
        missing := array_append(missing, 'USAGE ON SCHEMA platform'::text);
    END IF;
    IF has_table_privilege(poster, 'platform.jobs', 'SELECT, INSERT, UPDATE, DELETE')
        OR has_table_privilege(poster, 'platform.mail_outbox', 'SELECT, INSERT, UPDATE, DELETE') THEN
        missing := array_append(missing, 'no direct access to platform.jobs or platform.mail_outbox'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.outbound_mail(uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.outbound_mail'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.mark_mail_sent(uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.mark_mail_sent'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.enqueue_vendor_letter(date, uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.enqueue_vendor_letter'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.file_outbound_mail(text, text, text, text, text, text)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.file_outbound_mail'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.latest_owner_backup(uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.latest_owner_backup'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.record_owner_backup(uuid, uuid, bigint, text)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.record_owner_backup'::text);
    END IF;
    IF has_function_privilege(poster, 'platform.put_sign_in_directory(text, uuid, text, uuid, text)', 'EXECUTE')
        OR has_function_privilege(poster, 'platform.clear_sign_in_directory(text, uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'no direct access to the sign-in directory'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.expire_password_resets(uuid, text, uuid)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.expire_password_resets'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.overdue_jobs(text)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON platform.overdue_jobs'::text);
    END IF;
    IF NOT has_function_privilege(poster, 'platform.store_mail_name(text)', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.mail_refusal(text, boolean, text)', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.held_mail()', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.mail_owner_only_now()', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.suppress_mail_address(text, text, text)', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.retry_outbound_mail(uuid, text)', 'EXECUTE')
        OR NOT has_function_privilege(poster, 'platform.close_outbound_mail(uuid, text)', 'EXECUTE') THEN
        missing := array_append(missing, 'EXECUTE ON the mail safety functions'::text);
    END IF;
    IF cardinality(missing) > 0 THEN
        RAISE EXCEPTION 'poster role % is missing %', poster, array_to_string(missing, ', ')
            USING ERRCODE = '42501';
    END IF;
END;
$$;

CREATE FUNCTION platform.assign_owner_backup_time() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.completed_at IS NOT NULL THEN
        RAISE EXCEPTION 'a backup time is assigned by the database'
            USING ERRCODE = '23514';
    END IF;
    NEW.completed_at := clock_timestamp();
    RETURN NEW;
END;
$$;

CREATE FUNCTION platform.clear_sign_in_directory(p_kind text, p_account_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    DELETE FROM platform.sign_in_directory
    WHERE account_kind = p_kind AND account_id = p_account_id;
END;
$$;

-- Stops trying a mail that was not sent on purpose: a safety check stopped it,
-- or the receiving server refused the address.
CREATE FUNCTION platform.close_outbound_mail(p_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    caller text;
BEGIN
    caller := platform.mail_caller_slug();
    UPDATE platform.mail_outbox AS mail
    SET closed_at = clock_timestamp(),
        closed_reason = p_reason,
        body = NULL
    WHERE mail.id = p_id
      AND mail.sent_at IS NULL
      AND mail.closed_at IS NULL
      AND (caller IS NULL OR (mail.tenant = caller AND mail.mailbox = 'mall'));
    RETURN FOUND;
END;
$$;

-- Makes a store's poster role and lets the web and worker logins switch to
-- it. It runs as the installer, so the store builder needs no CREATEROLE and
-- holds no admin option on any role. An installer that is not a superuser
-- (such as a hosted database's owner) is left by Postgres 16+ as an ADMIN-only
-- member of a role it creates, so it is given SET on the poster, as it had when
-- it made the role itself, to load and check a store's books as its poster.
CREATE FUNCTION platform.create_poster(poster text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $_$
BEGIN
    IF poster IS NULL OR poster !~ '^poster_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'a poster role name is required'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = poster) THEN
        EXECUTE format(
            'CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            poster
        );
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND rolsuper) THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT FALSE, SET TRUE', poster, current_user);
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_app') THEN
        EXECUTE format('GRANT %I TO pc2_app', poster);
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_worker') THEN
        EXECUTE format('GRANT %I TO pc2_worker', poster);
    END IF;
END;
$_$;

CREATE FUNCTION platform.enqueue_vendor_letter(letter_date date, letter_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    poster text;
    tenant_slug text;
BEGIN
    poster := nullif(current_setting('role', true), 'none');
    IF poster IS NULL OR poster = '' THEN
        RAISE EXCEPTION 'a poster role must enqueue the letter'
            USING ERRCODE = '42501';
    END IF;
    IF poster ~ '^poster_[0-9a-f]{32}$' THEN
        SELECT slug INTO tenant_slug FROM platform.tenants WHERE id = platform.poster_tenant();
    ELSE
        RAISE EXCEPTION 'a poster role must enqueue the letter'
            USING ERRCODE = '42501';
    END IF;
    IF tenant_slug IS NULL THEN
        RAISE EXCEPTION 'the mall is not a mall'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO platform.jobs (tenant, kind, payload, run_at)
    VALUES (
        tenant_slug,
        'vendor-letter',
        jsonb_build_object('date', letter_date::text, 'letter', letter_id::text),
        clock_timestamp()
    )
    ON CONFLICT (tenant, kind, (payload ->> 'letter')) WHERE ((payload ->> 'letter') IS NOT NULL) DO NOTHING;
END;
$_$;

-- A changed password or sign-in email ends every reset link still open for
-- that account: the link was mailed for the credentials that just changed.
-- A reset that is being redeemed marks its own link used before it writes
-- the new password, so only the other links end here. The functions are the
-- only writers outside the reset flow; the append-only guard still allows
-- nothing but setting used_at once.
CREATE FUNCTION platform.expire_password_resets(p_tenant uuid, p_kind text, p_account uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
BEGIN
    PERFORM platform.assert_own_tenant(p_tenant);
    IF p_kind IS DISTINCT FROM 'owner' AND p_kind IS DISTINCT FROM 'staff' THEN
        RAISE EXCEPTION 'sign-in account kind is not usable'
            USING ERRCODE = 'check_violation';
    END IF;
    UPDATE platform.password_resets
    SET used_at = clock_timestamp()
    WHERE tenant_id = p_tenant
      AND account_kind = p_kind
      AND account_id = p_account
      AND used_at IS NULL;
END;
$$;

CREATE FUNCTION platform.file_outbound_mail(p_tenant text, p_mailbox text, p_purpose text, p_address text, p_subject text, p_body text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    poster text;
    tenant_slug text;
    mail_id uuid;
    today text;
BEGIN
    IF p_mailbox IS NULL OR p_mailbox NOT IN ('mall', 'platform') THEN
        RAISE EXCEPTION 'the mailbox is not a mailbox'
            USING ERRCODE = '23514';
    END IF;
    IF p_tenant IS NULL OR p_tenant !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RAISE EXCEPTION 'the mall is not a mall'
            USING ERRCODE = '23514';
    END IF;
    poster := nullif(current_setting('role', true), 'none');
    IF p_mailbox = 'platform' THEN
        IF poster IS NOT NULL AND poster <> '' THEN
            RAISE EXCEPTION 'platform mail is not filed as a poster'
                USING ERRCODE = '42501';
        END IF;
        IF p_tenant <> 'platform' THEN
            RAISE EXCEPTION 'platform mail names platform'
                USING ERRCODE = '23514';
        END IF;
        tenant_slug := 'platform';
    ELSIF poster IS NULL OR poster = '' THEN
        tenant_slug := p_tenant;
    ELSIF poster ~ '^poster_[0-9a-f]{32}$' THEN
        SELECT slug INTO tenant_slug FROM platform.tenants WHERE id = platform.poster_tenant();
        IF tenant_slug IS NULL OR tenant_slug <> p_tenant THEN
            RAISE EXCEPTION 'a poster may only file mail for its own mall'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        RAISE EXCEPTION 'a poster role must file the mail'
            USING ERRCODE = '42501';
    END IF;
    INSERT INTO platform.mail_outbox (tenant, mailbox, purpose, address, subject, body)
    VALUES (tenant_slug, p_mailbox, p_purpose, lower(p_address), p_subject, p_body)
    RETURNING id INTO mail_id;
    today := to_char((CURRENT_TIMESTAMP AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD');
    INSERT INTO platform.jobs (tenant, kind, payload, run_at)
    VALUES (
        tenant_slug,
        'outbound-mail',
        jsonb_build_object('date', today, 'mail', mail_id::text),
        clock_timestamp()
    )
    ON CONFLICT (tenant, kind, (payload ->> 'mail'), (COALESCE(payload ->> 'try', '0'))) WHERE ((payload ->> 'mail') IS NOT NULL) DO NOTHING;
    RETURN mail_id;
END;
$_$;

CREATE FUNCTION platform.grant_poster_jobs(poster text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $_$
BEGIN
    IF poster IS NULL OR poster !~ '^[a-z_][a-z0-9_]{0,62}$' THEN
        RAISE EXCEPTION 'a poster role name is required'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = poster) THEN
        RAISE EXCEPTION 'poster role % is missing', poster
            USING ERRCODE = '42704';
    END IF;
    IF to_regclass('platform.jobs') IS NULL THEN
        RAISE EXCEPTION 'platform.jobs is missing'
            USING ERRCODE = '42P01';
    END IF;
    EXECUTE format('REVOKE ALL ON TABLE platform.jobs FROM %I', poster);
    EXECUTE format('REVOKE ALL ON TABLE platform.mail_outbox FROM %I', poster);
    EXECUTE format('GRANT EXECUTE ON FUNCTION platform.enqueue_vendor_letter(date, uuid) TO %I', poster);
    EXECUTE format('GRANT EXECUTE ON FUNCTION platform.file_outbound_mail(text, text, text, text, text, text) TO %I', poster);
END;
$_$;

-- Gives a store's poster role its platform rights. It runs as the installer,
-- which owns the platform objects, so the owner is always the grantor and a
-- store wipe's DROP OWNED takes every one of these back. The builder calls
-- it instead of holding grant options of its own.
CREATE FUNCTION platform.grant_poster_platform(poster text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $_$
BEGIN
    IF poster IS NULL OR poster !~ '^poster_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'a poster role name is required'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = poster AND NOT rolsuper AND NOT rolcanlogin AND NOT rolcreaterole AND NOT rolcreatedb
    ) THEN
        RAISE EXCEPTION 'poster role % is missing', poster
            USING ERRCODE = '42704';
    END IF;
    EXECUTE format('GRANT USAGE ON SCHEMA platform TO %I', poster);
    EXECUTE format('REVOKE ALL ON TABLE platform.jobs FROM %I', poster);
    EXECUTE format('REVOKE ALL ON TABLE platform.mail_outbox FROM %I', poster);
    EXECUTE format(
        'REVOKE ALL ON FUNCTION platform.put_sign_in_directory(text, uuid, text, uuid, text), '
        'platform.clear_sign_in_directory(text, uuid) FROM %I',
        poster
    );
    EXECUTE format(
        'GRANT EXECUTE ON FUNCTION platform.enqueue_vendor_letter(date, uuid), '
        'platform.file_outbound_mail(text, text, text, text, text, text), '
        'platform.outbound_mail(uuid), '
        'platform.mark_mail_sent(uuid), '
        'platform.latest_owner_backup(uuid), '
        'platform.record_owner_backup(uuid, uuid, bigint, text), '
        'platform.expire_password_resets(uuid, text, uuid), '
        'platform.overdue_jobs(text), '
        'platform.store_mail_name(text), '
        'platform.mail_refusal(text, boolean, text), '
        'platform.held_mail(), '
        'platform.mail_owner_only_now(), '
        'platform.suppress_mail_address(text, text, text), '
        'platform.retry_outbound_mail(uuid, text), '
        'platform.close_outbound_mail(uuid, text) TO %I',
        poster
    );
END;
$_$;

-- A guarded function is one an event trigger runs, one an append-only,
-- no-truncate, no-delete or transition trigger runs, or a piece of this path.
CREATE FUNCTION platform.guarded_function(p_function oid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $_$
    SELECT EXISTS (SELECT 1 FROM pg_event_trigger WHERE evtfoid = p_function)
        OR EXISTS (
            SELECT 1
            FROM pg_trigger
            WHERE tgfoid = p_function
              AND NOT tgisinternal
              AND tgname ~ '(_append_only|_no_truncate|_no_delete|_transition|_sealed)$'
        )
        OR EXISTS (
            SELECT 1
            FROM pg_proc
            JOIN pg_namespace ON pg_namespace.oid = pg_proc.pronamespace
            WHERE pg_proc.oid = p_function
              AND pg_namespace.nspname = 'platform'
              AND pg_proc.proname IN ('guarded_function', 'sealed_change_open', 'replace_guarded_function')
        );
$_$;

CREATE FUNCTION platform.job_attention(p_bucket text) RETURNS TABLE(id text, tenant text, kind text, run_at text, finished_at text, attempts integer, error text, subject text, recipients text, mailbox text, payload_date text, due boolean)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    job record;
    list_sql text;
    schema_name text;
    letter_id uuid;
    found_subject text;
    found_recipients text;
    found_mailbox text;
    found_date text;
BEGIN
    IF p_bucket IS NULL OR p_bucket NOT IN ('open', 'overdue', 'given_up', 'abandoned') THEN
        RAISE EXCEPTION 'the job list is not a list'
            USING ERRCODE = '22023';
    END IF;
    IF p_bucket = 'open' THEN
        list_sql := $open$
            SELECT j.id, j.tenant, j.kind, j.payload, j.run_at, j.finished_at, j.attempts, j.error
            FROM platform.jobs AS j
            WHERE j.finished_at IS NULL
              AND j.locked_at IS NULL
              AND NOT (
                  j.kind = 'outbound-mail'
                  AND EXISTS (
                      SELECT 1
                      FROM platform.mail_outbox AS mail
                      WHERE mail.id::text = j.payload ->> 'mail'
                        AND (mail.sent_at IS NOT NULL OR mail.closed_at IS NOT NULL)
                  )
              )
            ORDER BY j.run_at, j.id
        $open$;
    ELSIF p_bucket = 'overdue' THEN
        list_sql := $overdue$
            SELECT j.id, j.tenant, j.kind, j.payload, j.run_at, j.finished_at, j.attempts, j.error
            FROM platform.jobs AS j
            WHERE j.finished_at IS NULL
              AND j.locked_at IS NULL
              AND j.overdue_noticed_at IS NULL
              AND j.run_at < clock_timestamp() - interval '15 minutes'
              AND NOT (
                  j.kind = 'outbound-mail'
                  AND EXISTS (
                      SELECT 1
                      FROM platform.mail_outbox AS mail
                      WHERE mail.id::text = j.payload ->> 'mail'
                        AND (mail.sent_at IS NOT NULL OR mail.closed_at IS NOT NULL)
                  )
              )
            ORDER BY j.run_at, j.id
        $overdue$;
    ELSIF p_bucket = 'given_up' THEN
        list_sql := $given$
            SELECT j.id, j.tenant, j.kind, j.payload, j.run_at, j.finished_at, j.attempts, j.error
            FROM platform.jobs AS j
            WHERE j.finished_at IS NOT NULL
              AND j.error IS NOT NULL
              AND btrim(j.error) <> ''
              AND j.attempts >= 5
            ORDER BY j.finished_at DESC, j.id
            LIMIT 50
        $given$;
    ELSE
        list_sql := $abandoned$
            SELECT j.id, j.tenant, j.kind, j.payload, j.run_at, j.finished_at, j.attempts, j.error
            FROM platform.jobs AS j
            WHERE j.finished_at IS NOT NULL
              AND j.error IS NOT NULL
              AND btrim(j.error) <> ''
              AND j.attempts >= 5
              AND j.abandoned_noticed_at IS NULL
            ORDER BY j.finished_at, j.id
        $abandoned$;
    END IF;

    FOR job IN EXECUTE list_sql
    LOOP
        found_subject := '';
        found_recipients := '';
        found_mailbox := '';
        found_date := COALESCE(job.payload ->> 'date', '');
        schema_name := NULL;
        IF job.tenant ~ '^[a-z][a-z0-9-]{0,62}$' THEN
            SELECT tenants.schema_name INTO schema_name
            FROM platform.tenants AS tenants
            WHERE tenants.slug = job.tenant;
        END IF;
        IF schema_name IS NOT NULL AND schema_name !~ '^tenant_[0-9a-f]{32}$' THEN
            schema_name := NULL;
        END IF;
        IF job.kind = 'vendor-letter'
           AND COALESCE(job.payload ->> 'letter', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           AND schema_name IS NOT NULL
        THEN
            letter_id := (job.payload ->> 'letter')::uuid;
            EXECUTE format('SELECT subject FROM %I.vendor_letters WHERE id = $1', schema_name)
                INTO found_subject USING letter_id;
            EXECUTE format(
                'SELECT string_agg(copy.email, '', '' ORDER BY copy.email) FROM %I.vendor_letter_copies AS copy WHERE copy.letter_id = $1',
                schema_name
            ) INTO found_recipients USING letter_id;
        ELSIF job.kind = 'outbound-mail'
              AND COALESCE(job.payload ->> 'mail', '') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        THEN
            SELECT mail.subject, mail.address, mail.mailbox
            INTO found_subject, found_recipients, found_mailbox
            FROM platform.mail_outbox AS mail
            WHERE mail.id = (job.payload ->> 'mail')::uuid;
        END IF;
        id := job.id::text;
        tenant := job.tenant;
        kind := job.kind;
        run_at := job.run_at::text;
        finished_at := COALESCE(job.finished_at::text, '');
        attempts := job.attempts;
        error := COALESCE(job.error, '');
        subject := COALESCE(found_subject, '');
        recipients := COALESCE(found_recipients, '');
        mailbox := COALESCE(found_mailbox, '');
        payload_date := found_date;
        due := job.run_at <= clock_timestamp();
        RETURN NEXT;
    END LOOP;
END;
$_$;

CREATE TABLE platform.jobs (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant text NOT NULL,
    kind text NOT NULL,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    run_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    locked_by text,
    locked_at timestamp with time zone,
    finished_at timestamp with time zone,
    error text,
    overdue_noticed_at timestamp with time zone,
    abandoned_noticed_at timestamp with time zone,
    CONSTRAINT jobs_attempts_chk CHECK ((attempts >= 0)),
    CONSTRAINT jobs_kind_chk CHECK ((kind = ANY (ARRAY['assess-late-fees'::text, 'vendor-digest'::text, 'rent-reminder'::text, 'reconcile-reports'::text, 'sale-notice'::text, 'vendor-letter'::text, 'markdown-propose'::text, 'outbound-mail'::text, 'probe-ban-digest'::text, 'store-provision'::text, 'signup-reap'::text, 'sign-in-reap'::text]))),
    CONSTRAINT jobs_tenant_chk CHECK (((tenant = btrim(tenant)) AND (tenant ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

-- A job is open while no worker holds it, it has not finished, and, for a
-- letter, its mail has not gone out yet.
CREATE FUNCTION platform.job_open(job platform.jobs) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
    SELECT job.finished_at IS NULL
        AND job.locked_at IS NULL
        AND NOT (
            job.kind = 'outbound-mail'
            AND EXISTS (
                SELECT 1
                FROM platform.mail_outbox AS mail
                WHERE mail.id::text = job.payload ->> 'mail'
                  AND (mail.sent_at IS NOT NULL OR mail.closed_at IS NOT NULL)
            )
        );
$$;

CREATE FUNCTION platform.latest_owner_backup(tenant uuid) RETURNS timestamp with time zone
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform', 'pg_temp'
    AS $$
BEGIN
    PERFORM platform.assert_own_tenant(tenant);
    RETURN (SELECT max(backups.completed_at) FROM platform.owner_backups AS backups WHERE backups.tenant_id = tenant);
END;
$$;

-- True when the address ends in a reserved domain.
CREATE FUNCTION platform.mail_address_reserved(p_address text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
    SELECT EXISTS (
        SELECT 1
        FROM platform.mail_reserved_domains AS reserved
        WHERE lower(substring(btrim(p_address) FROM '@([^@]*)$')) = reserved.domain
           OR right(lower(substring(btrim(p_address) FROM '@([^@]*)$')), char_length(reserved.domain) + 1)
              = '.' || reserved.domain
    );
$_$;

-- The worker reads and marks outbound mail through these. A poster session
-- reaches only its own store's mall mail; the worker's own session (platform
-- mail and the queue) reaches all of it. Nobody else does.
CREATE FUNCTION platform.mail_caller_slug() RETURNS text
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    poster text;
    found text;
BEGIN
    poster := nullif(current_setting('role', true), 'none');
    IF poster ~ '^poster_[0-9a-f]{32}$' THEN
        SELECT tenants.slug INTO found FROM platform.tenants AS tenants WHERE tenants.id = platform.poster_tenant();
        IF found IS NULL THEN
            RAISE EXCEPTION 'a poster role must name its store'
                USING ERRCODE = '42501';
        END IF;
        RETURN found;
    ELSIF poster IS NULL OR poster = '' THEN
        IF session_user = 'pc2_worker'
            OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname = session_user AND rolsuper) THEN
            RETURN NULL;
        END IF;
    END IF;
    RAISE EXCEPTION 'outbound mail is read by the worker'
        USING ERRCODE = '42501';
END;
$_$;

-- Why a mail to this address must not be sent, in plain words, or NULL when
-- it may go. p_production is true only on the live site. A store whose mail
-- goes only to its owner (mail_owner_only) keeps each stopped mail's address
-- and subject in mail_held, so this check writes that one row.
CREATE FUNCTION platform.mail_refusal(p_address text, p_production boolean, p_subject text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    wanted text;
    caller_role text := nullif(current_setting('role', true), 'none');
    store_id uuid;
    store_slug text;
BEGIN
    IF p_address IS NULL OR p_production IS NULL THEN
        RAISE EXCEPTION 'the mail check needs an address and the site'
            USING ERRCODE = '22023';
    END IF;
    wanted := lower(btrim(p_address));
    IF platform.mail_address_reserved(wanted) THEN
        RETURN 'test address, not sent';
    END IF;
    IF EXISTS (SELECT 1 FROM platform.mail_suppressions AS kept WHERE kept.address = wanted) THEN
        RETURN 'on the do-not-send list, not sent';
    END IF;
    -- A store whose mail goes only to its owner for now: any other address is
    -- kept on the owner's list of mail that was not sent.
    IF caller_role ~ '^poster_[0-9a-f]{32}$' THEN
        SELECT tenants.id, tenants.slug INTO store_id, store_slug
        FROM platform.tenants AS tenants
        WHERE tenants.id = platform.poster_tenant();
        IF EXISTS (SELECT 1 FROM platform.mail_owner_only AS rule WHERE rule.slug = store_slug)
            AND NOT EXISTS (
                SELECT 1 FROM platform.owners AS owner
                WHERE owner.tenant_id = store_id AND lower(owner.email) = wanted
            ) THEN
            INSERT INTO platform.mail_held (tenant, address, subject)
            VALUES (store_slug, wanted, left(btrim(COALESCE(p_subject, '')), 200));
            RETURN 'only the store owner gets this store''s mail for now, not sent';
        END IF;
    END IF;
    IF NOT p_production
        AND NOT EXISTS (SELECT 1 FROM platform.mail_dev_recipients AS allowed WHERE allowed.address = wanted) THEN
        RETURN 'not on the dev recipient list, not sent';
    END IF;
    RETURN NULL;
END;
$$;

-- Whether this store's mail goes only to its owner for now. Read by the store's
-- own poster role.
CREATE FUNCTION platform.mail_owner_only_now() RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    caller_role text := nullif(current_setting('role', true), 'none');
BEGIN
    IF caller_role IS NULL OR caller_role !~ '^poster_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'the mail rule is read by the store'
            USING ERRCODE = '42501';
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM platform.mail_owner_only AS rule
        JOIN platform.tenants AS tenants ON tenants.slug = rule.slug
        WHERE tenants.id = platform.poster_tenant()
    );
END;
$_$;

-- The mail this store did not send because its mail goes only to its owner
-- for now: newest first, the last 500. Read by the store's own poster role.
CREATE FUNCTION platform.held_mail() RETURNS TABLE(address text, subject text, held_at timestamp with time zone)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    caller_role text := nullif(current_setting('role', true), 'none');
BEGIN
    IF caller_role IS NULL OR caller_role !~ '^poster_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'held mail is read by the store'
            USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
        SELECT held.address, held.subject, held.held_at
        FROM platform.mail_held AS held
        JOIN platform.tenants AS tenants ON tenants.slug = held.tenant
        WHERE tenants.id = platform.poster_tenant()
        ORDER BY held.held_at DESC, held.id DESC
        LIMIT 500;
END;
$_$;

CREATE FUNCTION platform.mark_mail_sent(p_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    caller text;
BEGIN
    caller := platform.mail_caller_slug();
    UPDATE platform.mail_outbox AS mail
    SET sent_at = clock_timestamp(),
        body = NULL
    WHERE mail.id = p_id
      AND mail.sent_at IS NULL
      AND mail.closed_at IS NULL
      AND (caller IS NULL OR (mail.tenant = caller AND mail.mailbox = 'mall'));
    RETURN FOUND;
END;
$$;

-- Applies one tenant migration to a store and records it. A sealed store
-- belongs to its owner role, so a creator that is not a superuser (a hosted
-- database's owner) takes the owner's rights for the length of this call only.
-- The migrator seals the store again in the same transaction. Only the
-- installer that owns this function may call it.
CREATE FUNCTION platform.migrate_tenant(p_schema text, p_sql text, p_file text, p_checksum text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    keeper text;
    creator text := current_user;
    lent boolean;
BEGIN
    IF p_schema IS NULL OR p_schema !~ '^tenant_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'schema name is not a tenant schema'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM platform.tenants AS tenants WHERE tenants.schema_name = p_schema)
        OR NOT EXISTS (SELECT 1 FROM pg_namespace AS ns WHERE ns.nspname = p_schema) THEN
        RAISE EXCEPTION 'tenant schema % is not a store', p_schema
            USING ERRCODE = '42704';
    END IF;
    IF p_file IS NULL OR p_file !~ '^[0-9]{3}_[a-z0-9_]+\.sql$' OR p_checksum IS NULL OR p_sql IS NULL THEN
        RAISE EXCEPTION 'a tenant migration needs its file, checksum and text'
            USING ERRCODE = '23514';
    END IF;
    keeper := 'tenant_owner_' || substr(p_schema, length('tenant_') + 1);
    lent := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = keeper)
        AND NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = creator AND rolsuper);
    IF lent THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT TRUE, SET FALSE', keeper, creator);
    END IF;
    PERFORM set_config('search_path', format('%I, pg_catalog, extensions', p_schema), true);
    EXECUTE p_sql;
    EXECUTE format('INSERT INTO %I.schema_migrations (filename, checksum) VALUES ($1, $2)', p_schema)
        USING p_file, p_checksum;
    EXECUTE format('GRANT USAGE ON SCHEMA %I TO pc2_backup', p_schema);
    EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO pc2_backup', p_schema);
    EXECUTE format('GRANT SELECT ON ALL SEQUENCES IN SCHEMA %I TO pc2_backup', p_schema);
    IF lent THEN
        EXECUTE format('REVOKE %I FROM %I', keeper, creator);
    END IF;
END;
$_$;

CREATE FUNCTION platform.outbound_mail(p_id uuid) RETURNS TABLE(id uuid, tenant text, mailbox text, purpose text, address text, subject text, body text, sent_at timestamp with time zone, closed_at timestamp with time zone)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    caller text;
BEGIN
    caller := platform.mail_caller_slug();
    RETURN QUERY
    SELECT mail.id, mail.tenant, mail.mailbox, mail.purpose, mail.address, mail.subject, mail.body, mail.sent_at,
           mail.closed_at
    FROM platform.mail_outbox AS mail
    WHERE mail.id = p_id
      AND (caller IS NULL OR (mail.tenant = caller AND mail.mailbox = 'mall'));
END;
$$;

-- Open jobs that should have run more than 15 minutes ago. A store's poster
-- counts only its own store's jobs; the worker counts any store's, or every
-- job when no store is named.
CREATE FUNCTION platform.overdue_jobs(p_tenant text) RETURNS integer
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    caller text;
    counted integer;
BEGIN
    caller := platform.mail_caller_slug();
    IF caller IS NOT NULL AND p_tenant IS DISTINCT FROM caller THEN
        RAISE EXCEPTION 'a store counts only its own jobs'
            USING ERRCODE = '42501';
    END IF;
    SELECT count(*)::integer INTO counted
    FROM platform.jobs AS job
    WHERE platform.job_open(job)
      AND job.run_at < clock_timestamp() - interval '15 minutes'
      AND (p_tenant IS NULL OR job.tenant = p_tenant);
    RETURN counted;
END;
$$;

CREATE FUNCTION platform.owners_expire_password_resets() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    PERFORM platform.expire_password_resets(NEW.tenant_id, 'owner', NEW.id);
    RETURN NEW;
END;
$$;

-- An owner and a staff member of one store never share a sign-in name: the
-- name alone picks the account at the store door and in a reset. The staff
-- side is the mirror trigger in 001. Both take the same advisory lock on the
-- store and name, so an owner and a staff row added at once cannot both pass.
CREATE FUNCTION platform.owners_refuse_staff_username() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    mall_schema text;
    taken boolean;
BEGIN
    PERFORM pg_advisory_xact_lock(87261, hashtext(NEW.tenant_id::text || ':' || lower(NEW.username)));
    SELECT tenants.schema_name INTO mall_schema
    FROM platform.tenants AS tenants
    WHERE tenants.id = NEW.tenant_id;
    IF mall_schema IS NULL OR to_regclass(format('%I.staff', mall_schema)) IS NULL THEN
        RETURN NEW;
    END IF;
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.staff WHERE lower(username) = lower($1))', mall_schema)
        INTO taken
        USING NEW.username;
    IF taken THEN
        RAISE EXCEPTION 'That sign-in name is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$_$;

CREATE FUNCTION platform.owners_sign_in_directory() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM platform.clear_sign_in_directory('owner', OLD.id);
        RETURN OLD;
    END IF;
    PERFORM platform.put_sign_in_directory(
        NEW.email,
        NEW.tenant_id,
        'owner',
        NEW.id,
        NEW.username
    );
    RETURN NEW;
END;
$$;

-- The store a poster session acts for: the tenant behind the role it switched
-- to, or NULL when the session is not acting as a store.
CREATE FUNCTION platform.poster_tenant() RETURNS uuid
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    poster text;
    found uuid;
BEGIN
    poster := nullif(current_setting('role', true), 'none');
    IF poster ~ '^poster_[0-9a-f]{32}$' THEN
        SELECT tenants.id INTO found
        FROM platform.tenants AS tenants
        WHERE tenants.schema_name = 'tenant_' || substr(poster, length('poster_') + 1);
    END IF;
    RETURN found;
END;
$_$;

CREATE FUNCTION platform.probe_ban(p_address text, p_reason text, p_agent text, p_path text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    rules platform.probe_rules%ROWTYPE;
    prior platform.probe_bans%ROWTYPE;
    now_at timestamp with time zone := clock_timestamp();
    next_strike integer;
    minutes integer;
BEGIN
    IF p_address IS NULL OR p_address !~ '^[A-Za-z0-9:./]{1,64}$' THEN
        RAISE EXCEPTION 'a probe ban needs a client address'
            USING ERRCODE = '23514';
    END IF;
    IF p_reason IS NULL OR p_reason NOT IN ('scanner', 'streak') THEN
        RAISE EXCEPTION 'a probe ban needs a known reason'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(87301, hashtext(p_address));
    SELECT * INTO rules FROM platform.probe_rules WHERE id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the probe rules are missing'
            USING ERRCODE = '23514';
    END IF;
    SELECT * INTO prior FROM platform.probe_bans WHERE client_address = p_address;
    IF FOUND AND prior.banned_until > now_at THEN
        RETURN false;
    END IF;
    IF FOUND AND prior.banned_until > now_at - make_interval(days => rules.strike_reset_days) THEN
        next_strike := prior.strikes + 1;
    ELSE
        next_strike := 1;
    END IF;
    IF p_reason = 'streak' THEN
        minutes := rules.streak_ban_minutes;
    ELSE
        minutes := rules.scanner_ban_minutes[least(next_strike, cardinality(rules.scanner_ban_minutes))];
    END IF;
    INSERT INTO platform.probe_bans (client_address, banned_at, reason, user_agent, path, strikes, banned_until)
    VALUES (
        p_address,
        now_at,
        p_reason,
        left(COALESCE(p_agent, ''), 200),
        left(COALESCE(p_path, ''), 200),
        next_strike,
        now_at + make_interval(mins => minutes)
    )
    ON CONFLICT (client_address) DO UPDATE
    SET banned_at = EXCLUDED.banned_at,
        reason = EXCLUDED.reason,
        user_agent = EXCLUDED.user_agent,
        path = EXCLUDED.path,
        strikes = EXCLUDED.strikes,
        banned_until = EXCLUDED.banned_until;
    DELETE FROM platform.probe_streaks WHERE client_address = p_address;
    RETURN true;
END;
$_$;

-- The bans that started in the day before the summary hour on p_day, in the
-- summary time zone. A lifted ban is gone and is not listed.
CREATE FUNCTION platform.probe_ban_summary(p_day date) RETURNS TABLE(address text, reason text, strikes integer, path text, banned_at text, banned_until text, time_zone text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.probe_rules%ROWTYPE;
    period_end timestamp with time zone;
BEGIN
    IF p_day IS NULL THEN
        RAISE EXCEPTION 'the ban summary needs a day'
            USING ERRCODE = '22023';
    END IF;
    SELECT * INTO rules FROM platform.probe_rules WHERE id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the probe rules are missing'
            USING ERRCODE = '23514';
    END IF;
    period_end := (p_day + make_interval(hours => rules.summary_hour)) AT TIME ZONE rules.summary_time_zone;

    RETURN QUERY
    SELECT ban.client_address,
           ban.reason,
           ban.strikes,
           ban.path,
           to_char(ban.banned_at AT TIME ZONE rules.summary_time_zone, 'YYYY-MM-DD HH24:MI'),
           to_char(ban.banned_until AT TIME ZONE rules.summary_time_zone, 'YYYY-MM-DD HH24:MI'),
           rules.summary_time_zone
    FROM platform.probe_bans AS ban
    WHERE ban.banned_at >= period_end - interval '1 day'
      AND ban.banned_at < period_end
    ORDER BY ban.banned_at, ban.client_address;
END;
$$;

-- The local day whose summary is due now, or NULL while the summary is off or
-- the summary hour has not come yet today.
CREATE FUNCTION platform.probe_ban_summary_day() RETURNS date
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.probe_rules%ROWTYPE;
    local_now timestamp without time zone;
BEGIN
    SELECT * INTO rules FROM platform.probe_rules WHERE id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the probe rules are missing'
            USING ERRCODE = '23514';
    END IF;
    IF NOT rules.summary_enabled THEN
        RETURN NULL;
    END IF;
    local_now := clock_timestamp() AT TIME ZONE rules.summary_time_zone;
    IF extract(hour FROM local_now) < rules.summary_hour THEN
        RETURN NULL;
    END IF;

    RETURN local_now::date;
END;
$$;

CREATE FUNCTION platform.probe_hit(p_address text, p_agent text, p_path text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    rules platform.probe_rules%ROWTYPE;
    now_at timestamp with time zone := clock_timestamp();
    window_start timestamp with time zone;
    hits integer;
BEGIN
    IF p_address IS NULL OR p_address !~ '^[A-Za-z0-9:./]{1,64}$' THEN
        RAISE EXCEPTION 'a probe hit needs a client address'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(87301, hashtext(p_address));
    SELECT * INTO rules FROM platform.probe_rules WHERE id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the probe rules are missing'
            USING ERRCODE = '23514';
    END IF;
    window_start := now_at - make_interval(mins => rules.window_minutes);
    DELETE FROM platform.probe_streaks WHERE window_started_at <= window_start;
    INSERT INTO platform.probe_streaks (client_address, streak, window_started_at, updated_at)
    VALUES (p_address, 1, now_at, now_at)
    ON CONFLICT (client_address) DO UPDATE
    SET streak = platform.probe_streaks.streak + 1,
        updated_at = now_at
    RETURNING streak INTO hits;
    IF hits < rules.hit_limit THEN
        RETURN false;
    END IF;

    RETURN platform.probe_ban(p_address, 'streak', p_agent, p_path);
END;
$_$;

CREATE FUNCTION platform.probe_rules_reject_zone() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    BEGIN
        PERFORM (CURRENT_TIMESTAMP AT TIME ZONE NEW.summary_time_zone);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            RAISE EXCEPTION 'the ban summary time zone is not an IANA name'
                USING ERRCODE = '23514';
    END;
    RETURN NEW;
END;
$$;

-- Duplicate co-owner username / sign-in email: plain English (ERRCODE 23505).
CREATE FUNCTION platform.put_sign_in_directory(p_email text, p_tenant_id uuid, p_kind text, p_account_id uuid, p_username text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    normalized text;
BEGIN
    IF p_email IS NULL OR btrim(p_email) = '' THEN
        DELETE FROM platform.sign_in_directory
        WHERE account_kind = p_kind AND account_id = p_account_id;
        RETURN;
    END IF;
    normalized := lower(btrim(p_email));
    IF char_length(normalized) > 200
        OR normalized !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'sign-in email is not usable'
            USING ERRCODE = 'check_violation';
    END IF;
    IF p_kind IS DISTINCT FROM 'owner' AND p_kind IS DISTINCT FROM 'staff' THEN
        RAISE EXCEPTION 'sign-in account kind is not usable'
            USING ERRCODE = 'check_violation';
    END IF;
    IF p_username IS NULL OR p_username !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RAISE EXCEPTION 'sign-in username is not usable'
            USING ERRCODE = 'check_violation';
    END IF;
    IF EXISTS (
        SELECT 1 FROM platform.sign_in_directory AS other
        WHERE lower(other.email) = normalized
          AND (other.account_kind, other.account_id) IS DISTINCT FROM (p_kind, p_account_id)
    ) THEN
        RAISE EXCEPTION 'That email is already used on another sign-in.'
            USING ERRCODE = '23505';
    END IF;
    INSERT INTO platform.sign_in_directory (email, tenant_id, account_kind, account_id, username)
    VALUES (normalized, p_tenant_id, p_kind, p_account_id, p_username)
    ON CONFLICT (account_kind, account_id) DO UPDATE
        SET email = EXCLUDED.email,
            username = EXCLUDED.username
        WHERE platform.sign_in_directory.tenant_id = EXCLUDED.tenant_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'a sign-in belongs to its own store'
            USING ERRCODE = '42501';
    END IF;
END;
$_$;

-- The two counts on Admin -> Mail worker: mail still waiting to go, and jobs
-- due now. The web login reads them here instead of reading the outbox and the
-- job queue, which hold every store's mail. A store's poster is refused.
CREATE FUNCTION platform.queue_status() RETURNS TABLE(waiting_mail integer, due_jobs integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
BEGIN
    IF nullif(current_setting('role', true), 'none') IS NOT NULL THEN
        RAISE EXCEPTION 'the queue is read by the platform, not a store'
            USING ERRCODE = '42501';
    END IF;
    SELECT count(*)::integer INTO waiting_mail
    FROM platform.mail_outbox AS mail
    WHERE mail.sent_at IS NULL
      AND mail.closed_at IS NULL;
    SELECT count(*)::integer INTO due_jobs
    FROM platform.jobs AS job
    WHERE platform.job_open(job)
      AND job.run_at <= clock_timestamp();
    RETURN NEXT;
END;
$$;

CREATE FUNCTION platform.record_owner_backup(tenant uuid, backup uuid, bytes bigint, digest text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform', 'pg_temp'
    AS $_$
BEGIN
    IF tenant IS NULL OR backup IS NULL OR bytes IS NULL OR bytes < 0
        OR digest IS NULL OR digest !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'a backup record is incomplete'
            USING ERRCODE = '23514';
    END IF;
    PERFORM platform.assert_own_tenant(tenant);
    INSERT INTO platform.owner_backups (id, tenant_id, byte_size, sha256)
    VALUES (backup, tenant, bytes, digest);
END;
$_$;

CREATE FUNCTION platform.reject_admin_append_only_guard() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    command record;
    dropped record;
BEGIN
    IF TG_EVENT = 'sql_drop' THEN
        FOR dropped IN
            SELECT object_type, object_identity
            FROM pg_event_trigger_dropped_objects()
        LOOP
            IF dropped.object_type = 'trigger'
                AND (
                    right(dropped.object_identity, length(' on platform.admin_password_resets'))
                        = ' on platform.admin_password_resets'
                    OR right(dropped.object_identity, length(' on platform.admin_audit'))
                        = ' on platform.admin_audit'
                    OR right(dropped.object_identity, length(' on platform.admin_mfa_recovery_codes'))
                        = ' on platform.admin_mfa_recovery_codes'
                    OR dropped.object_identity = 'admin_mfa_transition on platform.admins'
                ) THEN
                RAISE EXCEPTION 'append-only triggers cannot be dropped'
                    USING ERRCODE = '25006';
            END IF;
            IF dropped.object_type = 'function'
                AND dropped.object_identity IN (
                    'platform.reject_admin_password_reset_mutation()',
                    'platform.reject_admin_password_reset_truncate()',
                    'platform.reject_admin_audit_mutation()',
                    'platform.reject_admin_audit_truncate()',
                    'platform.reject_admin_append_only_guard()',
                    'platform.reject_admin_mfa_transition()',
                    'platform.reject_admin_mfa_recovery_mutation()',
                    'platform.reject_admin_mfa_recovery_truncate()'
                ) THEN
                RAISE EXCEPTION 'a guard function cannot be replaced'
                    USING ERRCODE = '25006';
            END IF;
        END LOOP;
        RETURN;
    END IF;

    FOR command IN
        SELECT command_tag, objid
        FROM pg_event_trigger_ddl_commands()
    LOOP
        IF command.command_tag = 'ALTER TABLE'
            AND command.objid IN (
                to_regclass('platform.admin_password_resets'),
                to_regclass('platform.admin_audit'),
                to_regclass('platform.admin_mfa_recovery_codes'),
                to_regclass('platform.admins')
            )
            AND EXISTS (
                SELECT 1
                FROM pg_trigger
                WHERE tgrelid = command.objid
                  AND NOT tgisinternal
                  AND (
                      tgenabled NOT IN ('O', 'A')
                      OR (
                          tgenabled <> 'A'
                          AND tgname ~ '(_append_only|_no_truncate|_no_delete|_transition)$'
                      )
                  )
            ) THEN
            RAISE EXCEPTION 'append-only triggers cannot be disabled'
                USING ERRCODE = '25006';
        END IF;
        IF command.command_tag IN ('CREATE FUNCTION', 'ALTER FUNCTION', 'ALTER ROUTINE')
            AND command.objid IN (
                'platform.reject_admin_password_reset_mutation()'::regprocedure,
                'platform.reject_admin_password_reset_truncate()'::regprocedure,
                'platform.reject_admin_audit_mutation()'::regprocedure,
                'platform.reject_admin_audit_truncate()'::regprocedure,
                'platform.reject_admin_append_only_guard()'::regprocedure,
                'platform.reject_admin_mfa_transition()'::regprocedure,
                'platform.reject_admin_mfa_recovery_mutation()'::regprocedure,
                'platform.reject_admin_mfa_recovery_truncate()'::regprocedure
            )
            AND NOT (command.command_tag = 'CREATE FUNCTION' AND platform.sealed_change_open(command.objid)) THEN
            RAISE EXCEPTION 'a guard function cannot be replaced'
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$_$;

CREATE FUNCTION platform.reject_admin_audit_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'an admin audit row cannot be updated or deleted'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_admin_audit_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'admin audit cannot be truncated'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_admin_mfa_recovery_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a recovery code cannot be removed'
            USING ERRCODE = '25006';
    END IF;
    IF OLD.used_at IS NOT NULL THEN
        RAISE EXCEPTION 'a recovery code was already used'
            USING ERRCODE = '25006';
    END IF;
    IF NEW.used_at IS NULL
        OR NEW.id IS DISTINCT FROM OLD.id
        OR NEW.admin_id IS DISTINCT FROM OLD.admin_id
        OR NEW.code_hash IS DISTINCT FROM OLD.code_hash
        OR NEW.batch_issued_at IS DISTINCT FROM OLD.batch_issued_at THEN
        RAISE EXCEPTION 'a recovery code cannot be rewritten'
            USING ERRCODE = '25006';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION platform.reject_admin_mfa_recovery_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'recovery codes cannot be truncated'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_admin_mfa_transition() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    owner name;
BEGIN
    IF NEW.mfa_secret IS NOT DISTINCT FROM OLD.mfa_secret
        AND NEW.mfa_confirmed_at IS NOT DISTINCT FROM OLD.mfa_confirmed_at
        AND NEW.mfa_last_used_step IS NOT DISTINCT FROM OLD.mfa_last_used_step THEN
        RETURN NEW;
    END IF;

    SELECT tableowner INTO owner
    FROM pg_tables
    WHERE schemaname = 'platform'
      AND tablename = 'admins';

    IF current_user = owner
        AND NEW.mfa_secret IS NULL
        AND NEW.mfa_confirmed_at IS NULL
        AND NEW.mfa_last_used_step IS NULL THEN
        RETURN NEW;
    END IF;

    IF OLD.mfa_secret IS NULL
        AND OLD.mfa_confirmed_at IS NULL
        AND OLD.mfa_last_used_step IS NULL
        AND NEW.mfa_secret IS NOT NULL
        AND NEW.mfa_confirmed_at IS NOT NULL
        AND NEW.mfa_last_used_step IS NOT NULL
        AND NEW.mfa_last_used_step >= 0 THEN
        RETURN NEW;
    END IF;

    IF NEW.mfa_secret IS NOT DISTINCT FROM OLD.mfa_secret
        AND NEW.mfa_confirmed_at IS NOT DISTINCT FROM OLD.mfa_confirmed_at
        AND OLD.mfa_last_used_step IS NOT NULL
        AND NEW.mfa_last_used_step IS NOT NULL
        AND NEW.mfa_last_used_step > OLD.mfa_last_used_step THEN
        RETURN NEW;
    END IF;

    RAISE EXCEPTION 'an admin authenticator cannot be rewritten'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_admin_password_reset_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a password reset cannot be removed'
            USING ERRCODE = '25006';
    END IF;
    IF OLD.used_at IS NOT NULL THEN
        RAISE EXCEPTION 'a password reset was already used'
            USING ERRCODE = '25006';
    END IF;
    IF NEW.used_at IS NULL
        OR NEW.id IS DISTINCT FROM OLD.id
        OR NEW.account_id IS DISTINCT FROM OLD.account_id
        OR NEW.token_hash IS DISTINCT FROM OLD.token_hash
        OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
        OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'a password reset cannot be rewritten'
            USING ERRCODE = '25006';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION platform.reject_admin_password_reset_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'password resets cannot be truncated'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_append_only_trigger_change() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    command record;
    dropped record;
BEGIN
    IF TG_EVENT = 'sql_drop' THEN
        FOR dropped IN
            SELECT schema_name, object_identity
            FROM pg_event_trigger_dropped_objects()
            WHERE object_type = 'trigger'
        LOOP
            IF dropped.schema_name ~ '^tenant_[0-9a-f]{32}$'
                OR (
                    dropped.schema_name = 'platform'
                    AND (
                        right(dropped.object_identity, length(' on platform.owner_backups'))
                            = ' on platform.owner_backups'
                        OR right(dropped.object_identity, length(' on platform.guarded_function_changes'))
                            = ' on platform.guarded_function_changes'
                    )
                )
            THEN
                RAISE EXCEPTION 'append-only triggers cannot be dropped'
                    USING ERRCODE = '25006';
            END IF;
        END LOOP;
        RETURN;
    END IF;

    FOR command IN
        SELECT schema_name, command_tag, objid
        FROM pg_event_trigger_ddl_commands()
    LOOP
        IF command.command_tag <> 'ALTER TABLE' THEN
            CONTINUE;
        END IF;
        IF command.schema_name ~ '^tenant_[0-9a-f]{32}$' THEN
            NULL;
        ELSIF command.schema_name = 'platform'
            AND command.objid IN (
                to_regclass('platform.owner_backups'),
                to_regclass('platform.guarded_function_changes')
            ) THEN
            NULL;
        ELSE
            CONTINUE;
        END IF;
        IF EXISTS (
            SELECT 1
            FROM pg_trigger
            WHERE tgrelid = command.objid
              AND NOT tgisinternal
              AND (
                  tgenabled NOT IN ('O', 'A')
                  OR (
                      tgenabled <> 'A'
                      AND tgname ~ '(_append_only|_no_truncate|_no_delete|_transition|_sealed)$'
                  )
              )
        ) THEN
            RAISE EXCEPTION 'append-only triggers cannot be disabled'
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$_$;

CREATE FUNCTION platform.reject_email_change_guard() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    command record;
    dropped record;
BEGIN
    IF TG_EVENT = 'sql_drop' THEN
        FOR dropped IN
            SELECT object_type, object_identity
            FROM pg_event_trigger_dropped_objects()
        LOOP
            IF dropped.object_type = 'trigger'
                AND right(dropped.object_identity, length(' on platform.email_changes'))
                    = ' on platform.email_changes' THEN
                RAISE EXCEPTION 'append-only triggers cannot be dropped'
                    USING ERRCODE = '25006';
            END IF;
            IF dropped.object_type = 'function'
                AND dropped.object_identity IN (
                    'platform.reject_email_change_mutation()',
                    'platform.reject_email_change_truncate()',
                    'platform.reject_email_change_guard()'
                ) THEN
                RAISE EXCEPTION 'a guard function cannot be replaced'
                    USING ERRCODE = '25006';
            END IF;
        END LOOP;
        RETURN;
    END IF;

    FOR command IN
        SELECT command_tag, objid
        FROM pg_event_trigger_ddl_commands()
    LOOP
        IF command.command_tag = 'ALTER TABLE'
            AND command.objid IS NOT DISTINCT FROM to_regclass('platform.email_changes')
            AND EXISTS (
                SELECT 1
                FROM pg_trigger
                WHERE tgrelid = command.objid
                  AND NOT tgisinternal
                  AND (
                      tgenabled NOT IN ('O', 'A')
                      OR (
                          tgenabled <> 'A'
                          AND tgname ~ '(_append_only|_no_truncate|_no_delete)$'
                      )
                  )
            ) THEN
            RAISE EXCEPTION 'append-only triggers cannot be disabled'
                USING ERRCODE = '25006';
        END IF;
        IF command.command_tag IN ('CREATE FUNCTION', 'ALTER FUNCTION', 'ALTER ROUTINE')
            AND command.objid IN (
                'platform.reject_email_change_mutation()'::regprocedure,
                'platform.reject_email_change_truncate()'::regprocedure,
                'platform.reject_email_change_guard()'::regprocedure
            )
            AND NOT (command.command_tag = 'CREATE FUNCTION' AND platform.sealed_change_open(command.objid)) THEN
            RAISE EXCEPTION 'a guard function cannot be replaced'
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$_$;

CREATE FUNCTION platform.reject_email_change_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'an email change cannot be removed'
            USING ERRCODE = '25006';
    END IF;
    IF OLD.used_at IS NOT NULL THEN
        RAISE EXCEPTION 'an email change was already used'
            USING ERRCODE = '25006';
    END IF;
    IF NEW.used_at IS NULL
        OR NEW.id IS DISTINCT FROM OLD.id
        OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
        OR NEW.account_kind IS DISTINCT FROM OLD.account_kind
        OR NEW.account_id IS DISTINCT FROM OLD.account_id
        OR NEW.new_email IS DISTINCT FROM OLD.new_email
        OR NEW.token_hash IS DISTINCT FROM OLD.token_hash
        OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
        OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'an email change cannot be rewritten'
            USING ERRCODE = '25006';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION platform.reject_email_change_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'email changes cannot be truncated'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_guard_function_again() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    command record;
BEGIN
    FOR command IN
        SELECT objid, command_tag
        FROM pg_event_trigger_ddl_commands()
    LOOP
        IF command.command_tag <> 'CREATE FUNCTION' OR command.objid IS NULL THEN
            CONTINUE;
        END IF;
        IF platform.guarded_function(command.objid)
            AND NOT platform.sealed_change_open(command.objid) THEN
            RAISE EXCEPTION 'a guard function cannot be replaced'
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$$;

CREATE FUNCTION platform.reject_guard_function_replace() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    command record;
BEGIN
    FOR command IN
        SELECT objid, command_tag
        FROM pg_event_trigger_ddl_commands()
    LOOP
        IF command.command_tag <> 'CREATE FUNCTION' OR command.objid IS NULL THEN
            CONTINUE;
        END IF;
        IF platform.guarded_function(command.objid)
            AND NOT platform.sealed_change_open(command.objid) THEN
            RAISE EXCEPTION 'a guard function cannot be replaced'
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$$;

CREATE FUNCTION platform.reject_guarded_function_change_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a guarded function change cannot be updated or deleted'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_guarded_function_change_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'guarded function changes cannot be truncated'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_owner_backup_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a backup record cannot be updated or deleted'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_owner_backup_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'table % is append-only and cannot be truncated', TG_TABLE_NAME
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION platform.reject_password_reset_guard() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $_$
    DECLARE
        command record;
        dropped record;
    BEGIN
        IF TG_EVENT = 'sql_drop' THEN
            FOR dropped IN
                SELECT object_type, object_identity
                FROM pg_event_trigger_dropped_objects()
            LOOP
                IF dropped.object_type = 'trigger'
                    AND right(dropped.object_identity, length(' on platform.password_resets'))
                        = ' on platform.password_resets' THEN
                    RAISE EXCEPTION 'append-only triggers cannot be dropped'
                        USING ERRCODE = '25006';
                END IF;
                IF dropped.object_type = 'function'
                    AND dropped.object_identity IN (
                        'platform.reject_password_reset_mutation()',
                        'platform.reject_password_reset_truncate()',
                        'platform.reject_password_reset_guard()'
                    ) THEN
                    RAISE EXCEPTION 'a guard function cannot be replaced'
                        USING ERRCODE = '25006';
                END IF;
            END LOOP;
            RETURN;
        END IF;

        FOR command IN
            SELECT command_tag, objid
            FROM pg_event_trigger_ddl_commands()
        LOOP
            IF command.command_tag = 'ALTER TABLE'
                AND command.objid IS NOT DISTINCT FROM to_regclass('platform.password_resets')
                AND EXISTS (
                    SELECT 1
                    FROM pg_trigger
                    WHERE tgrelid = command.objid
                      AND NOT tgisinternal
                      AND (
                          tgenabled NOT IN ('O', 'A')
                          OR (
                              tgenabled <> 'A'
                              AND tgname ~ '(_append_only|_no_truncate|_no_delete)$'
                          )
                      )
                ) THEN
                RAISE EXCEPTION 'append-only triggers cannot be disabled'
                    USING ERRCODE = '25006';
            END IF;
            IF command.command_tag IN ('CREATE FUNCTION', 'ALTER FUNCTION', 'ALTER ROUTINE')
                AND command.objid IN (
                    'platform.reject_password_reset_mutation()'::regprocedure,
                    'platform.reject_password_reset_truncate()'::regprocedure,
                    'platform.reject_password_reset_guard()'::regprocedure
                )
                AND NOT (command.command_tag = 'CREATE FUNCTION' AND platform.sealed_change_open(command.objid)) THEN
                RAISE EXCEPTION 'a guard function cannot be replaced'
                    USING ERRCODE = '25006';
            END IF;
        END LOOP;
    END;
    $_$;

CREATE FUNCTION platform.reject_password_reset_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
    BEGIN
        IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'a password reset cannot be removed'
                USING ERRCODE = '25006';
        END IF;
        IF OLD.used_at IS NOT NULL THEN
            RAISE EXCEPTION 'a password reset was already used'
                USING ERRCODE = '25006';
        END IF;
        IF NEW.used_at IS NULL
            OR NEW.id IS DISTINCT FROM OLD.id
            OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
            OR NEW.account_kind IS DISTINCT FROM OLD.account_kind
            OR NEW.account_id IS DISTINCT FROM OLD.account_id
            OR NEW.token_hash IS DISTINCT FROM OLD.token_hash
            OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
            OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
            RAISE EXCEPTION 'a password reset cannot be rewritten'
                USING ERRCODE = '25006';
        END IF;

        RETURN NEW;
    END;
    $$;

CREATE FUNCTION platform.reject_password_reset_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
    BEGIN
        RAISE EXCEPTION 'password resets cannot be truncated'
            USING ERRCODE = '25006';
    END;
    $$;

-- A store's triggers keep their names and nothing rewrites its statements: a
-- renamed guard trigger would fall out of the name match above, and a rule
-- could turn a refused UPDATE or DELETE into something else.
CREATE FUNCTION platform.reject_tenant_trigger_rename_or_rule() RETURNS event_trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    command record;
BEGIN
    -- Triggers and rules are not schema objects, so the schema is the one of
    -- the table they hang on.
    FOR command IN
        SELECT ddl.command_tag, namespace.nspname
        FROM pg_event_trigger_ddl_commands() AS ddl
        LEFT JOIN pg_trigger AS trig
            ON ddl.classid = 'pg_trigger'::regclass AND trig.oid = ddl.objid
        LEFT JOIN pg_rewrite AS rewrite
            ON ddl.classid = 'pg_rewrite'::regclass AND rewrite.oid = ddl.objid
        LEFT JOIN pg_class AS relation
            ON relation.oid = COALESCE(trig.tgrelid, rewrite.ev_class)
        LEFT JOIN pg_namespace AS namespace
            ON namespace.oid = relation.relnamespace
    LOOP
        IF command.nspname ~ '^tenant_[0-9a-f]{32}$' THEN
            RAISE EXCEPTION '% is refused in a store''s books', command.command_tag
                USING ERRCODE = '25006';
        END IF;
    END LOOP;
END;
$_$;

CREATE FUNCTION platform.remove_mall_owner(mall_id uuid, owner_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    owner_count integer;
BEGIN
    IF mall_id IS NULL OR owner_id IS NULL THEN
        RAISE EXCEPTION 'Choose an owner.'
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*)::integer INTO owner_count
    FROM platform.owners
    WHERE tenant_id = mall_id;
    IF owner_count < 2 THEN
        RAISE EXCEPTION 'Keep at least one owner on the mall.'
            USING ERRCODE = 'P0001';
    END IF;
    DELETE FROM platform.owners
    WHERE id = owner_id AND tenant_id = mall_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Choose an owner.'
            USING ERRCODE = 'P0002';
    END IF;
END;
$$;

CREATE FUNCTION platform.replace_guarded_function(p_name text, p_definition text, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    target regprocedure;
    old_body text;
    header text;
    kept text[];
    migration text := COALESCE(current_setting('pc2.migration', true), '');
BEGIN
    IF migration !~ '^[0-9]{3}_[a-z0-9_]+\.sql$' THEN
        RAISE EXCEPTION 'a guarded function changes only inside a migration'
            USING ERRCODE = '42501';
    END IF;
    IF p_reason IS NULL OR char_length(btrim(p_reason)) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'a guarded function change needs a reason of 10 to 500 characters'
            USING ERRCODE = '22023';
    END IF;
    IF p_definition IS NULL OR btrim(p_definition) = '' THEN
        RAISE EXCEPTION 'a guarded function change needs the new body'
            USING ERRCODE = '22023';
    END IF;
    IF p_name IS NULL OR p_name !~ '^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*\(' THEN
        RAISE EXCEPTION 'name the guarded function with its schema and arguments'
            USING ERRCODE = '22023';
    END IF;
    target := to_regprocedure(p_name);
    IF target IS NULL THEN
        RAISE EXCEPTION 'that function does not exist'
            USING ERRCODE = '42883';
    END IF;
    IF target::oid IN (
        'platform.guarded_function(oid)'::regprocedure::oid,
        'platform.sealed_change_open(oid)'::regprocedure::oid,
        'platform.replace_guarded_function(text, text, text)'::regprocedure::oid
    ) THEN
        RAISE EXCEPTION 'the sealed change path cannot change itself'
            USING ERRCODE = '25006';
    END IF;
    IF NOT platform.guarded_function(target) THEN
        RAISE EXCEPTION 'that function is not guarded'
            USING ERRCODE = '22023';
    END IF;

    -- The new body keeps every exception the old one raises.
    SELECT prosrc INTO old_body FROM pg_proc WHERE oid = target;
    IF strpos(old_body, '''25006''') = 0 THEN
        RAISE EXCEPTION 'that function raises no append-only exception to keep'
            USING ERRCODE = '22023';
    END IF;
    IF strpos(p_definition, '''25006''') = 0 THEN
        RAISE EXCEPTION 'the new body drops the append-only exception'
            USING ERRCODE = '25006';
    END IF;
    FOR kept IN
        SELECT regexp_matches(old_body, 'RAISE\s+EXCEPTION\s+(''(?:[^'']|'''')*'')', 'gi')
    LOOP
        IF strpos(p_definition, kept[1]) = 0 THEN
            RAISE EXCEPTION 'the new body drops the exception %', kept[1]
                USING ERRCODE = '25006';
        END IF;
    END LOOP;

    -- The signature, language and settings come from the catalog, so exactly
    -- this one function is replaced.
    header := substring(pg_get_functiondef(target) FROM '^(CREATE OR REPLACE FUNCTION .*?)\nAS \$');
    IF header IS NULL THEN
        RAISE EXCEPTION 'that function cannot be rebuilt from the catalog'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO platform.guarded_function_changes (
        function_oid, function_name, old_sha256, new_sha256, reason, migration
    )
    VALUES (
        target,
        target::text,
        encode(sha256(convert_to(old_body, 'UTF8')), 'hex'),
        encode(sha256(convert_to(p_definition, 'UTF8')), 'hex'),
        btrim(p_reason),
        migration
    );
    PERFORM set_config('platform.sealed_change', target::oid::text, true);
    EXECUTE header || E'\nAS ' || quote_literal(p_definition);
    PERFORM set_config('platform.sealed_change', '', true);

    IF (SELECT prosrc FROM pg_proc WHERE oid = target) IS DISTINCT FROM p_definition THEN
        RAISE EXCEPTION 'the guarded function was not replaced'
            USING ERRCODE = '25006';
    END IF;
END;
$_$;

-- Records a try that failed for a passing reason (the mail server could not be
-- reached, timed out, or said to try later). Files the next try by
-- platform.mail_rules, or gives the mail up once its time has run out.
-- alert is true once mail has been failing longer than alert_after_minutes.
CREATE FUNCTION platform.retry_outbound_mail(p_id uuid, p_error text) RETURNS TABLE(gave_up boolean, alert boolean, next_try_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    caller text;
    rules platform.mail_rules%ROWTYPE;
    mail platform.mail_outbox%ROWTYPE;
    now_at timestamp with time zone := clock_timestamp();
    wait_minutes integer;
BEGIN
    caller := platform.mail_caller_slug();
    SELECT * INTO rules FROM platform.mail_rules AS found_rules WHERE found_rules.id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the mail rules are missing'
            USING ERRCODE = '55000';
    END IF;
    SELECT * INTO mail
    FROM platform.mail_outbox AS outbox
    WHERE outbox.id = p_id
      AND outbox.sent_at IS NULL
      AND outbox.closed_at IS NULL
      AND (caller IS NULL OR (outbox.tenant = caller AND outbox.mailbox = 'mall'))
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the mail is missing'
            USING ERRCODE = '42704';
    END IF;
    mail.tries := mail.tries + 1;
    mail.first_failed_at := COALESCE(mail.first_failed_at, now_at);
    mail.last_error := left(COALESCE(nullif(btrim(p_error), ''), 'the mail could not be sent'), 500);
    gave_up := now_at >= mail.created_at + make_interval(hours => rules.give_up_after_hours);
    alert := now_at >= mail.first_failed_at + make_interval(mins => rules.alert_after_minutes);
    IF gave_up THEN
        UPDATE platform.mail_outbox AS outbox
        SET tries = mail.tries,
            first_failed_at = mail.first_failed_at,
            last_error = mail.last_error,
            closed_at = now_at,
            closed_reason = 'kept failing until the retry time ran out, not sent',
            body = NULL
        WHERE outbox.id = mail.id;
        next_try_at := NULL;
        RETURN NEXT;
        RETURN;
    END IF;
    wait_minutes := rules.retry_after_minutes[least(mail.tries, cardinality(rules.retry_after_minutes))];
    next_try_at := now_at + make_interval(mins => wait_minutes);
    UPDATE platform.mail_outbox AS outbox
    SET tries = mail.tries,
        first_failed_at = mail.first_failed_at,
        last_error = mail.last_error
    WHERE outbox.id = mail.id;
    INSERT INTO platform.jobs (tenant, kind, payload, run_at, error)
    VALUES (
        mail.tenant,
        'outbound-mail',
        jsonb_build_object(
            'date', to_char((now_at AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD'),
            'mail', mail.id::text,
            'try', mail.tries::text
        ),
        next_try_at,
        mail.last_error
    )
    ON CONFLICT (tenant, kind, (payload ->> 'mail'), (COALESCE(payload ->> 'try', '0'))) WHERE ((payload ->> 'mail') IS NOT NULL) DO NOTHING;
    RETURN NEXT;
END;
$$;

-- Tenant isolation
--
-- Every store's schema, tables, views, sequences, types and functions belong
-- to tenant_owner_<hex>: a role that cannot log in and that no login, the
-- store builder included, can become or act as. Its only allowed member is the
-- role that created it, and only as the ADMIN member Postgres 16+ adds when a
-- role that is not a superuser (such as a hosted database's owner) creates a
-- role, with SET and INHERIT off. So no product login can ALTER,
-- DROP, rename or replace anything in a store's books, and a store's SECURITY
-- DEFINER functions run as that store's owner, never as the superuser that
-- installed it or the worker that built it. platform.seal_tenant hands a
-- freshly built or migrated schema to its owner and puts its grants in their
-- final shape: functions are executable by the store's poster only, the
-- backup login only reads tables, and nobody but the owner may TRUNCATE,
-- add triggers, or reference a store table. A creator that is not a
-- superuser cannot hand objects to a role it cannot act as, so for the length
-- of this call it lends itself SET and INHERIT on the owner (and the owner
-- CREATE on the database, for the schema move) and takes both back before it
-- returns.
CREATE FUNCTION platform.seal_tenant(p_schema text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    keeper text;
    poster text;
    tenant_slug text;
    namespace oid;
    relation record;
    routine regprocedure;
    kind record;
    creator text := current_user;
    lent boolean;
    reading record;
BEGIN
    IF p_schema IS NULL OR p_schema !~ '^tenant_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'schema name is not a tenant schema'
            USING ERRCODE = '23514';
    END IF;
    SELECT tenants.slug INTO tenant_slug
    FROM platform.tenants AS tenants
    WHERE tenants.schema_name = p_schema;
    SELECT ns.oid INTO namespace FROM pg_namespace AS ns WHERE ns.nspname = p_schema;
    IF tenant_slug IS NULL OR namespace IS NULL THEN
        RAISE EXCEPTION 'tenant schema % is not a store', p_schema
            USING ERRCODE = '42704';
    END IF;
    keeper := 'tenant_owner_' || substr(p_schema, length('tenant_') + 1);
    poster := 'poster_' || substr(p_schema, length('tenant_') + 1);
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = poster) THEN
        RAISE EXCEPTION 'poster role % is missing', poster
            USING ERRCODE = '42704';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = keeper) THEN
        EXECUTE format(
            'CREATE ROLE %I NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            keeper
        );
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_auth_members AS membership
        JOIN pg_roles AS granted ON granted.oid = membership.roleid
        JOIN pg_roles AS holder ON holder.oid = membership.member
        WHERE granted.rolname = keeper
          AND (holder.rolname <> creator OR membership.set_option OR membership.inherit_option)
    ) THEN
        RAISE EXCEPTION 'store owner role % has members', keeper
            USING ERRCODE = '42501';
    END IF;
    lent := NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = creator AND rolsuper);
    IF lent THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT TRUE, SET TRUE', keeper, creator);
        EXECUTE format('GRANT CREATE ON DATABASE %I TO %I', current_database(), keeper);
    END IF;

    EXECUTE format('ALTER SCHEMA %I OWNER TO %I', p_schema, keeper);
    IF lent THEN
        EXECUTE format('REVOKE CREATE ON DATABASE %I FROM %I', current_database(), keeper);
    END IF;
    FOR relation IN
        SELECT class.oid::regclass AS name, class.relkind
        FROM pg_class AS class
        WHERE class.relnamespace = namespace
          AND class.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
          AND NOT (
              class.relkind = 'S'
              AND EXISTS (
                  SELECT 1 FROM pg_depend AS dep
                  WHERE dep.classid = 'pg_class'::regclass
                    AND dep.objid = class.oid
                    AND dep.deptype IN ('a', 'i')
              )
          )
    LOOP
        EXECUTE format(
            'ALTER %s %s OWNER TO %I',
            CASE relation.relkind
                WHEN 'S' THEN 'SEQUENCE'
                WHEN 'v' THEN 'VIEW'
                WHEN 'm' THEN 'MATERIALIZED VIEW'
                WHEN 'f' THEN 'FOREIGN TABLE'
                ELSE 'TABLE'
            END,
            relation.name,
            keeper
        );
    END LOOP;
    FOR routine IN
        SELECT proc.oid::regprocedure FROM pg_proc AS proc WHERE proc.pronamespace = namespace
    LOOP
        EXECUTE format('ALTER ROUTINE %s OWNER TO %I', routine, keeper);
    END LOOP;
    FOR kind IN
        SELECT type_row.oid::regtype AS name, type_row.typtype
        FROM pg_type AS type_row
        LEFT JOIN pg_class AS class ON class.oid = type_row.typrelid
        WHERE type_row.typnamespace = namespace
          AND type_row.typelem = 0
          AND (type_row.typtype IN ('d', 'e', 'r') OR (type_row.typtype = 'c' AND class.relkind = 'c'))
    LOOP
        EXECUTE format(
            'ALTER %s %s OWNER TO %I',
            CASE WHEN kind.typtype = 'd' THEN 'DOMAIN' ELSE 'TYPE' END,
            kind.name,
            keeper
        );
    END LOOP;

    EXECUTE format('REVOKE ALL ON SCHEMA %I FROM PUBLIC', p_schema);
    -- The poster keeps exactly what the tenant script left open to everyone.
    -- A function the script closed (an owner-only one such as the write-off
    -- check) stays closed to the poster too.
    FOR routine IN
        SELECT proc.oid::regprocedure
        FROM pg_proc AS proc
        WHERE proc.pronamespace = namespace
          AND EXISTS (
              SELECT 1
              FROM aclexplode(COALESCE(proc.proacl, acldefault('f', proc.proowner))) AS granted
              WHERE granted.grantee = 0 AND granted.privilege_type = 'EXECUTE'
          )
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO %I', routine, poster);
    END LOOP;
    EXECUTE format('REVOKE ALL ON ALL FUNCTIONS IN SCHEMA %I FROM PUBLIC', p_schema);
    EXECUTE format('REVOKE ALL ON ALL FUNCTIONS IN SCHEMA %I FROM pc2_backup', p_schema);
    EXECUTE format('REVOKE TRUNCATE, TRIGGER, REFERENCES ON ALL TABLES IN SCHEMA %I FROM %I', p_schema, poster);
    EXECUTE format(
        'REVOKE INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER, REFERENCES ON ALL TABLES IN SCHEMA %I FROM pc2_backup',
        p_schema
    );
    EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA %I FROM PUBLIC', p_schema);
    EXECUTE format('REVOKE ALL ON ALL SEQUENCES IN SCHEMA %I FROM PUBLIC', p_schema);

    -- What the store's own SECURITY DEFINER functions read on the platform.
    EXECUTE format('GRANT USAGE ON SCHEMA platform TO %I', keeper);
    EXECUTE format('GRANT SELECT (id, slug, schema_name) ON TABLE platform.tenants TO %I', keeper);
    EXECUTE format('GRANT SELECT (id, tenant_id, username) ON TABLE platform.owners TO %I', keeper);
    EXECUTE format('GRANT SELECT (id, email) ON TABLE platform.admins TO %I', keeper);
    EXECUTE format(
        'GRANT EXECUTE ON FUNCTION platform.put_sign_in_directory(text, uuid, text, uuid, text), '
        'platform.clear_sign_in_directory(text, uuid), '
        'platform.expire_password_resets(uuid, text, uuid) TO %I',
        keeper
    );
    -- What the platform's own SECURITY DEFINER functions read in the store: a
    -- staff sign-in name an owner may not take, and a vendor letter's subject
    -- and copies; and what the migrator reads to see
    -- that the store is current. A superuser creator needs no grant; any other
    -- creator, which owns those functions, may read these columns and nothing
    -- else in the store.
    IF lent THEN
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', p_schema, creator);
        FOR reading IN
            SELECT reads.table_name, reads.column_names
            FROM (VALUES
                ('staff', 'username'),
                ('vendor_letters', 'id, subject'),
                ('vendor_letter_copies', 'letter_id, email'),
                ('schema_migrations', 'filename, checksum')
            ) AS reads(table_name, column_names)
            WHERE to_regclass(format('%I.%I', p_schema, reads.table_name)) IS NOT NULL
        LOOP
            EXECUTE format(
                'GRANT SELECT (%s) ON TABLE %I.%I TO %I',
                reading.column_names, p_schema, reading.table_name, creator
            );
        END LOOP;
        EXECUTE format('REVOKE %I FROM %I', keeper, creator);
    END IF;
END;
$_$;

CREATE FUNCTION platform.sealed_change_open(p_function oid) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF p_function IS NULL
        OR COALESCE(current_setting('platform.sealed_change', true), '') <> p_function::text THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM platform.guarded_function_changes
        WHERE function_oid = p_function
          AND xact = pg_current_xact_id()
    );
END;
$$;

-- The account an attempt is about. A known store account is its store and
-- sign-in name, whichever door it came through.
CREATE FUNCTION platform.sign_in_account(p_door text, p_email text, p_tenant uuid, p_username text) RETURNS text
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    v_email text := lower(btrim(coalesce(p_email, '')));
BEGIN
    IF p_door = 'admin' AND v_email <> '' AND p_tenant IS NULL AND p_username IS NULL THEN
        RETURN 'admin:' || v_email;
    END IF;
    IF p_door = 'store' AND p_tenant IS NOT NULL AND p_username ~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN 'store:' || p_tenant::text || ':' || p_username;
    END IF;
    IF p_door = 'store' AND p_tenant IS NULL AND p_username IS NULL AND v_email <> '' THEN
        RETURN 'email:' || v_email;
    END IF;
    RAISE EXCEPTION 'the sign-in account is not an account'
        USING ERRCODE = '22023';
END;
$_$;

-- Starts one attempt: takes the account and address locks for the rest of
-- the transaction and applies the limits. A refused attempt is recorded here
-- and the verdict names the limit. An open attempt must be finished with
-- sign_in_finish in the same transaction. alerted is true once per window,
-- on the first attempt the account-wide limit refuses.
CREATE FUNCTION platform.sign_in_begin(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text) RETURNS TABLE(verdict text, trusted boolean, alerted boolean)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    rules platform.sign_in_rules%ROWTYPE;
    v_key text := platform.sign_in_account(p_door, p_email, p_tenant, p_username);
    v_address text := left(coalesce(p_address, ''), 64);
    window_start timestamptz;
    counted_from timestamptz;
    last_ok timestamptz;
    pair_failures integer;
    address_failures integer;
    account_failures integer;
BEGIN
    SELECT * INTO STRICT rules FROM platform.sign_in_rules;
    PERFORM pg_advisory_xact_lock(87241, hashtext(v_key));
    PERFORM pg_advisory_xact_lock(87242, hashtext(v_address));
    window_start := clock_timestamp() - make_interval(mins => rules.window_minutes);
    SELECT max(a.attempted_at) INTO last_ok
    FROM platform.sign_in_attempts AS a
    WHERE a.account_key = v_key
      AND a.outcome = ANY (ARRAY['ok', 'password_reset'])
      AND a.attempted_at > window_start;
    counted_from := greatest(window_start, coalesce(last_ok, window_start));
    trusted := p_device_hash ~ '^[0-9a-f]{64}$' AND EXISTS (
        SELECT 1 FROM platform.sign_in_devices AS d
        WHERE d.account_key = v_key
          AND d.token_hash = p_device_hash
          AND d.last_seen_at > clock_timestamp() - make_interval(days => rules.device_days)
    );
    trusted := coalesce(trusted, false);
    SELECT count(*) INTO pair_failures
    FROM platform.sign_in_attempts AS a
    WHERE a.account_key = v_key
      AND a.client_address = v_address
      AND a.outcome = ANY (ARRAY['wrong_password', 'unknown_email'])
      AND a.attempted_at > counted_from;
    SELECT count(*) INTO address_failures
    FROM platform.sign_in_attempts AS a
    WHERE a.client_address = v_address
      AND a.outcome = ANY (ARRAY['wrong_password', 'unknown_email'])
      AND a.attempted_at > window_start;
    SELECT count(*) INTO account_failures
    FROM platform.sign_in_attempts AS a
    WHERE a.account_key = v_key
      AND a.outcome = ANY (ARRAY['wrong_password', 'unknown_email'])
      AND a.attempted_at > counted_from;
    verdict := CASE
        WHEN pair_failures >= rules.pair_limit THEN 'locked_pair'
        WHEN address_failures >= rules.address_limit THEN 'locked_address'
        WHEN account_failures >= rules.email_soft_limit AND NOT trusted THEN 'locked_email'
        ELSE 'open'
    END;
    alerted := false;
    IF verdict = 'locked_email' AND v_key !~ '^email:' THEN
        alerted := NOT EXISTS (
            SELECT 1 FROM platform.sign_in_attempts AS a
            WHERE a.account_key = v_key
              AND a.alerted
              AND a.attempted_at > window_start
        );
    END IF;
    IF verdict = 'open' THEN
        PERFORM set_config('platform.sign_in_open', v_key || '|' || v_address, true);
    ELSE
        PERFORM set_config('platform.sign_in_open', '', true);
        INSERT INTO platform.sign_in_attempts (
            door, account_key, email_tried, tenant_id, username, client_address, user_agent,
            outcome, trusted_device, alerted
        ) VALUES (
            p_door, v_key, left(lower(btrim(p_email)), 200), p_tenant, p_username, v_address,
            left(coalesce(p_user_agent, ''), 300), verdict, trusted, alerted
        );
    END IF;
    RETURN NEXT;
END;
$_$;

-- Forgets one device of an account. Returns false when it is not that
-- account's device.
CREATE FUNCTION platform.sign_in_device_forget(p_tenant uuid, p_username text, p_device uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
BEGIN
    DELETE FROM platform.sign_in_devices AS d
    WHERE d.id = p_device
      AND d.account_key = platform.sign_in_account('store', NULL, p_tenant, p_username);

    RETURN FOUND;
END;
$$;

-- The devices an account signed in from, without their hashes. is_current
-- marks the browser asking, when it sends its device hash.
CREATE FUNCTION platform.sign_in_device_list(p_tenant uuid, p_username text, p_current text) RETURNS TABLE(id uuid, label text, created_at timestamp with time zone, last_seen_at timestamp with time zone, is_current boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
    SELECT d.id, d.label, d.created_at, d.last_seen_at, d.token_hash = coalesce(p_current, '')
    FROM platform.sign_in_devices AS d
    WHERE d.account_key = platform.sign_in_account('store', NULL, p_tenant, p_username)
    ORDER BY d.last_seen_at DESC, d.id;
$$;

-- Records how an open attempt ended. On ok the browser's device is
-- remembered for the account (or seen again).
CREATE FUNCTION platform.sign_in_finish(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text, p_trusted boolean, p_outcome text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $_$
DECLARE
    v_key text := platform.sign_in_account(p_door, p_email, p_tenant, p_username);
    v_address text := left(coalesce(p_address, ''), 64);
BEGIN
    IF coalesce(current_setting('platform.sign_in_open', true), '') <> v_key || '|' || v_address THEN
        RAISE EXCEPTION 'that sign-in attempt was not started'
            USING ERRCODE = '55000';
    END IF;
    IF p_outcome IS NULL OR p_outcome <> ALL (ARRAY['ok', 'wrong_password', 'unknown_email']) THEN
        RAISE EXCEPTION 'that is not how a sign-in attempt ends'
            USING ERRCODE = '22023';
    END IF;
    IF p_outcome = 'ok' AND v_key ~ '^email:' THEN
        RAISE EXCEPTION 'an email that signs in nowhere cannot sign in'
            USING ERRCODE = '22023';
    END IF;
    PERFORM set_config('platform.sign_in_open', '', true);
    INSERT INTO platform.sign_in_attempts (
        door, account_key, email_tried, tenant_id, username, client_address, user_agent,
        outcome, trusted_device
    ) VALUES (
        p_door, v_key, left(lower(btrim(p_email)), 200), p_tenant, p_username, v_address,
        left(coalesce(p_user_agent, ''), 300), p_outcome, coalesce(p_trusted, false)
    );
    IF p_outcome = 'ok' THEN
        IF p_device_hash IS NULL OR p_device_hash !~ '^[0-9a-f]{64}$' THEN
            RAISE EXCEPTION 'a signed-in browser needs a device'
                USING ERRCODE = '22023';
        END IF;
        INSERT INTO platform.sign_in_devices (account_key, tenant_id, username, token_hash, label)
        VALUES (v_key, p_tenant, p_username, p_device_hash, left(coalesce(p_user_agent, ''), 300))
        ON CONFLICT (account_key, token_hash)
            DO UPDATE SET last_seen_at = clock_timestamp(), label = EXCLUDED.label;
    END IF;
END;
$_$;

-- The daily clean-up: attempts after attempts_kept_days, devices not seen
-- for device_days.
CREATE FUNCTION platform.sign_in_reap() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.sign_in_rules%ROWTYPE;
BEGIN
    SELECT * INTO STRICT rules FROM platform.sign_in_rules;
    DELETE FROM platform.sign_in_attempts
    WHERE attempted_at < clock_timestamp() - make_interval(days => rules.attempts_kept_days);
    DELETE FROM platform.sign_in_devices
    WHERE last_seen_at < clock_timestamp() - make_interval(days => rules.device_days);
END;
$$;

-- A password reset ends the count for the account, like a sign-in would.
CREATE FUNCTION platform.sign_in_reset(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    v_key text := platform.sign_in_account(p_door, p_email, p_tenant, p_username);
BEGIN
    IF v_key ~ '^email:' THEN
        RAISE EXCEPTION 'a reset is for an account'
            USING ERRCODE = '22023';
    END IF;
    INSERT INTO platform.sign_in_attempts (
        door, account_key, email_tried, tenant_id, username, client_address, user_agent,
        outcome, trusted_device
    ) VALUES (
        p_door, v_key, left(lower(btrim(p_email)), 200), p_tenant, p_username,
        left(coalesce(p_address, ''), 64), left(coalesce(p_user_agent, ''), 300), 'password_reset', false
    );
END;
$$;

-- An operator creates a store through the same queue. The email counts as
-- confirmed, so the row starts verified and the build job is filed now.
CREATE FUNCTION platform.signup_admin_create(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_admin_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.signup_rules%ROWTYPE;
    v_email text := lower(btrim(coalesce(p_email, '')));
    signup_id uuid;
BEGIN
    IF p_admin_id IS NULL OR NOT EXISTS (SELECT 1 FROM platform.admins WHERE id = p_admin_id) THEN
        RAISE EXCEPTION 'only an operator creates a store here'
            USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM platform.store_time_zones WHERE zone = p_time_zone) THEN
        RAISE EXCEPTION 'Choose the store''s time zone.'
            USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT rules FROM platform.signup_rules;
    PERFORM pg_advisory_xact_lock(87233, hashtext(v_email));
    IF EXISTS (SELECT 1 FROM platform.sign_in_directory WHERE email = v_email) THEN
        RAISE EXCEPTION 'That email already signs in to a store.'
            USING ERRCODE = '23505';
    END IF;
    IF EXISTS (
        SELECT 1 FROM platform.store_signups
        WHERE email = v_email
          AND status = ANY (ARRAY['verified', 'provisioning', 'failed'])
    ) THEN
        RAISE EXCEPTION 'A store for that email is already being set up.'
            USING ERRCODE = '23505';
    END IF;
    UPDATE platform.store_signups
    SET status = 'discarded', password_hash = NULL
    WHERE email = v_email AND status = 'pending';
    INSERT INTO platform.store_signups (
        email, store_name, time_zone, password_hash, token_hash, admin_id, status, expires_at, verified_at
    ) VALUES (
        v_email,
        btrim(p_store_name),
        p_time_zone,
        p_password_hash,
        p_token_hash,
        p_admin_id,
        'verified',
        clock_timestamp() + make_interval(hours => rules.pending_hours),
        clock_timestamp()
    )
    RETURNING id INTO signup_id;
    INSERT INTO platform.jobs (tenant, kind, payload, run_at)
    VALUES ('platform', 'store-provision', jsonb_build_object('signup', signup_id::text), clock_timestamp());
    RETURN signup_id;
END;
$$;

-- A challenge for the signup form. An address with as many open challenges as
-- it may send signups in an hour gets its newest one again instead of a new row.
CREATE FUNCTION platform.signup_challenge(p_address text) RETURNS TABLE(seed text, bits integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.signup_rules%ROWTYPE;
    open_count integer;
BEGIN
    IF p_address IS NULL OR p_address = '' OR char_length(p_address) > 64 THEN
        RAISE EXCEPTION 'a signup challenge needs the client address'
            USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT rules FROM platform.signup_rules;
    PERFORM pg_advisory_xact_lock(87232, hashtext(p_address));
    SELECT count(*)::integer INTO open_count
    FROM platform.signup_challenges AS challenge
    WHERE challenge.client_address = p_address
      AND challenge.spent_at IS NULL
      AND challenge.expires_at > clock_timestamp();
    IF open_count >= rules.per_address_per_hour THEN
        RETURN QUERY
            SELECT challenge.seed, challenge.bits
            FROM platform.signup_challenges AS challenge
            WHERE challenge.client_address = p_address
              AND challenge.spent_at IS NULL
              AND challenge.expires_at > clock_timestamp()
            ORDER BY challenge.issued_at DESC
            LIMIT 1;
        RETURN;
    END IF;
    RETURN QUERY
        INSERT INTO platform.signup_challenges (seed, bits, client_address, expires_at)
        VALUES (
            replace(gen_random_uuid()::text, '-', ''),
            rules.proof_bits,
            p_address,
            clock_timestamp() + make_interval(mins => rules.proof_minutes)
        )
        RETURNING signup_challenges.seed, signup_challenges.bits;
END;
$$;

-- Admin: drop a signup that is waiting or failed. Its password hash goes too.
CREATE FUNCTION platform.signup_discard(p_id uuid) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    v_email text;
BEGIN
    UPDATE platform.store_signups
    SET status = 'discarded', password_hash = NULL
    WHERE id = p_id AND status = ANY (ARRAY['pending', 'verified', 'failed'])
    RETURNING email INTO v_email;
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'Only a signup that is waiting or failed can be discarded.'
            USING ERRCODE = '23514';
    END IF;
    RETURN v_email;
END;
$$;

-- True when sha256(seed ':' nonce) starts with the asked-for number of zero bits.
CREATE FUNCTION platform.signup_proof_ok(p_seed text, p_nonce text, p_bits integer) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $_$
    SELECT p_seed ~ '^[0-9a-f]{32}$'
        AND p_nonce ~ '^[0-9]{1,20}$'
        AND p_bits BETWEEN 8 AND 28
        AND (('x' || lpad(encode(substr(sha256(convert_to(p_seed || ':' || p_nonce, 'UTF8')), 1, 4), 'hex'), 16, '0'))::bit(64)::bigint
            >> (32 - p_bits)) = 0;
$_$;

-- Daily clean-up. Unconfirmed signups past their deadline are deleted and only
-- counted. Finished and discarded rows go after kept_days. Failed rows stay
-- until an operator discards them. Returns how many unconfirmed rows went.
CREATE FUNCTION platform.signup_reap() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.signup_rules%ROWTYPE;
    gone integer;
BEGIN
    SELECT * INTO STRICT rules FROM platform.signup_rules;
    DELETE FROM platform.store_signups
    WHERE (status = 'pending' AND expires_at <= clock_timestamp())
       OR status = 'expired';
    GET DIAGNOSTICS gone = ROW_COUNT;
    IF gone > 0 THEN
        INSERT INTO platform.signup_reaped (day, expired)
        VALUES ((clock_timestamp() AT TIME ZONE 'UTC')::date, gone)
        ON CONFLICT (day) DO UPDATE SET expired = signup_reaped.expired + EXCLUDED.expired;
    END IF;
    DELETE FROM platform.store_signups
    WHERE status = ANY (ARRAY['ready', 'discarded'])
      AND created_at <= clock_timestamp() - make_interval(days => rules.kept_days);
    DELETE FROM platform.signup_challenges
    WHERE expires_at <= clock_timestamp() - interval '1 day';
    DELETE FROM platform.signup_attempts
    WHERE attempted_at <= clock_timestamp() - interval '1 day';
    DELETE FROM platform.signup_reaped
    WHERE day <= (clock_timestamp() AT TIME ZONE 'UTC')::date - rules.kept_days;
    RETURN gone;
END;
$$;

-- A public signup request. The answer tells the web page what to send:
--   closed    signup is off
--   challenge the proof-of-work is missing, wrong, spent, or expired
--   limited   too many requests from this address this hour
--   busy      too many new signups across the platform this hour
--   known     the email already signs in somewhere: send "you already have a store"
--   quiet     send nothing (too many for this email, or its store is being built)
--   pending   a pending row was written: send the confirmation link
-- known, quiet, and pending look the same to the visitor.
CREATE FUNCTION platform.signup_request(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_address text, p_seed text, p_nonce text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.signup_rules%ROWTYPE;
    v_email text := lower(btrim(coalesce(p_email, '')));
    attempts integer;
BEGIN
    IF p_address IS NULL OR p_address = '' OR char_length(p_address) > 64 THEN
        RAISE EXCEPTION 'a signup needs the client address'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM platform.store_time_zones WHERE zone = p_time_zone) THEN
        RAISE EXCEPTION 'Choose the store''s time zone.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM platform.settings
        WHERE key = 'store_signup_enabled' AND value = 'true'::jsonb
    ) THEN
        RETURN 'closed';
    END IF;
    SELECT * INTO STRICT rules FROM platform.signup_rules;
    PERFORM pg_advisory_xact_lock(87231, hashtext(p_address));

    UPDATE platform.signup_challenges AS challenge
    SET spent_at = clock_timestamp()
    WHERE challenge.seed = p_seed
      AND challenge.spent_at IS NULL
      AND challenge.expires_at > clock_timestamp()
      AND platform.signup_proof_ok(challenge.seed, p_nonce, challenge.bits);
    IF NOT FOUND THEN
        RETURN 'challenge';
    END IF;

    SELECT count(*)::integer INTO attempts
    FROM platform.signup_attempts AS attempt
    WHERE attempt.client_address = p_address
      AND attempt.attempted_at > clock_timestamp() - interval '1 hour';
    IF attempts >= rules.per_address_per_hour THEN
        RETURN 'limited';
    END IF;
    INSERT INTO platform.signup_attempts (client_address, email)
    VALUES (p_address, left(v_email, 200));

    PERFORM pg_advisory_xact_lock(87233, hashtext(v_email));
    SELECT count(*)::integer INTO attempts
    FROM platform.signup_attempts AS attempt
    WHERE attempt.email = left(v_email, 200)
      AND attempt.attempted_at > clock_timestamp() - interval '1 hour';
    IF attempts > rules.per_email_per_hour THEN
        RETURN 'quiet';
    END IF;

    IF EXISTS (SELECT 1 FROM platform.sign_in_directory WHERE email = v_email) THEN
        RETURN 'known';
    END IF;
    IF EXISTS (
        SELECT 1 FROM platform.store_signups
        WHERE email = v_email
          AND status = ANY (ARRAY['verified', 'provisioning', 'failed'])
    ) THEN
        RETURN 'quiet';
    END IF;

    PERFORM pg_advisory_xact_lock(87234, 0);
    IF (
        SELECT count(*) FROM platform.store_signups
        WHERE created_at > clock_timestamp() - interval '1 hour'
    ) >= rules.pending_cap_per_hour THEN
        RETURN 'busy';
    END IF;

    -- A second request replaces the first: only the newest link works.
    UPDATE platform.store_signups
    SET status = 'expired', password_hash = NULL
    WHERE email = v_email AND status = 'pending';

    INSERT INTO platform.store_signups (
        email, store_name, time_zone, password_hash, token_hash, client_address, status, expires_at
    ) VALUES (
        v_email,
        btrim(p_store_name),
        p_time_zone,
        p_password_hash,
        p_token_hash,
        p_address,
        'pending',
        clock_timestamp() + make_interval(hours => rules.pending_hours)
    );
    RETURN 'pending';
END;
$$;

-- Admin: send a pending signup a fresh link. Returns the email to send it to.
CREATE FUNCTION platform.signup_resend(p_id uuid, p_token_hash text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    rules platform.signup_rules%ROWTYPE;
    v_email text;
BEGIN
    SELECT * INTO STRICT rules FROM platform.signup_rules;
    UPDATE platform.store_signups
    SET token_hash = p_token_hash,
        expires_at = clock_timestamp() + make_interval(hours => rules.pending_hours)
    WHERE id = p_id AND status = 'pending'
    RETURNING email INTO v_email;
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'Only a signup waiting for its link can get a new one.'
            USING ERRCODE = '23514';
    END IF;
    RETURN v_email;
END;
$$;

-- Where a signup link stands. A pending link past its deadline reads as expired.
CREATE FUNCTION platform.signup_state(p_token_hash text) RETURNS TABLE(status text, email text, slug text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
    SELECT CASE
               WHEN signup.status = 'pending' AND signup.expires_at <= clock_timestamp() THEN 'expired'
               ELSE signup.status
           END,
           signup.email,
           signup.slug
    FROM platform.store_signups AS signup
    WHERE signup.token_hash = p_token_hash;
$$;

-- The owner opened the link and pressed the button. The build job is filed in
-- the same transaction. Returns the signup's status afterwards, or NULL when
-- the link is unknown.
CREATE FUNCTION platform.signup_verify(p_token_hash text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'platform'
    AS $$
DECLARE
    signup platform.store_signups%ROWTYPE;
BEGIN
    SELECT * INTO signup
    FROM platform.store_signups
    WHERE token_hash = p_token_hash
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF signup.status <> 'pending' THEN
        RETURN signup.status;
    END IF;
    IF signup.expires_at <= clock_timestamp() THEN
        UPDATE platform.store_signups
        SET status = 'expired', password_hash = NULL
        WHERE id = signup.id;
        RETURN 'expired';
    END IF;
    UPDATE platform.store_signups
    SET status = 'verified', verified_at = clock_timestamp()
    WHERE id = signup.id;
    INSERT INTO platform.jobs (tenant, kind, payload, run_at)
    VALUES ('platform', 'store-provision', jsonb_build_object('signup', signup.id::text), clock_timestamp());
    RETURN 'verified';
END;
$$;

-- The name a store's mail goes out under. A poster session always gets the
-- store it acts for, whatever schema it names; any other session (the worker,
-- the web role before it takes a store's role) names the store's schema, as
-- in store_mail_name(current_schema()). Store names are not secret: the web
-- role reads platform.tenants already.
CREATE FUNCTION platform.store_mail_name(p_schema text) RETURNS text
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    found text;
    poster_store uuid;
BEGIN
    poster_store := platform.poster_tenant();
    SELECT tenants.display_name INTO found
    FROM platform.tenants AS tenants
    WHERE (poster_store IS NOT NULL AND tenants.id = poster_store)
       OR (poster_store IS NULL AND tenants.schema_name = p_schema);
    IF found IS NULL OR btrim(found) = '' THEN
        RAISE EXCEPTION 'the store mail has no store name'
            USING ERRCODE = '42501';
    END IF;
    RETURN found;
END;
$$;

CREATE FUNCTION platform.store_signups_guard() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id
        OR NEW.email IS DISTINCT FROM OLD.email
        OR NEW.store_name IS DISTINCT FROM OLD.store_name
        OR NEW.client_address IS DISTINCT FROM OLD.client_address
        OR NEW.admin_id IS DISTINCT FROM OLD.admin_id
        OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'a signup keeps who asked and for what'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.status = OLD.status THEN
        -- A resent link changes only the token and the deadline.
        IF NEW.status = 'pending'
            AND NEW.password_hash IS NOT DISTINCT FROM OLD.password_hash THEN
            RETURN NEW;
        END IF;
        -- The ready letter is filed once.
        IF NEW.status = 'ready'
            AND OLD.ready_mail_id IS NULL
            AND NEW.ready_mail_id IS NOT NULL
            AND NEW.token_hash = OLD.token_hash
            AND NEW.tenant_id = OLD.tenant_id
            AND NEW.slug = OLD.slug THEN
            RETURN NEW;
        END IF;
        RAISE EXCEPTION 'a % signup does not change in place', OLD.status
            USING ERRCODE = '23514';
    END IF;
    IF NEW.token_hash IS DISTINCT FROM OLD.token_hash THEN
        RAISE EXCEPTION 'a signup keeps its link'
            USING ERRCODE = '23514';
    END IF;
    IF NOT (
        (OLD.status = 'pending' AND NEW.status = ANY (ARRAY['verified', 'expired', 'discarded']))
        OR (OLD.status = 'verified' AND NEW.status = ANY (ARRAY['provisioning', 'discarded']))
        OR (OLD.status = 'provisioning' AND NEW.status = ANY (ARRAY['ready', 'failed']))
        OR (OLD.status = 'failed' AND NEW.status = ANY (ARRAY['provisioning', 'discarded']))
    ) THEN
        RAISE EXCEPTION 'a signup cannot go from % to %', OLD.status, NEW.status
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

-- Puts an address on the do-not-send list. A store's poster may only record a
-- bounce its own mail met; it never adds a complaint or a manual entry.
CREATE FUNCTION platform.suppress_mail_address(p_address text, p_reason text, p_source text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    poster text;
BEGIN
    poster := nullif(current_setting('role', true), 'none');
    IF poster ~ '^poster_[0-9a-f]{32}$' AND p_reason IS DISTINCT FROM 'bounce' THEN
        RAISE EXCEPTION 'a store may only record a bounce'
            USING ERRCODE = '42501';
    END IF;
    INSERT INTO platform.mail_suppressions (address, reason, source)
    VALUES (lower(btrim(p_address)), p_reason, left(btrim(p_source), 200))
    ON CONFLICT (address) DO NOTHING;
END;
$_$;

-- Wipes one store. It needs no set_config('event_triggers') when the store
-- has no append-only password-reset or email-verification rows, so a
-- non-superuser PC2_DB_USER (the demo host) can rebuild a demo store.
CREATE FUNCTION platform.wipe_tenant(target_slug text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'platform', 'pg_catalog'
    AS $_$
DECLARE
    schema_name text;
    poster text;
    mall_id uuid;
    keeper text;
BEGIN
    IF target_slug IS NULL OR target_slug !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RAISE EXCEPTION 'refusing to remove %', target_slug;
    END IF;
    IF EXISTS (SELECT 1 FROM platform.cutover_rehearsals AS rehearsal WHERE rehearsal.slug = target_slug)
        AND NOT EXISTS (
            SELECT 1 FROM platform.cutover_rehearsal_wipes AS evidence
            WHERE evidence.slug = target_slug AND evidence.written_xid = pg_current_xact_id()
        ) THEN
        RAISE EXCEPTION '% is moving from PC1; only the cutover rebuild can wipe it', target_slug
            USING ERRCODE = '42501';
    END IF;
    SELECT tenants.id, tenants.schema_name INTO mall_id, schema_name
    FROM platform.tenants AS tenants
    WHERE tenants.slug = target_slug;
    IF schema_name IS NULL THEN
        RETURN;
    END IF;
    IF schema_name !~ '^tenant_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'refusing to remove %', schema_name;
    END IF;
    poster := 'poster_' || substr(schema_name, length('tenant_') + 1);
    DELETE FROM platform.jobs WHERE tenant = target_slug;
    DELETE FROM platform.mail_outbox WHERE tenant = target_slug;
    DELETE FROM platform.mail_held WHERE tenant = target_slug;
    DELETE FROM platform.sign_in_directory WHERE tenant_id = mall_id;
    DELETE FROM platform.sign_in_devices WHERE tenant_id = mall_id;
    DELETE FROM platform.password_reset_requests WHERE tenant_id = mall_id;
    DELETE FROM platform.owners WHERE tenant_id = mall_id;
    DELETE FROM platform.tenants WHERE slug = target_slug;
    keeper := 'tenant_owner_' || substr(schema_name, length('tenant_') + 1);
    -- A caller that is not a superuser drops a sealed store only as its owner;
    -- the owner role is dropped below, in this same call.
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = keeper) THEN
        EXECUTE format('GRANT %I TO CURRENT_USER WITH INHERIT TRUE', keeper);
    END IF;
    EXECUTE format('DROP SCHEMA %I CASCADE', schema_name);
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = keeper) THEN
        EXECUTE format('DROP OWNED BY %I', keeper);
        EXECUTE format('DROP ROLE %I', keeper);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = poster) THEN
        RETURN;
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_auth_members AS membership
        JOIN pg_roles AS granted ON granted.oid = membership.roleid
        JOIN pg_roles AS login ON login.oid = membership.member
        WHERE granted.rolname = poster AND login.rolname = 'pc2_app'
    ) THEN
        EXECUTE format('REVOKE %I FROM pc2_app', poster);
    END IF;
    EXECUTE format('GRANT %I TO CURRENT_USER WITH INHERIT TRUE', poster);
    EXECUTE format('DROP OWNED BY %I', poster);
    EXECUTE format('DROP ROLE %I', poster);
END;
$_$;

CREATE TABLE platform.admin_audit (
    id uuid DEFAULT uuidv7() NOT NULL,
    admin_id uuid,
    admin_email text NOT NULL,
    action text NOT NULL,
    outcome text NOT NULL,
    tenant_id uuid,
    slug text,
    detail jsonb DEFAULT '{}'::jsonb NOT NULL,
    request_id text NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT admin_audit_action_chk CHECK ((action = ANY (ARRAY['admin.sign_in'::text, 'admin.sign_in_refused'::text, 'admin.mfa_enrolled'::text, 'admin.mfa_refused'::text, 'admin.mfa_cleared'::text, 'admin.mfa_enabled'::text, 'admin.mfa_disabled'::text, 'admin.password_change'::text, 'admin.password_reset_request'::text, 'admin.password_reset'::text, 'tenant.enter_as'::text, 'tenant.enter_as_refused'::text, 'tenant.delete'::text, 'tenant.delete_refused'::text, 'store.signup_toggle'::text, 'store.signup'::text, 'store.admin_create'::text, 'store.email_verified'::text, 'app.log_clear'::text, 'probe_ban_lift'::text, 'store.ready'::text, 'store.signup_resend'::text, 'store.signup_discard'::text, 'mail.dev_recipient_add'::text, 'mail.dev_recipient_remove'::text]))),
    CONSTRAINT admin_audit_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT admin_audit_email_chk CHECK (((admin_email = btrim(admin_email)) AND (char_length(admin_email) <= 200) AND (admin_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT admin_audit_ok_admin_chk CHECK (((outcome <> 'ok'::text) OR (admin_id IS NOT NULL) OR (action = ANY (ARRAY['store.signup'::text, 'store.email_verified'::text, 'store.ready'::text])))),
    CONSTRAINT admin_audit_outcome_chk CHECK ((outcome = ANY (ARRAY['ok'::text, 'refused'::text, 'failed'::text]))),
    CONSTRAINT admin_audit_request_chk CHECK (((request_id = btrim(request_id)) AND (request_id <> ''::text))),
    CONSTRAINT admin_audit_slug_chk CHECK (((slug IS NULL) OR ((slug = btrim(slug)) AND (slug ~ '^[a-z][a-z0-9-]{0,62}$'::text))))
);

CREATE TABLE platform.admin_mfa_failures (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    failed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    CONSTRAINT admin_mfa_failures_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT admin_mfa_failures_email_chk CHECK (((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))
);

CREATE TABLE platform.admin_mfa_recovery_codes (
    id uuid DEFAULT uuidv7() NOT NULL,
    admin_id uuid NOT NULL,
    code_hash character(64) NOT NULL,
    batch_issued_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    used_at timestamp with time zone,
    CONSTRAINT admin_mfa_recovery_codes_hash_chk CHECK ((code_hash ~ '^[0-9a-f]{64}$'::text))
);

CREATE TABLE platform.admin_password_reset_requests (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    requested_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    CONSTRAINT admin_password_reset_requests_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT admin_password_reset_requests_email_chk CHECK (((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))
);

CREATE TABLE platform.admin_password_resets (
    id uuid DEFAULT uuidv7() NOT NULL,
    account_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT admin_password_resets_hash_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text))
);

CREATE TABLE platform.admin_wipe_failures (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    failed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    CONSTRAINT admin_wipe_failures_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT admin_wipe_failures_email_chk CHECK (((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))
);

CREATE TABLE platform.admins (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    password_hash text NOT NULL,
    credentials_version integer DEFAULT 1 NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    mfa_secret text,
    mfa_confirmed_at timestamp with time zone,
    mfa_last_used_step bigint,
    CONSTRAINT admins_credentials_version_chk CHECK ((credentials_version >= 1)),
    CONSTRAINT admins_email_chk CHECK (((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT admins_hash_chk CHECK ((password_hash <> ''::text)),
    CONSTRAINT admins_mfa_chk CHECK ((((mfa_secret IS NULL) AND (mfa_confirmed_at IS NULL) AND (mfa_last_used_step IS NULL)) OR ((mfa_secret ~ '^v1:[A-Za-z0-9+/]+=*$'::text) AND ((char_length(mfa_secret) >= 8) AND (char_length(mfa_secret) <= 200)) AND (mfa_confirmed_at IS NOT NULL) AND (mfa_last_used_step IS NOT NULL) AND (mfa_last_used_step >= 0))))
);

-- A signed-in owner or staff member asking for a new sign-in email. The
-- address changes only when the link mailed to it is opened, so a typo or a
-- hijacked session cannot move the sign-in to an address nobody holds.
CREATE TABLE platform.email_changes (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant_id uuid NOT NULL,
    account_kind text NOT NULL,
    account_id uuid NOT NULL,
    new_email text NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    used_at timestamp with time zone,
    CONSTRAINT email_changes_email_chk CHECK (((new_email = btrim(new_email)) AND (char_length(new_email) <= 200) AND (new_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT email_changes_expiry_chk CHECK ((expires_at > created_at)),
    CONSTRAINT email_changes_hash_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT email_changes_kind_chk CHECK ((account_kind = ANY (ARRAY['owner'::text, 'staff'::text])))
);

-- Sealed change path for guarded functions. The event triggers stay on. A
-- migration that must change a guard calls platform.replace_guarded_function
-- with the new body and a reason. That writes one append-only row for this
-- transaction and opens a flag naming that one function; every guard lets a
-- CREATE of that function through only while both are there.
CREATE TABLE platform.guarded_function_changes (
    id uuid DEFAULT uuidv7() NOT NULL,
    changed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    function_oid oid NOT NULL,
    function_name text NOT NULL,
    old_sha256 text NOT NULL,
    new_sha256 text NOT NULL,
    reason text NOT NULL,
    migration text NOT NULL,
    xact xid8 DEFAULT pg_current_xact_id() NOT NULL,
    CONSTRAINT guarded_function_changes_migration_chk CHECK ((migration ~ '^[0-9]{3}_[a-z0-9_]+\.sql$'::text)),
    CONSTRAINT guarded_function_changes_reason_chk CHECK (((reason = btrim(reason)) AND ((char_length(reason) >= 10) AND (char_length(reason) <= 500)))),
    CONSTRAINT guarded_function_changes_sha_chk CHECK (((old_sha256 ~ '^[0-9a-f]{64}$'::text) AND (new_sha256 ~ '^[0-9a-f]{64}$'::text)))
);

-- Outside the live site (APP_ENV is not production), mail goes only to these
-- real addresses. The live site ignores this list. bin/mail-dev-recipient.php
-- manages it; the platform admin address is added when the platform is set up.
CREATE TABLE platform.mail_dev_recipients (
    address text NOT NULL,
    added_by text NOT NULL,
    added_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    note text,
    CONSTRAINT mail_dev_recipients_added_by_chk CHECK (((added_by = btrim(added_by)) AND (char_length(added_by) >= 1) AND (char_length(added_by) <= 200))),
    CONSTRAINT mail_dev_recipients_address_chk CHECK (((address = lower(btrim(address))) AND (char_length(address) <= 200) AND (address ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT mail_dev_recipients_note_chk CHECK (((note IS NULL) OR ((note = btrim(note)) AND (char_length(note) >= 1) AND (char_length(note) <= 200))))
);

-- One outbound mail door: file to platform.mail_outbox, deliver on the worker.
-- A stopped mail from a store whose mail goes only to its owner for now: who
-- it was for and what it was about, never its words.
CREATE TABLE platform.mail_held (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant text NOT NULL,
    address text NOT NULL,
    subject text NOT NULL,
    held_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT mail_held_tenant_chk CHECK ((tenant ~ '^[a-z][a-z0-9-]{0,62}$'::text)),
    CONSTRAINT mail_held_address_chk CHECK (((address = lower(btrim(address))) AND (char_length(address) <= 200))),
    CONSTRAINT mail_held_subject_chk CHECK ((char_length(subject) <= 200))
);

CREATE TABLE platform.mail_outbox (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant text NOT NULL,
    mailbox text NOT NULL,
    purpose text NOT NULL,
    address text NOT NULL,
    subject text NOT NULL,
    body text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    sent_at timestamp with time zone,
    tries integer DEFAULT 0 NOT NULL,
    first_failed_at timestamp with time zone,
    last_error text,
    closed_at timestamp with time zone,
    closed_reason text,
    CONSTRAINT mail_outbox_address_chk CHECK (((address = btrim(address)) AND (char_length(address) <= 200) AND (address ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT mail_outbox_body_chk CHECK ((((body IS NULL) AND ((sent_at IS NOT NULL) OR (closed_at IS NOT NULL))) OR ((body IS NOT NULL) AND (char_length(body) >= 1) AND (char_length(body) <= 20000) AND (sent_at IS NULL) AND (closed_at IS NULL)))),
    CONSTRAINT mail_outbox_closed_chk CHECK ((((closed_at IS NULL) AND (closed_reason IS NULL)) OR ((closed_at IS NOT NULL) AND (sent_at IS NULL) AND (closed_reason = ANY (ARRAY['test address, not sent'::text, 'on the do-not-send list, not sent'::text, 'not on the dev recipient list, not sent'::text, 'only the store owner gets this store''s mail for now, not sent'::text, 'refused by the receiving mail server, not sent'::text, 'kept failing until the retry time ran out, not sent'::text]))))),
    CONSTRAINT mail_outbox_last_error_chk CHECK (((last_error IS NULL) OR (char_length(last_error) <= 500))),
    CONSTRAINT mail_outbox_mailbox_chk CHECK ((mailbox = ANY (ARRAY['mall'::text, 'platform'::text]))),
    CONSTRAINT mail_outbox_purpose_chk CHECK (((purpose = btrim(purpose)) AND (char_length(purpose) >= 1) AND (char_length(purpose) <= 64))),
    CONSTRAINT mail_outbox_subject_chk CHECK (((char_length(subject) >= 1) AND (char_length(subject) <= 200) AND (subject !~ '[\r\n]'::text))),
    CONSTRAINT mail_outbox_tenant_chk CHECK (((tenant = btrim(tenant)) AND (tenant ~ '^[a-z][a-z0-9-]{0,62}$'::text))),
    CONSTRAINT mail_outbox_tries_chk CHECK ((tries >= 0))
);

-- One platform mail system: the safety lists every send checks, and the rules
-- for trying a failed mail again.
--
-- Every mail is checked in this order before it is handed to the mail server:
-- a test address (platform.mail_reserved_domains), then the do-not-send list
-- (platform.mail_suppressions), then, outside the live site only, the list of
-- real people who may get mail (platform.mail_dev_recipients). A mail stopped
-- by a check is recorded as not sent; it is never a bounce or an error the
-- person sees.
-- Domains and endings that never receive mail, on any site (RFC 2606 and
-- RFC 6761). A name matches itself and every name that ends in it.
-- A store whose mail goes only to its owner for now: a store being rehearsed
-- for its move from PC1, until the owner says its vendors and customers may
-- get mail. Set and cleared by the installer.
CREATE TABLE platform.mail_owner_only (
    slug text NOT NULL,
    purpose text NOT NULL,
    set_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT mail_owner_only_slug_chk CHECK ((slug ~ '^[a-z][a-z0-9-]{0,62}$'::text)),
    CONSTRAINT mail_owner_only_purpose_chk CHECK (((purpose = btrim(purpose)) AND (purpose <> ''::text) AND (char_length(purpose) <= 200)))
);

CREATE TABLE platform.mail_reserved_domains (
    domain text NOT NULL,
    note text NOT NULL,
    CONSTRAINT mail_reserved_domains_domain_chk CHECK (((domain = lower(btrim(domain))) AND (domain ~ '^[a-z0-9-]+(\.[a-z0-9-]+)*$'::text) AND (char_length(domain) <= 200))),
    CONSTRAINT mail_reserved_domains_note_chk CHECK (((note = btrim(note)) AND (char_length(note) >= 1) AND (char_length(note) <= 200)))
);

-- How a mail that failed for a passing reason is tried again. The wait before
-- each new try is the next step of retry_after_minutes; the last step repeats.
-- A mail still failing give_up_after_hours after it was written is given up.
-- The platform admin is told once mail has been failing for alert_after_minutes.
CREATE TABLE platform.mail_rules (
    id boolean DEFAULT true NOT NULL,
    retry_after_minutes integer[] NOT NULL,
    give_up_after_hours integer NOT NULL,
    alert_after_minutes integer NOT NULL,
    CONSTRAINT mail_rules_alert_chk CHECK (((alert_after_minutes >= 1) AND (alert_after_minutes <= 1440))),
    CONSTRAINT mail_rules_give_up_chk CHECK (((give_up_after_hours >= 1) AND (give_up_after_hours <= 168))),
    CONSTRAINT mail_rules_one_row_chk CHECK (id),
    CONSTRAINT mail_rules_retry_chk CHECK (((cardinality(retry_after_minutes) >= 1) AND (cardinality(retry_after_minutes) <= 20) AND (array_position(retry_after_minutes, NULL::integer) IS NULL) AND (1 <= ALL (retry_after_minutes)) AND (1440 >= ALL (retry_after_minutes))))
);

-- Addresses mail is never sent to again: the receiving server refused them
-- (bounce), the person marked mail as spam (complaint), or the platform admin
-- added them by hand (manual).
CREATE TABLE platform.mail_suppressions (
    address text NOT NULL,
    reason text NOT NULL,
    source text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT mail_suppressions_address_chk CHECK (((address = lower(btrim(address))) AND (char_length(address) <= 200) AND (address ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT mail_suppressions_reason_chk CHECK ((reason = ANY (ARRAY['bounce'::text, 'complaint'::text, 'manual'::text]))),
    CONSTRAINT mail_suppressions_source_chk CHECK (((source = btrim(source)) AND (char_length(source) >= 1) AND (char_length(source) <= 200)))
);

CREATE TABLE platform.owner_backups (
    id uuid NOT NULL,
    tenant_id uuid NOT NULL,
    completed_at timestamp with time zone NOT NULL,
    byte_size bigint NOT NULL,
    sha256 text NOT NULL,
    CONSTRAINT owner_backups_sha_chk CHECK ((sha256 ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT owner_backups_size_chk CHECK ((byte_size >= 0))
);

CREATE TABLE platform.owners (
    id uuid NOT NULL,
    tenant_id uuid NOT NULL,
    username text NOT NULL,
    password_hash text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    email text,
    credentials_version integer DEFAULT 1 NOT NULL,
    email_verified_at timestamp with time zone,
    can_sign_in boolean DEFAULT true NOT NULL,
    CONSTRAINT owners_credentials_version_chk CHECK ((credentials_version >= 1)),
    CONSTRAINT owners_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))),
    CONSTRAINT owners_hash_chk CHECK ((password_hash <> ''::text)),
    CONSTRAINT owners_username_chk CHECK (((username = btrim(username)) AND (username ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

CREATE TABLE platform.password_reset_requests (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant_id uuid NOT NULL,
    username text NOT NULL,
    requested_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    CONSTRAINT password_reset_requests_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT password_reset_requests_username_chk CHECK (((username = btrim(username)) AND (username ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

CREATE TABLE platform.password_resets (
    id uuid DEFAULT uuidv7() NOT NULL,
    tenant_id uuid NOT NULL,
    account_kind text NOT NULL,
    account_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT password_resets_hash_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT password_resets_kind_chk CHECK ((account_kind = ANY (ARRAY['owner'::text, 'staff'::text])))
);

-- Permanent bans for scanner clients, and the short streak that leads there.
-- pc2_app checks and writes these rows before a session starts.
CREATE TABLE platform.probe_bans (
    client_address text NOT NULL,
    banned_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    reason text NOT NULL,
    user_agent text DEFAULT ''::text NOT NULL,
    path text DEFAULT ''::text NOT NULL,
    strikes integer DEFAULT 1 NOT NULL,
    banned_until timestamp with time zone NOT NULL,
    CONSTRAINT probe_bans_address_chk CHECK (((char_length(client_address) >= 1) AND (char_length(client_address) <= 64))),
    CONSTRAINT probe_bans_agent_chk CHECK ((char_length(user_agent) <= 200)),
    CONSTRAINT probe_bans_path_chk CHECK ((char_length(path) <= 200)),
    CONSTRAINT probe_bans_reason_chk CHECK ((reason = ANY (ARRAY['scanner'::text, 'streak'::text]))),
    CONSTRAINT probe_bans_strikes_chk CHECK ((strikes >= 1)),
    CONSTRAINT probe_bans_until_chk CHECK ((banned_until > banned_at))
);

-- Probe bans follow rules kept in the database, and every ban ends.
--
-- One row of platform.probe_rules says how many probe hits from one address,
-- inside how many minutes, start a ban, and how long each ban in a row lasts.
-- A ban that starts again within strike_reset_days of the last one moves one
-- step up the ladder. The last step repeats.
--
-- pc2_app never writes probe_bans or probe_streaks directly. It calls
-- platform.probe_hit and platform.probe_ban, which apply these rules. It can
-- still read the bans for the admin list and delete one to lift it.
CREATE TABLE platform.probe_rules (
    id boolean DEFAULT true NOT NULL,
    hit_limit integer NOT NULL,
    window_minutes integer NOT NULL,
    scanner_ban_minutes integer[] NOT NULL,
    strike_reset_days integer NOT NULL,
    streak_ban_minutes integer NOT NULL,
    summary_enabled boolean NOT NULL,
    summary_hour integer NOT NULL,
    summary_time_zone text NOT NULL,
    CONSTRAINT probe_rules_hit_limit_chk CHECK (((hit_limit >= 2) AND (hit_limit <= 1000))),
    CONSTRAINT probe_rules_one_row_chk CHECK (id),
    CONSTRAINT probe_rules_scanner_ban_chk CHECK (((cardinality(scanner_ban_minutes) >= 1) AND (cardinality(scanner_ban_minutes) <= 10) AND (array_position(scanner_ban_minutes, NULL::integer) IS NULL) AND (1 <= ALL (scanner_ban_minutes)) AND (525600 >= ALL (scanner_ban_minutes)))),
    CONSTRAINT probe_rules_streak_ban_chk CHECK (((streak_ban_minutes >= 1) AND (streak_ban_minutes <= 1440))),
    CONSTRAINT probe_rules_strike_reset_chk CHECK (((strike_reset_days >= 1) AND (strike_reset_days <= 365))),
    CONSTRAINT probe_rules_summary_hour_chk CHECK (((summary_hour >= 0) AND (summary_hour <= 23))),
    CONSTRAINT probe_rules_summary_zone_chk CHECK (((summary_time_zone = btrim(summary_time_zone)) AND (summary_time_zone <> ''::text))),
    CONSTRAINT probe_rules_window_chk CHECK (((window_minutes >= 1) AND (window_minutes <= 1440)))
);

CREATE TABLE platform.probe_streaks (
    client_address text NOT NULL,
    streak integer NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    window_started_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT probe_streaks_address_chk CHECK (((char_length(client_address) >= 1) AND (char_length(client_address) <= 64))),
    CONSTRAINT probe_streaks_streak_chk CHECK ((streak >= 1))
);

CREATE TABLE platform.schema_migrations (
    filename text NOT NULL,
    checksum text NOT NULL,
    applied_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT schema_migrations_checksum_chk CHECK ((checksum ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT schema_migrations_filename_chk CHECK ((filename ~ '^[0-9]{3}_[a-z0-9_]+\.sql$'::text))
);

CREATE TABLE platform.settings (
    key text NOT NULL,
    value jsonb NOT NULL,
    CONSTRAINT settings_key_chk CHECK (((key = btrim(key)) AND (key <> ''::text) AND (char_length(key) <= 100)))
);

CREATE TABLE platform.sign_in_attempts (
    id uuid DEFAULT uuidv7() NOT NULL,
    attempted_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    door text NOT NULL,
    account_key text NOT NULL,
    email_tried text,
    tenant_id uuid,
    username text,
    client_address text NOT NULL,
    user_agent text NOT NULL,
    outcome text NOT NULL,
    trusted_device boolean NOT NULL,
    alerted boolean DEFAULT false NOT NULL,
    CONSTRAINT sign_in_attempts_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT sign_in_attempts_agent_chk CHECK ((char_length(user_agent) <= 300)),
    CONSTRAINT sign_in_attempts_alert_chk CHECK (((NOT alerted) OR (outcome = 'locked_email'::text))),
    CONSTRAINT sign_in_attempts_door_chk CHECK ((door = ANY (ARRAY['store'::text, 'admin'::text]))),
    CONSTRAINT sign_in_attempts_email_chk CHECK (((email_tried IS NULL) OR (char_length(email_tried) <= 200))),
    CONSTRAINT sign_in_attempts_key_chk CHECK (((char_length(account_key) >= 7) AND (char_length(account_key) <= 260))),
    CONSTRAINT sign_in_attempts_outcome_chk CHECK ((outcome = ANY (ARRAY['ok'::text, 'wrong_password'::text, 'unknown_email'::text, 'locked_pair'::text, 'locked_address'::text, 'locked_email'::text, 'password_reset'::text]))),
    CONSTRAINT sign_in_attempts_username_chk CHECK (((username IS NULL) OR (username ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

CREATE TABLE platform.sign_in_devices (
    id uuid DEFAULT uuidv7() NOT NULL,
    account_key text NOT NULL,
    tenant_id uuid,
    username text,
    token_hash text NOT NULL,
    label text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT sign_in_devices_hash_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT sign_in_devices_key_chk CHECK ((account_key ~ '^(admin|store):'::text)),
    CONSTRAINT sign_in_devices_label_chk CHECK ((char_length(label) <= 300))
);

CREATE TABLE platform.sign_in_directory (
    email text NOT NULL,
    tenant_id uuid NOT NULL,
    account_kind text NOT NULL,
    account_id uuid NOT NULL,
    username text NOT NULL,
    CONSTRAINT sign_in_directory_email_chk CHECK (((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT sign_in_directory_kind_chk CHECK ((account_kind = ANY (ARRAY['owner'::text, 'staff'::text]))),
    CONSTRAINT sign_in_directory_username_chk CHECK (((username = btrim(username)) AND (username ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

-- Sign-in limits. platform.sign_in_rules holds them. Every sign-in attempt at
-- a store door or the admin door is one row in platform.sign_in_attempts,
-- written only by these functions; nobody updates or deletes a row except the
-- daily clean-up. An account is admin:<email>, store:<tenant>:<sign-in name>,
-- or email:<email> for an email that signs in nowhere. A try counts against
-- the limits when it is wrong_password or unknown_email, inside the window,
-- and after the account's last ok or password_reset. A browser that signed in
-- to the account before keeps a device cookie, and the account-wide limit
-- does not refuse it; the pair and address limits still do.
CREATE TABLE platform.sign_in_rules (
    id boolean DEFAULT true NOT NULL,
    pair_limit integer NOT NULL,
    address_limit integer NOT NULL,
    email_soft_limit integer NOT NULL,
    window_minutes integer NOT NULL,
    attempts_kept_days integer NOT NULL,
    device_days integer NOT NULL,
    CONSTRAINT sign_in_rules_address_chk CHECK (((address_limit >= 1) AND (address_limit <= 10000))),
    CONSTRAINT sign_in_rules_device_chk CHECK (((device_days >= 1) AND (device_days <= 3650))),
    CONSTRAINT sign_in_rules_email_chk CHECK (((email_soft_limit >= 1) AND (email_soft_limit <= 10000))),
    CONSTRAINT sign_in_rules_kept_chk CHECK (((attempts_kept_days >= 1) AND (attempts_kept_days <= 3650))),
    CONSTRAINT sign_in_rules_one_row_chk CHECK (id),
    CONSTRAINT sign_in_rules_pair_chk CHECK (((pair_limit >= 1) AND (pair_limit <= 100))),
    CONSTRAINT sign_in_rules_window_chk CHECK (((window_minutes >= 1) AND (window_minutes <= 1440)))
);

CREATE TABLE platform.signup_attempts (
    id uuid DEFAULT uuidv7() NOT NULL,
    client_address text DEFAULT ''::text NOT NULL,
    attempted_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    email text,
    CONSTRAINT signup_attempts_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT signup_attempts_email_chk CHECK (((email IS NULL) OR (char_length(email) <= 200)))
);

CREATE TABLE platform.signup_challenges (
    seed text NOT NULL,
    bits integer NOT NULL,
    client_address text NOT NULL,
    issued_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    spent_at timestamp with time zone,
    CONSTRAINT signup_challenges_address_chk CHECK ((char_length(client_address) <= 64)),
    CONSTRAINT signup_challenges_bits_chk CHECK (((bits >= 8) AND (bits <= 28))),
    CONSTRAINT signup_challenges_seed_chk CHECK ((seed ~ '^[0-9a-f]{32}$'::text))
);

-- How many unconfirmed signups the reaper removed each day.
CREATE TABLE platform.signup_reaped (
    day date NOT NULL,
    expired integer NOT NULL,
    CONSTRAINT signup_reaped_count_chk CHECK ((expired >= 0))
);

CREATE TABLE platform.signup_rules (
    id boolean DEFAULT true NOT NULL,
    pending_hours integer NOT NULL,
    per_address_per_hour integer NOT NULL,
    per_email_per_hour integer NOT NULL,
    pending_cap_per_hour integer NOT NULL,
    proof_bits integer NOT NULL,
    proof_minutes integer NOT NULL,
    kept_days integer NOT NULL,
    CONSTRAINT signup_rules_address_chk CHECK (((per_address_per_hour >= 1) AND (per_address_per_hour <= 1000))),
    CONSTRAINT signup_rules_bits_chk CHECK (((proof_bits >= 8) AND (proof_bits <= 28))),
    CONSTRAINT signup_rules_cap_chk CHECK (((pending_cap_per_hour >= 1) AND (pending_cap_per_hour <= 100000))),
    CONSTRAINT signup_rules_email_chk CHECK (((per_email_per_hour >= 1) AND (per_email_per_hour <= 100))),
    CONSTRAINT signup_rules_kept_chk CHECK (((kept_days >= 1) AND (kept_days <= 365))),
    CONSTRAINT signup_rules_one_row_chk CHECK (id),
    CONSTRAINT signup_rules_pending_chk CHECK (((pending_hours >= 1) AND (pending_hours <= 168))),
    CONSTRAINT signup_rules_proof_minutes_chk CHECK (((proof_minutes >= 1) AND (proof_minutes <= 120)))
);

CREATE TABLE platform.store_signups (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    store_name text NOT NULL,
    time_zone text NOT NULL,
    password_hash text,
    token_hash text NOT NULL,
    client_address text,
    admin_id uuid,
    status text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    verified_at timestamp with time zone,
    provisioned_at timestamp with time zone,
    tenant_id uuid,
    slug text,
    last_error text,
    ready_mail_id uuid,
    CONSTRAINT store_signups_email_chk CHECK (((email = lower(btrim(email))) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT store_signups_error_chk CHECK (((last_error IS NULL) OR (char_length(last_error) <= 500))),
    CONSTRAINT store_signups_hash_chk CHECK (((password_hash IS NULL) OR (password_hash <> ''::text))),
    CONSTRAINT store_signups_name_chk CHECK (((store_name = btrim(store_name)) AND (store_name <> ''::text) AND (char_length(store_name) <= 120))),
    CONSTRAINT store_signups_shape_chk CHECK ((((status = 'pending'::text) AND (verified_at IS NULL) AND (password_hash IS NOT NULL) AND (tenant_id IS NULL) AND (slug IS NULL) AND (provisioned_at IS NULL)) OR ((status = ANY (ARRAY['verified'::text, 'provisioning'::text, 'failed'::text])) AND (verified_at IS NOT NULL) AND (password_hash IS NOT NULL) AND (tenant_id IS NULL) AND (slug IS NULL) AND (provisioned_at IS NULL)) OR ((status = 'ready'::text) AND (verified_at IS NOT NULL) AND (password_hash IS NULL) AND (tenant_id IS NOT NULL) AND (slug IS NOT NULL) AND (provisioned_at IS NOT NULL)) OR ((status = ANY (ARRAY['expired'::text, 'discarded'::text])) AND (password_hash IS NULL) AND (tenant_id IS NULL) AND (slug IS NULL) AND (provisioned_at IS NULL)))),
    CONSTRAINT store_signups_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'verified'::text, 'provisioning'::text, 'ready'::text, 'failed'::text, 'expired'::text, 'discarded'::text]))),
    CONSTRAINT store_signups_token_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT store_signups_who_chk CHECK ((((admin_id IS NULL) AND (client_address IS NOT NULL) AND (char_length(client_address) <= 64)) OR ((admin_id IS NOT NULL) AND (client_address IS NULL))))
);

-- The time zones a new store may choose. A store's dates (rent periods,
-- expiry, late fees, letters) are worked out on its own clock, so every store
-- names its zone when it is created; none is assumed.
CREATE TABLE platform.store_time_zones (
    zone text NOT NULL,
    label text NOT NULL,
    sort_order smallint NOT NULL,
    CONSTRAINT store_time_zones_label_chk CHECK (((label = btrim(label)) AND (label <> ''::text) AND (char_length(label) <= 60)))
);

-- A store may not take a reserved address. A platform word is a path the site
-- itself answers. A demo address belongs to a store that scripts and tests
-- wipe and rebuild without the two-person rule, so only the installer's own
-- scripts may build one; the worker that builds a customer's store (as
-- pc2_provisioner) is refused, and signup skips these addresses. The address
-- of a store being rehearsed for its move from PC1 is kept the same way.
CREATE FUNCTION platform.tenants_refuse_reserved_slug() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    reserved_kind text;
BEGIN
    SELECT kind INTO reserved_kind FROM platform.reserved_slugs WHERE slug = NEW.slug;
    IF reserved_kind = 'platform' THEN
        RAISE EXCEPTION '% is reserved for the platform', NEW.slug
            USING ERRCODE = '23514';
    END IF;
    IF reserved_kind = 'demo' AND current_user = 'pc2_provisioner' THEN
        RAISE EXCEPTION '% is kept for a demo store', NEW.slug
            USING ERRCODE = '23514';
    END IF;
    IF current_user = 'pc2_provisioner'
        AND EXISTS (SELECT 1 FROM platform.cutover_rehearsals AS rehearsal WHERE rehearsal.slug = NEW.slug) THEN
        RAISE EXCEPTION '% is kept for a store moving from PC1', NEW.slug
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TABLE platform.reserved_slugs (
    slug text NOT NULL,
    kind text NOT NULL,
    purpose text NOT NULL,
    CONSTRAINT reserved_slugs_kind_chk CHECK ((kind = ANY (ARRAY['platform'::text, 'demo'::text]))),
    CONSTRAINT reserved_slugs_slug_chk CHECK ((slug ~ '^[a-z][a-z0-9-]{0,62}$'::text)),
    CONSTRAINT reserved_slugs_purpose_chk CHECK (((purpose = btrim(purpose)) AND (purpose <> ''::text) AND (char_length(purpose) <= 200)))
);

-- A store being rehearsed for its move from PC1. While its address is here,
-- only the cutover rebuild can wipe it (wipe_rehearsal, run by the installer),
-- the web's Admin delete is refused, and no signup can take the address.
-- end_rehearsal removes the row when the store goes live; from then on it is a
-- customer's store like any other.
CREATE TABLE platform.cutover_rehearsals (
    slug text NOT NULL,
    purpose text NOT NULL,
    started_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT cutover_rehearsals_slug_chk CHECK ((slug ~ '^[a-z][a-z0-9-]{0,62}$'::text)),
    CONSTRAINT cutover_rehearsals_purpose_chk CHECK (((purpose = btrim(purpose)) AND (purpose <> ''::text) AND (char_length(purpose) <= 200)))
);

-- The evidence a rehearsal wipe leaves for wipe_tenant: good only in the
-- transaction that wrote it.
CREATE TABLE platform.cutover_rehearsal_wipes (
    slug text NOT NULL,
    written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    written_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

-- Marks a store as being rehearsed. Installer only.
CREATE FUNCTION platform.start_rehearsal(target_slug text, purpose text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
BEGIN
    INSERT INTO platform.cutover_rehearsals (slug, purpose)
    VALUES (target_slug, btrim(COALESCE(purpose, '')))
    ON CONFLICT (slug) DO NOTHING;
END;
$$;

-- The store has gone live: no rebuild can wipe it again. Installer only.
CREATE FUNCTION platform.end_rehearsal(target_slug text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
BEGIN
    DELETE FROM platform.cutover_rehearsals WHERE slug = target_slug;
    IF NOT FOUND THEN
        RAISE EXCEPTION '% is not being rehearsed', target_slug
            USING ERRCODE = '23514';
    END IF;
END;
$$;

-- The cutover rebuild's wipe: only for a store being rehearsed. Installer only.
CREATE FUNCTION platform.wipe_rehearsal(target_slug text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM platform.cutover_rehearsals WHERE slug = target_slug) THEN
        RAISE EXCEPTION '% is not being rehearsed, so the cutover rebuild cannot wipe it', target_slug
            USING ERRCODE = '42501';
    END IF;
    INSERT INTO platform.cutover_rehearsal_wipes (slug) VALUES (target_slug);
    PERFORM platform.wipe_tenant(target_slug);
END;
$$;

-- A load that posts a store's history on the days it happened opens those
-- days as the store's owner, a role no login can act as. The installer's load
-- scripts reach it only through the three functions below, which lend the
-- installer the owner's rights for the length of one call (as migrate_tenant
-- does) and take them back before returning. They serve only a demo store or a
-- store being rehearsed for its move from PC1: a live store's books are never
-- backdated from here. This returns the owner role to lend, or NULL when the
-- installer is a superuser and needs no loan. Installer only.
CREATE FUNCTION platform.store_load_owner(p_schema text, p_purpose text) RETURNS text
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    store_slug text;
    keeper text;
BEGIN
    IF p_schema IS NULL OR p_schema !~ '^tenant_[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'schema name is not a tenant schema'
            USING ERRCODE = '23514';
    END IF;
    SELECT tenants.slug INTO store_slug
    FROM platform.tenants AS tenants
    WHERE tenants.schema_name = p_schema;
    IF store_slug IS NULL OR NOT EXISTS (SELECT 1 FROM pg_namespace AS ns WHERE ns.nspname = p_schema) THEN
        RAISE EXCEPTION 'tenant schema % is not a store', p_schema
            USING ERRCODE = '42704';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM platform.cutover_rehearsals AS rehearsal WHERE rehearsal.slug = store_slug)
        AND (p_purpose <> 'demo'
            OR NOT EXISTS (SELECT 1 FROM platform.reserved_slugs AS reserved WHERE reserved.slug = store_slug AND reserved.kind = 'demo')) THEN
        RAISE EXCEPTION '% is a live store; its history is not loaded from here', store_slug
            USING ERRCODE = '42501';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND rolsuper) THEN
        RETURN NULL;
    END IF;
    keeper := 'tenant_owner_' || substr(p_schema, length('tenant_') + 1);
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = keeper) THEN
        RAISE EXCEPTION 'store owner role % is missing', keeper
            USING ERRCODE = '42704';
    END IF;

    RETURN keeper;
END;
$$;

-- Opens a replay for the rest of this transaction in a demo store or a store
-- being rehearsed, unless this transaction has one open already, so the demo
-- loads may post on the days their story happened. Installer only.
CREATE FUNCTION platform.open_store_replay(p_schema text, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    keeper text := platform.store_load_owner(p_schema, 'demo');
    creator text := current_user;
    already boolean;
BEGIN
    IF keeper IS NOT NULL THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT TRUE, SET FALSE', keeper, creator);
    END IF;
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %I.posting_backdates WHERE written_xid = pg_current_xact_id() AND kind = ''replay'')',
        p_schema
    ) INTO already;
    IF NOT already THEN
        EXECUTE format('SELECT %I.open_replay($1)', p_schema) USING p_reason;
    END IF;
    IF keeper IS NOT NULL THEN
        EXECUTE format('REVOKE %I FROM %I', keeper, creator);
    END IF;
END;
$_$;

-- Opens one cutover load day for this transaction in a store being rehearsed
-- (the store's open_load_day). Installer only.
CREATE FUNCTION platform.open_store_load_day(p_schema text, p_day date, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    keeper text := platform.store_load_owner(p_schema, 'cutover');
    creator text := current_user;
BEGIN
    IF keeper IS NOT NULL THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT TRUE, SET FALSE', keeper, creator);
    END IF;
    EXECUTE format('SELECT %I.open_load_day($1, $2)', p_schema) USING p_day, p_reason;
    IF keeper IS NOT NULL THEN
        EXECUTE format('REVOKE %I FROM %I', keeper, creator);
    END IF;
END;
$_$;

-- Records which PC1 records became which records in a store being rehearsed
-- (its cutover_source_keys): a JSON array of {source_table, source_id,
-- target_table, target_id}. The web cannot write that map. Installer only.
CREATE FUNCTION platform.record_cutover_keys(p_schema text, p_keys jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
DECLARE
    keeper text := platform.store_load_owner(p_schema, 'cutover');
    creator text := current_user;
BEGIN
    IF p_keys IS NULL OR jsonb_typeof(p_keys) <> 'array' THEN
        RAISE EXCEPTION 'the cutover keys are a JSON array'
            USING ERRCODE = '22023';
    END IF;
    IF keeper IS NOT NULL THEN
        EXECUTE format('GRANT %I TO %I WITH INHERIT TRUE, SET FALSE', keeper, creator);
    END IF;
    EXECUTE format(
        'INSERT INTO %I.cutover_source_keys (source_table, source_id, target_table, target_id)
         SELECT source_table, source_id, target_table, target_id
         FROM jsonb_to_recordset($1) AS key_row(source_table text, source_id text, target_table text, target_id uuid)',
        p_schema
    ) USING p_keys;
    IF keeper IS NOT NULL THEN
        EXECUTE format('REVOKE %I FROM %I', keeper, creator);
    END IF;
END;
$_$;

CREATE TABLE platform.tenants (
    id uuid NOT NULL,
    slug text NOT NULL,
    schema_name text NOT NULL,
    display_name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT tenants_name_chk CHECK (((display_name = btrim(display_name)) AND (display_name <> ''::text))),
    CONSTRAINT tenants_name_length_chk CHECK ((char_length(display_name) <= 120)),
    CONSTRAINT tenants_schema_chk CHECK ((schema_name ~ '^tenant_[0-9a-f]{32}$'::text)),
    CONSTRAINT tenants_slug_chk CHECK (((slug = btrim(slug)) AND (slug ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

-- One heartbeat row per worker name so idle passes do not flood worker_runs.
CREATE TABLE platform.worker_heartbeat (
    worker text NOT NULL,
    seen_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    last_jobs_finished integer DEFAULT 0 NOT NULL,
    last_jobs_failed integer DEFAULT 0 NOT NULL,
    CONSTRAINT worker_heartbeat_jobs_failed_chk CHECK ((last_jobs_failed >= 0)),
    CONSTRAINT worker_heartbeat_jobs_finished_chk CHECK ((last_jobs_finished >= 0)),
    CONSTRAINT worker_heartbeat_worker_chk CHECK (((worker = btrim(worker)) AND (char_length(worker) >= 1) AND (char_length(worker) <= 64)))
);

-- Record each php bin/work.php pass so operators can see the worker is alive.
CREATE TABLE platform.worker_runs (
    id uuid DEFAULT uuidv7() NOT NULL,
    worker text NOT NULL,
    started_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    finished_at timestamp with time zone,
    jobs_finished integer DEFAULT 0 NOT NULL,
    jobs_failed integer DEFAULT 0 NOT NULL,
    CONSTRAINT worker_runs_jobs_failed_chk CHECK ((jobs_failed >= 0)),
    CONSTRAINT worker_runs_jobs_finished_chk CHECK ((jobs_finished >= 0)),
    CONSTRAINT worker_runs_worker_chk CHECK (((worker = btrim(worker)) AND (char_length(worker) >= 1) AND (char_length(worker) <= 64)))
);

-- A zone listed here must be one Postgres knows.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM platform.store_time_zones AS listed
        WHERE NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names AS known WHERE known.name = listed.zone)
    ) THEN
        RAISE EXCEPTION 'a store time zone is not one the database knows';
    END IF;
END $$;

GRANT USAGE ON SCHEMA extensions TO PUBLIC;
GRANT USAGE ON SCHEMA platform TO pc2_app;
GRANT USAGE ON SCHEMA platform TO pc2_backup;
GRANT USAGE ON SCHEMA platform TO pc2_worker;
GRANT USAGE ON SCHEMA platform TO pc2_provisioner;
REVOKE ALL ON FUNCTION platform.add_mall_owner(mall_id uuid, owner_username text, owner_password_hash text, owner_email text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.add_mall_owner(mall_id uuid, owner_username text, owner_password_hash text, owner_email text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.add_signup_owner(p_tenant uuid, p_username text, p_hash text, p_email text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.add_signup_owner(p_tenant uuid, p_username text, p_hash text, p_email text) TO pc2_provisioner;
REVOKE ALL ON FUNCTION platform.admins_expire_password_resets() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.assert_own_tenant(p_tenant uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.clear_sign_in_directory(p_kind text, p_account_id uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.close_outbound_mail(p_id uuid, p_reason text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.close_outbound_mail(p_id uuid, p_reason text) TO pc2_worker;
GRANT ALL ON FUNCTION platform.create_poster(poster text) TO pc2_provisioner;
REVOKE ALL ON FUNCTION platform.enqueue_vendor_letter(letter_date date, letter_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.enqueue_vendor_letter(letter_date date, letter_id uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.expire_password_resets(p_tenant uuid, p_kind text, p_account uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.expire_password_resets(p_tenant uuid, p_kind text, p_account uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.file_outbound_mail(p_tenant text, p_mailbox text, p_purpose text, p_address text, p_subject text, p_body text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.file_outbound_mail(p_tenant text, p_mailbox text, p_purpose text, p_address text, p_subject text, p_body text) TO pc2_app;
GRANT ALL ON FUNCTION platform.file_outbound_mail(p_tenant text, p_mailbox text, p_purpose text, p_address text, p_subject text, p_body text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.grant_poster_platform(poster text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.grant_poster_platform(poster text) TO pc2_provisioner;
REVOKE ALL ON FUNCTION platform.job_attention(p_bucket text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.job_attention(p_bucket text) TO pc2_app;
GRANT ALL ON FUNCTION platform.job_attention(p_bucket text) TO pc2_worker;
GRANT SELECT,INSERT,UPDATE ON TABLE platform.jobs TO pc2_worker;
REVOKE ALL ON FUNCTION platform.job_open(job platform.jobs) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.job_open(job platform.jobs) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.latest_owner_backup(tenant uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.latest_owner_backup(tenant uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.mail_address_reserved(p_address text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.mail_caller_slug() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.mail_refusal(p_address text, p_production boolean, p_subject text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.mail_refusal(p_address text, p_production boolean, p_subject text) TO pc2_app;
GRANT ALL ON FUNCTION platform.mail_refusal(p_address text, p_production boolean, p_subject text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.held_mail() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.mail_owner_only_now() FROM PUBLIC;
REVOKE ALL ON TABLE platform.mail_owner_only FROM PUBLIC;
REVOKE ALL ON TABLE platform.mail_held FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.mark_mail_sent(p_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.mark_mail_sent(p_id uuid) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.migrate_tenant(p_schema text, p_sql text, p_file text, p_checksum text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.outbound_mail(p_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.outbound_mail(p_id uuid) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.overdue_jobs(p_tenant text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.overdue_jobs(p_tenant text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.owners_expire_password_resets() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.owners_refuse_staff_username() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.poster_tenant() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.probe_ban(p_address text, p_reason text, p_agent text, p_path text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.probe_ban(p_address text, p_reason text, p_agent text, p_path text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.probe_ban_summary(p_day date) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.probe_ban_summary(p_day date) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.probe_ban_summary_day() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.probe_ban_summary_day() TO pc2_worker;
REVOKE ALL ON FUNCTION platform.probe_hit(p_address text, p_agent text, p_path text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.probe_hit(p_address text, p_agent text, p_path text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.probe_rules_reject_zone() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.put_sign_in_directory(p_email text, p_tenant_id uuid, p_kind text, p_account_id uuid, p_username text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.queue_status() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.queue_status() TO pc2_app;
REVOKE ALL ON FUNCTION platform.record_owner_backup(tenant uuid, backup uuid, bytes bigint, digest text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.record_owner_backup(tenant uuid, backup uuid, bytes bigint, digest text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_admin_mfa_recovery_mutation() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_admin_mfa_recovery_mutation() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_admin_mfa_recovery_truncate() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_admin_mfa_recovery_truncate() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_admin_mfa_transition() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_admin_mfa_transition() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_email_change_guard() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.reject_email_change_mutation() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_email_change_mutation() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_email_change_truncate() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_email_change_truncate() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_guarded_function_change_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.reject_guarded_function_change_truncate() FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.reject_password_reset_mutation() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_password_reset_mutation() TO pc2_app;
REVOKE ALL ON FUNCTION platform.reject_password_reset_truncate() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.reject_password_reset_truncate() TO pc2_app;
REVOKE ALL ON FUNCTION platform.remove_mall_owner(mall_id uuid, owner_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.remove_mall_owner(mall_id uuid, owner_id uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.replace_guarded_function(p_name text, p_definition text, p_reason text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.retry_outbound_mail(p_id uuid, p_error text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.retry_outbound_mail(p_id uuid, p_error text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.seal_tenant(p_schema text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.seal_tenant(p_schema text) TO pc2_provisioner;
REVOKE ALL ON FUNCTION platform.sign_in_account(p_door text, p_email text, p_tenant uuid, p_username text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_account(p_door text, p_email text, p_tenant uuid, p_username text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.sign_in_begin(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_begin(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.sign_in_device_forget(p_tenant uuid, p_username text, p_device uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_device_forget(p_tenant uuid, p_username text, p_device uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.sign_in_device_list(p_tenant uuid, p_username text, p_current text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_device_list(p_tenant uuid, p_username text, p_current text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.sign_in_finish(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text, p_trusted boolean, p_outcome text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_finish(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text, p_device_hash text, p_trusted boolean, p_outcome text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.sign_in_reap() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_reap() TO pc2_worker;
REVOKE ALL ON FUNCTION platform.sign_in_reset(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.sign_in_reset(p_door text, p_email text, p_tenant uuid, p_username text, p_address text, p_user_agent text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_admin_create(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_admin_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_admin_create(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_admin_id uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_challenge(p_address text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_challenge(p_address text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_discard(p_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_discard(p_id uuid) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_reap() FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_reap() TO pc2_worker;
REVOKE ALL ON FUNCTION platform.signup_request(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_address text, p_seed text, p_nonce text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_request(p_email text, p_store_name text, p_time_zone text, p_password_hash text, p_token_hash text, p_address text, p_seed text, p_nonce text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_resend(p_id uuid, p_token_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_resend(p_id uuid, p_token_hash text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_state(p_token_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_state(p_token_hash text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.signup_verify(p_token_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.signup_verify(p_token_hash text) TO pc2_app;
REVOKE ALL ON FUNCTION platform.store_mail_name(p_schema text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.store_mail_name(p_schema text) TO pc2_app;
GRANT ALL ON FUNCTION platform.store_mail_name(p_schema text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.suppress_mail_address(p_address text, p_reason text, p_source text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.suppress_mail_address(p_address text, p_reason text, p_source text) TO pc2_app;
GRANT ALL ON FUNCTION platform.suppress_mail_address(p_address text, p_reason text, p_source text) TO pc2_worker;
REVOKE ALL ON FUNCTION platform.wipe_tenant(target_slug text) FROM PUBLIC;
GRANT ALL ON FUNCTION platform.wipe_tenant(target_slug text) TO pc2_app;
GRANT SELECT,INSERT ON TABLE platform.admin_audit TO pc2_app;
GRANT INSERT ON TABLE platform.admin_audit TO pc2_provisioner;
GRANT SELECT,INSERT,DELETE ON TABLE platform.admin_mfa_failures TO pc2_app;
GRANT SELECT,INSERT ON TABLE platform.admin_mfa_recovery_codes TO pc2_app;
GRANT UPDATE(used_at) ON TABLE platform.admin_mfa_recovery_codes TO pc2_app;
GRANT SELECT,INSERT,DELETE ON TABLE platform.admin_password_reset_requests TO pc2_app;
GRANT SELECT,INSERT ON TABLE platform.admin_password_resets TO pc2_app;
GRANT UPDATE(used_at) ON TABLE platform.admin_password_resets TO pc2_app;
GRANT SELECT,INSERT,DELETE ON TABLE platform.admin_wipe_failures TO pc2_app;
GRANT SELECT ON TABLE platform.admins TO pc2_app;
GRANT UPDATE(password_hash) ON TABLE platform.admins TO pc2_app;
GRANT UPDATE(credentials_version) ON TABLE platform.admins TO pc2_app;
GRANT UPDATE(mfa_secret) ON TABLE platform.admins TO pc2_app;
GRANT UPDATE(mfa_confirmed_at) ON TABLE platform.admins TO pc2_app;
GRANT UPDATE(mfa_last_used_step) ON TABLE platform.admins TO pc2_app;
GRANT SELECT,INSERT ON TABLE platform.email_changes TO pc2_app;
GRANT UPDATE(used_at) ON TABLE platform.email_changes TO pc2_app;
GRANT SELECT,UPDATE ON TABLE platform.mail_outbox TO pc2_worker;
GRANT SELECT ON TABLE platform.mail_rules TO pc2_app;
GRANT SELECT ON TABLE platform.mail_rules TO pc2_worker;
GRANT SELECT ON TABLE platform.owners TO pc2_app;
GRANT SELECT ON TABLE platform.owners TO pc2_backup;
GRANT UPDATE(password_hash) ON TABLE platform.owners TO pc2_app;
GRANT UPDATE(email) ON TABLE platform.owners TO pc2_app;
GRANT UPDATE(credentials_version) ON TABLE platform.owners TO pc2_app;
GRANT UPDATE(email_verified_at) ON TABLE platform.owners TO pc2_app;
GRANT UPDATE(can_sign_in) ON TABLE platform.owners TO pc2_app;
GRANT SELECT,INSERT,DELETE ON TABLE platform.password_reset_requests TO pc2_app;
GRANT SELECT,INSERT ON TABLE platform.password_resets TO pc2_app;
GRANT UPDATE(used_at) ON TABLE platform.password_resets TO pc2_app;
GRANT SELECT,DELETE ON TABLE platform.probe_bans TO pc2_app;
GRANT SELECT ON TABLE platform.probe_rules TO pc2_app;
GRANT SELECT,DELETE ON TABLE platform.probe_streaks TO pc2_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE platform.settings TO pc2_app;
GRANT SELECT ON TABLE platform.sign_in_attempts TO pc2_app;
GRANT SELECT ON TABLE platform.sign_in_directory TO pc2_app;
GRANT SELECT ON TABLE platform.sign_in_rules TO pc2_app;
GRANT SELECT ON TABLE platform.signup_reaped TO pc2_app;
GRANT SELECT ON TABLE platform.signup_rules TO pc2_app;
GRANT SELECT ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(id) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(id) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT(email) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(email) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT(store_name) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(store_name) ON TABLE platform.store_signups TO pc2_worker;
GRANT UPDATE(password_hash) ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(client_address) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(admin_id) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(admin_id) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT(status) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(status),UPDATE(status) ON TABLE platform.store_signups TO pc2_worker;
GRANT UPDATE(status) ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(created_at) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(expires_at) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(verified_at) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(verified_at) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT(provisioned_at) ON TABLE platform.store_signups TO pc2_app;
GRANT UPDATE(provisioned_at) ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(tenant_id) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(tenant_id) ON TABLE platform.store_signups TO pc2_worker;
GRANT UPDATE(tenant_id) ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(slug) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(slug) ON TABLE platform.store_signups TO pc2_worker;
GRANT UPDATE(slug) ON TABLE platform.store_signups TO pc2_provisioner;
GRANT SELECT(last_error) ON TABLE platform.store_signups TO pc2_app;
GRANT SELECT(last_error),UPDATE(last_error) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT(ready_mail_id),UPDATE(ready_mail_id) ON TABLE platform.store_signups TO pc2_worker;
GRANT SELECT ON TABLE platform.store_time_zones TO pc2_app;
GRANT SELECT ON TABLE platform.tenants TO pc2_app;
GRANT SELECT ON TABLE platform.tenants TO pc2_backup;
GRANT SELECT ON TABLE platform.tenants TO pc2_worker;
GRANT SELECT,INSERT ON TABLE platform.tenants TO pc2_provisioner;
GRANT UPDATE(display_name) ON TABLE platform.tenants TO pc2_app;
GRANT SELECT ON TABLE platform.worker_heartbeat TO pc2_app;
GRANT SELECT,INSERT,UPDATE ON TABLE platform.worker_heartbeat TO pc2_worker;
GRANT SELECT,DELETE ON TABLE platform.worker_runs TO pc2_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE platform.worker_runs TO pc2_worker;

-- Seed rows.

INSERT INTO platform.reserved_slugs (slug, kind, purpose) VALUES
    ('admin', 'platform', 'the empty 404 that counts as a probe'),
    ('assets', 'platform', 'the style sheets, scripts and pictures'),
    ('forgot', 'platform', 'the forgot-password page'),
    ('signup', 'platform', 'the create-your-store page'),
    ('mall', 'demo', 'the vendor-mall demo store, rebuilt by seed-mall and Reset Test Data'),
    ('shop', 'demo', 'the consignment demo store, rebuilt by seed-mall and Reset Test Data'),
    ('dev', 'demo', 'the developer store, rebuilt by seed-dev-tenant and Reset Test Data'),
    ('webprobe', 'demo', 'the store the HTTP, Codeception and browser tests rebuild'),
    ('race', 'demo', 'the store the race proofs rebuild'),
    ('proofsuite', 'demo', 'the store the SQL proofs build and remove'),
    ('wipeproof', 'demo', 'the store the wipe proof builds and removes'),
    ('proof-backup', 'demo', 'the store the backup proof builds and removes');
INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('test', 'Kept for testing (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('example', 'Kept for examples (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('invalid', 'Kept for names that can never work (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('localhost', 'Kept for the local computer (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('example.com', 'Kept for examples (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('example.net', 'Kept for examples (RFC 2606).');

INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('example.org', 'Kept for examples (RFC 2606).');

INSERT INTO platform.mail_rules (id, retry_after_minutes, give_up_after_hours, alert_after_minutes) VALUES (true, '{1,2,5,10,15,30,60}', 72, 15);

INSERT INTO platform.probe_rules (id, hit_limit, window_minutes, scanner_ban_minutes, strike_reset_days, streak_ban_minutes, summary_enabled, summary_hour, summary_time_zone) VALUES (true, 20, 10, '{15,60,1440}', 7, 15, true, 7, 'America/Los_Angeles');

-- Public store signup settings, owner email verification, and rate-limit storage.
INSERT INTO platform.settings (key, value) VALUES ('store_signup_enabled', 'false');

INSERT INTO platform.sign_in_rules (id, pair_limit, address_limit, email_soft_limit, window_minutes, attempts_kept_days, device_days) VALUES (true, 5, 40, 20, 15, 90, 180);

INSERT INTO platform.signup_rules (id, pending_hours, per_address_per_hour, per_email_per_hour, pending_cap_per_hour, proof_bits, proof_minutes, kept_days) VALUES (true, 24, 5, 3, 200, 18, 30, 30);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/New_York', 'Eastern', 1);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/Chicago', 'Central', 2);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/Denver', 'Mountain', 3);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/Phoenix', 'Arizona', 4);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/Los_Angeles', 'Pacific', 5);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('America/Anchorage', 'Alaska', 6);

INSERT INTO platform.store_time_zones (zone, label, sort_order) VALUES ('Pacific/Honolulu', 'Hawaii', 7);
ALTER TABLE ONLY platform.admin_audit
    ADD CONSTRAINT admin_audit_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admin_mfa_failures
    ADD CONSTRAINT admin_mfa_failures_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admin_mfa_recovery_codes
    ADD CONSTRAINT admin_mfa_recovery_codes_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admin_password_reset_requests
    ADD CONSTRAINT admin_password_reset_requests_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admin_password_resets
    ADD CONSTRAINT admin_password_resets_hash_key UNIQUE (token_hash);
ALTER TABLE ONLY platform.admin_password_resets
    ADD CONSTRAINT admin_password_resets_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admin_wipe_failures
    ADD CONSTRAINT admin_wipe_failures_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.admins
    ADD CONSTRAINT admins_email_key UNIQUE (email);
ALTER TABLE ONLY platform.admins
    ADD CONSTRAINT admins_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.email_changes
    ADD CONSTRAINT email_changes_hash_key UNIQUE (token_hash);
ALTER TABLE ONLY platform.email_changes
    ADD CONSTRAINT email_changes_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.guarded_function_changes
    ADD CONSTRAINT guarded_function_changes_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.jobs
    ADD CONSTRAINT jobs_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.mail_dev_recipients
    ADD CONSTRAINT mail_dev_recipients_pkey PRIMARY KEY (address);
ALTER TABLE ONLY platform.mail_held
    ADD CONSTRAINT mail_held_pkey PRIMARY KEY (id);

ALTER TABLE ONLY platform.mail_outbox
    ADD CONSTRAINT mail_outbox_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.mail_owner_only
    ADD CONSTRAINT mail_owner_only_pkey PRIMARY KEY (slug);

ALTER TABLE ONLY platform.mail_reserved_domains
    ADD CONSTRAINT mail_reserved_domains_pkey PRIMARY KEY (domain);
ALTER TABLE ONLY platform.mail_rules
    ADD CONSTRAINT mail_rules_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.mail_suppressions
    ADD CONSTRAINT mail_suppressions_pkey PRIMARY KEY (address);
ALTER TABLE ONLY platform.owner_backups
    ADD CONSTRAINT owner_backups_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.owners
    ADD CONSTRAINT owners_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.owners
    ADD CONSTRAINT owners_tenant_username_key UNIQUE (tenant_id, username);
ALTER TABLE ONLY platform.password_reset_requests
    ADD CONSTRAINT password_reset_requests_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.password_resets
    ADD CONSTRAINT password_resets_hash_key UNIQUE (token_hash);
ALTER TABLE ONLY platform.password_resets
    ADD CONSTRAINT password_resets_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.probe_bans
    ADD CONSTRAINT probe_bans_pkey PRIMARY KEY (client_address);
ALTER TABLE ONLY platform.probe_rules
    ADD CONSTRAINT probe_rules_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.probe_streaks
    ADD CONSTRAINT probe_streaks_pkey PRIMARY KEY (client_address);
ALTER TABLE ONLY platform.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (filename);
ALTER TABLE ONLY platform.settings
    ADD CONSTRAINT settings_pkey PRIMARY KEY (key);
ALTER TABLE ONLY platform.sign_in_attempts
    ADD CONSTRAINT sign_in_attempts_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.sign_in_devices
    ADD CONSTRAINT sign_in_devices_account_token_key UNIQUE (account_key, token_hash);
ALTER TABLE ONLY platform.sign_in_devices
    ADD CONSTRAINT sign_in_devices_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.sign_in_directory
    ADD CONSTRAINT sign_in_directory_pkey PRIMARY KEY (account_kind, account_id);
ALTER TABLE ONLY platform.sign_in_rules
    ADD CONSTRAINT sign_in_rules_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.signup_attempts
    ADD CONSTRAINT signup_attempts_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.signup_challenges
    ADD CONSTRAINT signup_challenges_pkey PRIMARY KEY (seed);
ALTER TABLE ONLY platform.signup_reaped
    ADD CONSTRAINT signup_reaped_pkey PRIMARY KEY (day);
ALTER TABLE ONLY platform.signup_rules
    ADD CONSTRAINT signup_rules_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.store_signups
    ADD CONSTRAINT store_signups_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.store_signups
    ADD CONSTRAINT store_signups_token_key UNIQUE (token_hash);
ALTER TABLE ONLY platform.store_time_zones
    ADD CONSTRAINT store_time_zones_order_key UNIQUE (sort_order);
ALTER TABLE ONLY platform.store_time_zones
    ADD CONSTRAINT store_time_zones_pkey PRIMARY KEY (zone);
ALTER TABLE ONLY platform.tenants
    ADD CONSTRAINT tenants_pkey PRIMARY KEY (id);
ALTER TABLE ONLY platform.tenants
    ADD CONSTRAINT tenants_schema_key UNIQUE (schema_name);
ALTER TABLE ONLY platform.tenants
    ADD CONSTRAINT tenants_slug_key UNIQUE (slug);

ALTER TABLE ONLY platform.reserved_slugs
    ADD CONSTRAINT reserved_slugs_pkey PRIMARY KEY (slug);

CREATE TRIGGER tenants_reserved_slug BEFORE INSERT OR UPDATE OF slug ON platform.tenants FOR EACH ROW EXECUTE FUNCTION platform.tenants_refuse_reserved_slug();

ALTER TABLE ONLY platform.cutover_rehearsals
    ADD CONSTRAINT cutover_rehearsals_pkey PRIMARY KEY (slug);

CREATE INDEX cutover_rehearsal_wipes_xid ON platform.cutover_rehearsal_wipes USING btree (written_xid, slug);

REVOKE ALL ON FUNCTION platform.tenants_refuse_reserved_slug() FROM PUBLIC;
REVOKE ALL ON TABLE platform.reserved_slugs FROM PUBLIC;
GRANT SELECT ON TABLE platform.reserved_slugs TO pc2_provisioner;
REVOKE ALL ON TABLE platform.cutover_rehearsals FROM PUBLIC;
GRANT SELECT ON TABLE platform.cutover_rehearsals TO pc2_provisioner;
REVOKE ALL ON TABLE platform.cutover_rehearsal_wipes FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.start_rehearsal(target_slug text, purpose text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.end_rehearsal(target_slug text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.wipe_rehearsal(target_slug text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.store_load_owner(p_schema text, p_purpose text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.open_store_replay(p_schema text, p_reason text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.open_store_load_day(p_schema text, p_day date, p_reason text) FROM PUBLIC;
REVOKE ALL ON FUNCTION platform.record_cutover_keys(p_schema text, p_keys jsonb) FROM PUBLIC;
ALTER TABLE ONLY platform.worker_heartbeat
    ADD CONSTRAINT worker_heartbeat_pkey PRIMARY KEY (worker);
ALTER TABLE ONLY platform.worker_runs
    ADD CONSTRAINT worker_runs_pkey PRIMARY KEY (id);

CREATE INDEX admin_audit_at ON platform.admin_audit USING btree (at DESC);

CREATE INDEX admin_mfa_failures_address ON platform.admin_mfa_failures USING btree (client_address, failed_at);

CREATE INDEX admin_mfa_failures_email ON platform.admin_mfa_failures USING btree (email, failed_at);

CREATE INDEX admin_mfa_failures_stale ON platform.admin_mfa_failures USING btree (failed_at);

CREATE INDEX admin_mfa_failures_window ON platform.admin_mfa_failures USING btree (email, client_address, failed_at);

CREATE INDEX admin_mfa_recovery_codes_admin ON platform.admin_mfa_recovery_codes USING btree (admin_id);

CREATE UNIQUE INDEX admin_mfa_recovery_codes_hash ON platform.admin_mfa_recovery_codes USING btree (admin_id, code_hash);

CREATE INDEX admin_password_reset_requests_address ON platform.admin_password_reset_requests USING btree (client_address, requested_at);

CREATE INDEX admin_password_reset_requests_stale ON platform.admin_password_reset_requests USING btree (requested_at);

CREATE INDEX admin_password_reset_requests_window ON platform.admin_password_reset_requests USING btree (email, requested_at);

CREATE INDEX admin_wipe_failures_address ON platform.admin_wipe_failures USING btree (client_address, failed_at);

CREATE INDEX admin_wipe_failures_pair ON platform.admin_wipe_failures USING btree (email, client_address, failed_at);

CREATE INDEX admin_wipe_failures_stale ON platform.admin_wipe_failures USING btree (failed_at);

CREATE INDEX email_changes_account ON platform.email_changes USING btree (tenant_id, account_kind, account_id);

CREATE UNIQUE INDEX jobs_tenant_kind_day_key ON platform.jobs USING btree (tenant, kind, ((payload ->> 'date'::text))) WHERE (((payload ->> 'letter'::text) IS NULL) AND ((payload ->> 'mail'::text) IS NULL));

CREATE UNIQUE INDEX jobs_tenant_kind_letter_key ON platform.jobs USING btree (tenant, kind, ((payload ->> 'letter'::text))) WHERE ((payload ->> 'letter'::text) IS NOT NULL);

-- One job per try of one mail. The first try has no 'try' key; each retry
-- that platform.retry_outbound_mail files names its try number.
CREATE UNIQUE INDEX jobs_tenant_kind_mail_key ON platform.jobs USING btree (tenant, kind, ((payload ->> 'mail'::text)), COALESCE((payload ->> 'try'::text), '0'::text)) WHERE ((payload ->> 'mail'::text) IS NOT NULL);

CREATE INDEX mail_outbox_waiting ON platform.mail_outbox USING btree (created_at) WHERE ((sent_at IS NULL) AND (closed_at IS NULL));

CREATE UNIQUE INDEX owners_email_key ON platform.owners USING btree (lower(email)) WHERE (email IS NOT NULL);

CREATE INDEX password_reset_requests_address ON platform.password_reset_requests USING btree (client_address, requested_at);

CREATE INDEX password_reset_requests_stale ON platform.password_reset_requests USING btree (requested_at);

CREATE INDEX password_reset_requests_window ON platform.password_reset_requests USING btree (tenant_id, username, requested_at);

CREATE INDEX password_resets_account ON platform.password_resets USING btree (tenant_id, account_kind, account_id);

CREATE INDEX sign_in_attempts_account ON platform.sign_in_attempts USING btree (account_key, attempted_at);

CREATE INDEX sign_in_attempts_address ON platform.sign_in_attempts USING btree (client_address, attempted_at);

CREATE INDEX sign_in_attempts_email ON platform.sign_in_attempts USING btree (email_tried, attempted_at);

CREATE INDEX sign_in_attempts_time ON platform.sign_in_attempts USING btree (attempted_at);

CREATE INDEX sign_in_devices_seen ON platform.sign_in_devices USING btree (last_seen_at);

CREATE INDEX sign_in_devices_tenant ON platform.sign_in_devices USING btree (tenant_id, username);

CREATE UNIQUE INDEX sign_in_directory_email_key ON platform.sign_in_directory USING btree (lower(email));

CREATE INDEX signup_attempts_email_window ON platform.signup_attempts USING btree (email, attempted_at);

CREATE INDEX signup_attempts_window ON platform.signup_attempts USING btree (client_address, attempted_at);

CREATE INDEX signup_challenges_open ON platform.signup_challenges USING btree (client_address, issued_at) WHERE (spent_at IS NULL);

CREATE INDEX store_signups_created ON platform.store_signups USING btree (created_at);

-- One open signup per email at a time.
CREATE UNIQUE INDEX store_signups_open_email ON platform.store_signups USING btree (email) WHERE (status = ANY (ARRAY['pending'::text, 'verified'::text, 'provisioning'::text, 'failed'::text]));

CREATE INDEX worker_runs_started_at_key ON platform.worker_runs USING btree (started_at DESC);

CREATE TRIGGER admin_audit_append_only BEFORE DELETE OR UPDATE ON platform.admin_audit FOR EACH ROW EXECUTE FUNCTION platform.reject_admin_audit_mutation();
ALTER TABLE platform.admin_audit ENABLE ALWAYS TRIGGER admin_audit_append_only;

CREATE TRIGGER admin_audit_no_truncate BEFORE TRUNCATE ON platform.admin_audit FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_admin_audit_truncate();
ALTER TABLE platform.admin_audit ENABLE ALWAYS TRIGGER admin_audit_no_truncate;

CREATE TRIGGER admin_mfa_recovery_append_only BEFORE DELETE OR UPDATE ON platform.admin_mfa_recovery_codes FOR EACH ROW EXECUTE FUNCTION platform.reject_admin_mfa_recovery_mutation();
ALTER TABLE platform.admin_mfa_recovery_codes ENABLE ALWAYS TRIGGER admin_mfa_recovery_append_only;

CREATE TRIGGER admin_mfa_recovery_no_truncate BEFORE TRUNCATE ON platform.admin_mfa_recovery_codes FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_admin_mfa_recovery_truncate();
ALTER TABLE platform.admin_mfa_recovery_codes ENABLE ALWAYS TRIGGER admin_mfa_recovery_no_truncate;

CREATE TRIGGER admin_mfa_transition BEFORE UPDATE ON platform.admins FOR EACH ROW EXECUTE FUNCTION platform.reject_admin_mfa_transition();
ALTER TABLE platform.admins ENABLE ALWAYS TRIGGER admin_mfa_transition;

CREATE TRIGGER admin_password_resets_append_only BEFORE DELETE OR UPDATE ON platform.admin_password_resets FOR EACH ROW EXECUTE FUNCTION platform.reject_admin_password_reset_mutation();
ALTER TABLE platform.admin_password_resets ENABLE ALWAYS TRIGGER admin_password_resets_append_only;

CREATE TRIGGER admin_password_resets_no_truncate BEFORE TRUNCATE ON platform.admin_password_resets FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_admin_password_reset_truncate();
ALTER TABLE platform.admin_password_resets ENABLE ALWAYS TRIGGER admin_password_resets_no_truncate;

CREATE TRIGGER admins_expire_password_resets AFTER UPDATE OF password_hash, email ON platform.admins FOR EACH ROW WHEN (((old.password_hash IS DISTINCT FROM new.password_hash) OR (old.email IS DISTINCT FROM new.email))) EXECUTE FUNCTION platform.admins_expire_password_resets();

CREATE TRIGGER email_changes_append_only BEFORE DELETE OR UPDATE ON platform.email_changes FOR EACH ROW EXECUTE FUNCTION platform.reject_email_change_mutation();
ALTER TABLE platform.email_changes ENABLE ALWAYS TRIGGER email_changes_append_only;

CREATE TRIGGER email_changes_no_truncate BEFORE TRUNCATE ON platform.email_changes FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_email_change_truncate();
ALTER TABLE platform.email_changes ENABLE ALWAYS TRIGGER email_changes_no_truncate;

CREATE TRIGGER guarded_function_changes_append_only BEFORE DELETE OR UPDATE ON platform.guarded_function_changes FOR EACH ROW EXECUTE FUNCTION platform.reject_guarded_function_change_mutation();
ALTER TABLE platform.guarded_function_changes ENABLE ALWAYS TRIGGER guarded_function_changes_append_only;

CREATE TRIGGER guarded_function_changes_no_truncate BEFORE TRUNCATE ON platform.guarded_function_changes FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_guarded_function_change_truncate();
ALTER TABLE platform.guarded_function_changes ENABLE ALWAYS TRIGGER guarded_function_changes_no_truncate;

CREATE TRIGGER owner_backups_append_only BEFORE DELETE OR UPDATE ON platform.owner_backups FOR EACH ROW EXECUTE FUNCTION platform.reject_owner_backup_mutation();
ALTER TABLE platform.owner_backups ENABLE ALWAYS TRIGGER owner_backups_append_only;

CREATE TRIGGER owner_backups_assign_time BEFORE INSERT ON platform.owner_backups FOR EACH ROW EXECUTE FUNCTION platform.assign_owner_backup_time();

CREATE TRIGGER owner_backups_no_truncate BEFORE TRUNCATE ON platform.owner_backups FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_owner_backup_truncate();
ALTER TABLE platform.owner_backups ENABLE ALWAYS TRIGGER owner_backups_no_truncate;

CREATE TRIGGER owners_expire_password_resets AFTER UPDATE OF password_hash, email ON platform.owners FOR EACH ROW WHEN (((old.password_hash IS DISTINCT FROM new.password_hash) OR (old.email IS DISTINCT FROM new.email))) EXECUTE FUNCTION platform.owners_expire_password_resets();

CREATE TRIGGER owners_refuse_staff_username BEFORE INSERT OR UPDATE OF username, tenant_id ON platform.owners FOR EACH ROW EXECUTE FUNCTION platform.owners_refuse_staff_username();

CREATE TRIGGER owners_sign_in_directory AFTER INSERT OR UPDATE OF email, username, tenant_id ON platform.owners FOR EACH ROW EXECUTE FUNCTION platform.owners_sign_in_directory();

CREATE TRIGGER owners_sign_in_directory_delete AFTER DELETE ON platform.owners FOR EACH ROW EXECUTE FUNCTION platform.owners_sign_in_directory();

CREATE TRIGGER password_resets_append_only BEFORE DELETE OR UPDATE ON platform.password_resets FOR EACH ROW EXECUTE FUNCTION platform.reject_password_reset_mutation();
ALTER TABLE platform.password_resets ENABLE ALWAYS TRIGGER password_resets_append_only;

CREATE TRIGGER password_resets_no_truncate BEFORE TRUNCATE ON platform.password_resets FOR EACH STATEMENT EXECUTE FUNCTION platform.reject_password_reset_truncate();
ALTER TABLE platform.password_resets ENABLE ALWAYS TRIGGER password_resets_no_truncate;

CREATE TRIGGER probe_rules_zone BEFORE INSERT OR UPDATE OF summary_time_zone ON platform.probe_rules FOR EACH ROW EXECUTE FUNCTION platform.probe_rules_reject_zone();

CREATE TRIGGER store_signups_guard BEFORE UPDATE ON platform.store_signups FOR EACH ROW EXECUTE FUNCTION platform.store_signups_guard();
ALTER TABLE platform.store_signups ENABLE ALWAYS TRIGGER store_signups_guard;
ALTER TABLE ONLY platform.admin_audit
    ADD CONSTRAINT admin_audit_admin_id_fkey FOREIGN KEY (admin_id) REFERENCES platform.admins(id);
ALTER TABLE ONLY platform.admin_mfa_recovery_codes
    ADD CONSTRAINT admin_mfa_recovery_codes_admin_id_fkey FOREIGN KEY (admin_id) REFERENCES platform.admins(id);
ALTER TABLE ONLY platform.admin_password_resets
    ADD CONSTRAINT admin_password_resets_account_id_fkey FOREIGN KEY (account_id) REFERENCES platform.admins(id);
ALTER TABLE ONLY platform.owners
    ADD CONSTRAINT owners_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES platform.tenants(id);
ALTER TABLE ONLY platform.password_reset_requests
    ADD CONSTRAINT password_reset_requests_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES platform.tenants(id);
ALTER TABLE ONLY platform.sign_in_devices
    ADD CONSTRAINT sign_in_devices_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES platform.tenants(id);
ALTER TABLE ONLY platform.sign_in_directory
    ADD CONSTRAINT sign_in_directory_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES platform.tenants(id);
ALTER TABLE ONLY platform.store_signups
    ADD CONSTRAINT store_signups_time_zone_fkey FOREIGN KEY (time_zone) REFERENCES platform.store_time_zones(zone);
CREATE EVENT TRIGGER platform_reject_admin_append_only_change ON ddl_command_end
         WHEN TAG IN ('ALTER FUNCTION', 'ALTER ROUTINE', 'ALTER TABLE', 'CREATE FUNCTION')
   EXECUTE FUNCTION platform.reject_admin_append_only_guard();
ALTER EVENT TRIGGER platform_reject_admin_append_only_change ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_admin_append_only_drop ON sql_drop
         WHEN TAG IN ('DROP FUNCTION', 'DROP TRIGGER')
   EXECUTE FUNCTION platform.reject_admin_append_only_guard();
ALTER EVENT TRIGGER platform_reject_admin_append_only_drop ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_append_only_trigger_change ON ddl_command_end
         WHEN TAG IN ('ALTER TABLE')
   EXECUTE FUNCTION platform.reject_append_only_trigger_change();
ALTER EVENT TRIGGER platform_reject_append_only_trigger_change ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_append_only_trigger_drop ON sql_drop
         WHEN TAG IN ('DROP FUNCTION', 'DROP TRIGGER')
   EXECUTE FUNCTION platform.reject_append_only_trigger_change();
ALTER EVENT TRIGGER platform_reject_append_only_trigger_drop ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_email_change_change ON ddl_command_end
         WHEN TAG IN ('ALTER FUNCTION', 'ALTER ROUTINE', 'ALTER TABLE', 'CREATE FUNCTION')
   EXECUTE FUNCTION platform.reject_email_change_guard();
ALTER EVENT TRIGGER platform_reject_email_change_change ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_email_change_drop ON sql_drop
         WHEN TAG IN ('DROP FUNCTION', 'DROP TRIGGER')
   EXECUTE FUNCTION platform.reject_email_change_guard();
ALTER EVENT TRIGGER platform_reject_email_change_drop ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_guard_function_again ON ddl_command_end
         WHEN TAG IN ('CREATE FUNCTION')
   EXECUTE FUNCTION platform.reject_guard_function_again();
ALTER EVENT TRIGGER platform_reject_guard_function_again ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_guard_function_replace ON ddl_command_end
         WHEN TAG IN ('CREATE FUNCTION')
   EXECUTE FUNCTION platform.reject_guard_function_replace();
ALTER EVENT TRIGGER platform_reject_guard_function_replace ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_password_reset_change ON ddl_command_end
         WHEN TAG IN ('ALTER FUNCTION', 'ALTER ROUTINE', 'ALTER TABLE', 'CREATE FUNCTION')
   EXECUTE FUNCTION platform.reject_password_reset_guard();
ALTER EVENT TRIGGER platform_reject_password_reset_change ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_password_reset_drop ON sql_drop
         WHEN TAG IN ('DROP FUNCTION', 'DROP TRIGGER')
   EXECUTE FUNCTION platform.reject_password_reset_guard();
ALTER EVENT TRIGGER platform_reject_password_reset_drop ENABLE ALWAYS;

CREATE EVENT TRIGGER platform_reject_tenant_trigger_rename_or_rule ON ddl_command_end
         WHEN TAG IN ('ALTER TRIGGER', 'CREATE RULE', 'ALTER RULE')
   EXECUTE FUNCTION platform.reject_tenant_trigger_rename_or_rule();
ALTER EVENT TRIGGER platform_reject_tenant_trigger_rename_or_rule ENABLE ALWAYS;
