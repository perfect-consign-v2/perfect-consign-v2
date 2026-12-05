-- Proof that a store seals when the installer is not a superuser, as on a
-- hosted Postgres such as Neon, where the database owner has CREATEROLE but
-- not SUPERUSER. Postgres 16+ makes such a creator an ADMIN member of every
-- role it creates, with SET and INHERIT off.
-- 1. platform.seal_tenant, owned by such an installer, hands a store's schema,
--    tables and functions to tenant_owner_<hex>.
-- 2. Afterwards the owner role's only member is its creator, ADMIN only: no
--    login can SET or inherit it, and the installer cannot read the store.
-- 3. The lent CREATE on the database is taken back, and a second seal (after a
--    tenant migration) works the same way.
-- 4. A member that can SET the owner, or any member but the creator, is refused.
-- 5. platform.create_poster, owned by such an installer, leaves the installer
--    able to SET the poster (to load the store's books as it), without
--    inheriting it, and lets the web and worker logins switch to it.
-- 6. The installer reads only the store columns its own platform functions
--    read (a staff sign-in name), not a password or the books.
-- 7. platform.migrate_tenant, owned by such an installer, changes a sealed
--    store's tables and records the migration; sealing again leaves the owner
--    with its creator as an ADMIN-only member.
-- 8. platform.open_store_replay, open_store_load_day and record_cutover_keys,
--    owned by such an installer, refuse a live store; for a store being
--    rehearsed they run the store's owner-only load functions as its owner,
--    open one replay per transaction, and leave the owner with its creator as
--    an ADMIN-only member, the installer still unable to read the books.
-- 9. platform.wipe_tenant, owned by such an installer, removes a sealed store,
--    its owner role and its poster.
-- One transaction, then ROLLBACK.

BEGIN;

CREATE ROLE seal_proof_installer NOLOGIN CREATEROLE NOSUPERUSER;
CREATE ROLE seal_proof_other NOLOGIN;
ALTER FUNCTION platform.create_poster(text) OWNER TO seal_proof_installer;
SELECT platform.create_poster('poster_5ea100000000400080000000000beef1');

DO $$
DECLARE
    poster text := 'poster_5ea100000000400080000000000beef1';
BEGIN
    IF NOT pg_has_role('seal_proof_installer', poster, 'SET')
        OR pg_has_role('seal_proof_installer', poster, 'USAGE') THEN
        RAISE EXCEPTION 'a hosted installer cannot SET the poster it made, or inherits it';
    END IF;
    IF (EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_app') AND NOT pg_has_role('pc2_app', poster, 'SET'))
        OR (EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pc2_worker') AND NOT pg_has_role('pc2_worker', poster, 'SET')) THEN
        RAISE EXCEPTION 'the web or worker login cannot switch to the poster';
    END IF;
END;
$$;

INSERT INTO platform.tenants (id, slug, schema_name, display_name)
VALUES (
    '5ea10000-0000-4000-8000-0000000beef1',
    'seal-proof',
    'tenant_5ea100000000400080000000000beef1',
    'Seal proof'
);

CREATE SCHEMA tenant_5ea100000000400080000000000beef1;
CREATE TABLE tenant_5ea100000000400080000000000beef1.ledger_rows (id integer PRIMARY KEY);
CREATE TABLE tenant_5ea100000000400080000000000beef1.staff (username text, password_hash text);
CREATE TABLE tenant_5ea100000000400080000000000beef1.schema_migrations (filename text PRIMARY KEY, checksum text NOT NULL);
CREATE FUNCTION tenant_5ea100000000400080000000000beef1.row_count() RETURNS bigint
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS 'SELECT count(*) FROM tenant_5ea100000000400080000000000beef1.ledger_rows';
ALTER SCHEMA tenant_5ea100000000400080000000000beef1 OWNER TO seal_proof_installer;
ALTER TABLE tenant_5ea100000000400080000000000beef1.ledger_rows OWNER TO seal_proof_installer;
ALTER TABLE tenant_5ea100000000400080000000000beef1.staff OWNER TO seal_proof_installer;
ALTER TABLE tenant_5ea100000000400080000000000beef1.schema_migrations OWNER TO seal_proof_installer;
ALTER FUNCTION tenant_5ea100000000400080000000000beef1.row_count() OWNER TO seal_proof_installer;

-- What a hosted database owner holds on the platform it installed.
GRANT USAGE ON SCHEMA platform TO seal_proof_installer WITH GRANT OPTION;
GRANT SELECT, DELETE ON ALL TABLES IN SCHEMA platform TO seal_proof_installer WITH GRANT OPTION;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA platform TO seal_proof_installer WITH GRANT OPTION;
DO $$
BEGIN
    EXECUTE format('GRANT CREATE ON DATABASE %I TO seal_proof_installer WITH GRANT OPTION', current_database());
END;
$$;
ALTER FUNCTION platform.seal_tenant(text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.wipe_tenant(text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.migrate_tenant(text, text, text, text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.store_load_owner(text, text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.open_store_replay(text, text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.open_store_load_day(text, date, text) OWNER TO seal_proof_installer;
ALTER FUNCTION platform.record_cutover_keys(text, jsonb) OWNER TO seal_proof_installer;

DO $$
DECLARE
    store text := 'tenant_5ea100000000400080000000000beef1';
    keeper text := 'tenant_owner_5ea100000000400080000000000beef1';
    members text;
BEGIN
    PERFORM platform.seal_tenant(store);

    IF (SELECT nspowner::regrole::text FROM pg_namespace WHERE nspname = store) IS DISTINCT FROM keeper
        OR (SELECT relowner::regrole::text FROM pg_class WHERE oid = (store || '.ledger_rows')::regclass) IS DISTINCT FROM keeper
        OR (SELECT proowner::regrole::text FROM pg_proc WHERE oid = (store || '.row_count()')::regprocedure) IS DISTINCT FROM keeper THEN
        RAISE EXCEPTION 'a hosted installer did not hand the store to its owner';
    END IF;

    SELECT string_agg(
        holder.rolname || ' admin=' || membership.admin_option
            || ' inherit=' || membership.inherit_option || ' set=' || membership.set_option,
        '; '
    )
    INTO members
    FROM pg_auth_members AS membership
    JOIN pg_roles AS holder ON holder.oid = membership.member
    WHERE membership.roleid = keeper::regrole;
    IF members IS DISTINCT FROM 'seal_proof_installer admin=true inherit=false set=false' THEN
        RAISE EXCEPTION 'the store owner role kept members it should not: %', members;
    END IF;
    IF has_database_privilege(keeper, current_database(), 'CREATE') THEN
        RAISE EXCEPTION 'the store owner kept CREATE on the database';
    END IF;
    IF has_table_privilege('seal_proof_installer', store || '.ledger_rows', 'SELECT')
        OR pg_has_role('seal_proof_installer', keeper, 'USAGE') THEN
        RAISE EXCEPTION 'the installer can still act as the store owner';
    END IF;
    IF NOT has_column_privilege('seal_proof_installer', store || '.staff', 'username', 'SELECT')
        OR has_column_privilege('seal_proof_installer', store || '.staff', 'password_hash', 'SELECT') THEN
        RAISE EXCEPTION 'the installer does not read just the store columns the platform checks';
    END IF;

    -- A tenant migration seals again.
    PERFORM platform.seal_tenant(store);
    IF (SELECT count(*) FROM pg_auth_members WHERE roleid = keeper::regrole) <> 1 THEN
        RAISE EXCEPTION 'a second seal left the owner role with extra members';
    END IF;

    -- A member that can SET the owner is refused.
    BEGIN
        EXECUTE format('GRANT %I TO seal_proof_installer WITH SET TRUE', keeper);
        PERFORM platform.seal_tenant(store);
        RAISE EXCEPTION 'a store sealed while the installer could SET its owner';
    EXCEPTION
        WHEN insufficient_privilege THEN
            IF SQLERRM <> 'store owner role ' || keeper || ' has members' THEN
                RAISE;
            END IF;
    END;

    -- Any member but the creator is refused, even with ADMIN only.
    BEGIN
        EXECUTE format('GRANT %I TO seal_proof_other WITH ADMIN TRUE, INHERIT FALSE, SET FALSE', keeper);
        PERFORM platform.seal_tenant(store);
        RAISE EXCEPTION 'a store sealed while another role was a member of its owner';
    EXCEPTION
        WHEN insufficient_privilege THEN
            IF SQLERRM <> 'store owner role ' || keeper || ' has members' THEN
                RAISE;
            END IF;
    END;

    -- A hosted installer migrates the sealed store.
    PERFORM platform.migrate_tenant(
        store,
        'ALTER TABLE ledger_rows ADD COLUMN note text; CREATE TABLE ledger_notes (id integer PRIMARY KEY)',
        '999_seal_proof.sql',
        'proof'
    );
    PERFORM platform.seal_tenant(store);
    IF NOT EXISTS (
            SELECT 1 FROM pg_attribute
            WHERE attrelid = (store || '.ledger_rows')::regclass AND attname = 'note'
        )
        OR (SELECT relowner::regrole::text FROM pg_class WHERE oid = (store || '.ledger_notes')::regclass) IS DISTINCT FROM keeper
        OR NOT has_table_privilege('pc2_backup', store || '.ledger_notes', 'SELECT') THEN
        RAISE EXCEPTION 'a hosted installer did not migrate the sealed store';
    END IF;
    EXECUTE format('SELECT checksum FROM %I.schema_migrations WHERE filename = %L', store, '999_seal_proof.sql')
        INTO members;
    IF members IS DISTINCT FROM 'proof' THEN
        RAISE EXCEPTION 'a hosted migration was not recorded';
    END IF;
    SELECT string_agg(
        holder.rolname || ' admin=' || membership.admin_option
            || ' inherit=' || membership.inherit_option || ' set=' || membership.set_option,
        '; '
    )
    INTO members
    FROM pg_auth_members AS membership
    JOIN pg_roles AS holder ON holder.oid = membership.member
    WHERE membership.roleid = keeper::regrole;
    IF members IS DISTINCT FROM 'seal_proof_installer admin=true inherit=false set=false' THEN
        RAISE EXCEPTION 'a hosted migration left the store owner with members: %', members;
    END IF;

    -- A hosted installer loads a store's history only while it is rehearsed,
    -- through the store's owner-only functions, and gives the owner back.
    PERFORM platform.migrate_tenant(
        store,
        $sql$
        CREATE TABLE posting_backdates (
            kind text NOT NULL,
            reason text NOT NULL,
            written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL
        );
        CREATE TABLE load_days (day date NOT NULL, reason text NOT NULL);
        CREATE TABLE cutover_source_keys (
            source_table text NOT NULL,
            source_id text NOT NULL,
            target_table text NOT NULL,
            target_id uuid NOT NULL
        );
        CREATE FUNCTION open_replay(reason text) RETURNS uuid
            LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
            AS $f$
        BEGIN
            INSERT INTO tenant_5ea100000000400080000000000beef1.posting_backdates (kind, reason) VALUES ('replay', reason);
            RETURN gen_random_uuid();
        END;
        $f$;
        CREATE FUNCTION open_load_day(load_day date, reason text) RETURNS void
            LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
            AS $f$
        BEGIN
            INSERT INTO tenant_5ea100000000400080000000000beef1.load_days (day, reason) VALUES (load_day, reason);
            PERFORM tenant_5ea100000000400080000000000beef1.open_replay(reason);
        END;
        $f$;
        REVOKE ALL ON FUNCTION open_replay(text) FROM PUBLIC;
        REVOKE ALL ON FUNCTION open_load_day(date, text) FROM PUBLIC;
        $sql$,
        '998_seal_proof_load.sql',
        'proof'
    );
    PERFORM platform.seal_tenant(store);

    BEGIN
        PERFORM platform.open_store_replay(store, 'demo load');
        RAISE EXCEPTION 'a hosted installer opened a replay in a live store';
    EXCEPTION
        WHEN insufficient_privilege THEN
            IF SQLERRM <> 'seal-proof is a live store; its history is not loaded from here' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM platform.open_store_load_day(store, DATE '2026-11-02', 'cutover load');
        RAISE EXCEPTION 'a hosted installer opened a load day in a live store';
    EXCEPTION
        WHEN insufficient_privilege THEN
            IF SQLERRM <> 'seal-proof is a live store; its history is not loaded from here' THEN
                RAISE;
            END IF;
    END;
    BEGIN
        PERFORM platform.record_cutover_keys(store, '[]'::jsonb);
        RAISE EXCEPTION 'a hosted installer wrote cutover keys in a live store';
    EXCEPTION
        WHEN insufficient_privilege THEN
            IF SQLERRM <> 'seal-proof is a live store; its history is not loaded from here' THEN
                RAISE;
            END IF;
    END;

    PERFORM platform.start_rehearsal('seal-proof', 'proof of the load door');
    PERFORM platform.open_store_replay(store, 'demo load');
    IF pg_has_role('seal_proof_installer', keeper, 'USAGE') OR pg_has_role('seal_proof_installer', keeper, 'SET') THEN
        RAISE EXCEPTION '% kept the store owner lent to the installer', 'open_store_replay';
    END IF;
    PERFORM platform.open_store_replay(store, 'demo load');
    IF pg_has_role('seal_proof_installer', keeper, 'USAGE') OR pg_has_role('seal_proof_installer', keeper, 'SET') THEN
        RAISE EXCEPTION '% kept the store owner lent to the installer', 'a second open_store_replay';
    END IF;
    PERFORM platform.open_store_load_day(store, DATE '2026-11-02', 'cutover load');
    IF pg_has_role('seal_proof_installer', keeper, 'USAGE') OR pg_has_role('seal_proof_installer', keeper, 'SET') THEN
        RAISE EXCEPTION '% kept the store owner lent to the installer', 'open_store_load_day';
    END IF;
    PERFORM platform.record_cutover_keys(
        store,
        '[{"source_table": "consignors", "source_id": "pc1-1", "target_table": "vendors", "target_id": "5ea10000-0000-4000-8000-0000000beef2"}]'::jsonb
    );
    IF pg_has_role('seal_proof_installer', keeper, 'USAGE') OR pg_has_role('seal_proof_installer', keeper, 'SET') THEN
        RAISE EXCEPTION '% kept the store owner lent to the installer', 'record_cutover_keys';
    END IF;
    BEGIN
        PERFORM platform.record_cutover_keys(store, '{"source_table": "consignors"}'::jsonb);
        RAISE EXCEPTION 'cutover keys that are not a list were written';
    EXCEPTION
        WHEN invalid_parameter_value THEN
            NULL;
    END;
    EXECUTE format(
        'SELECT string_agg(kind || '':'' || reason, '','' ORDER BY reason) FROM %I.posting_backdates WHERE written_xid = pg_current_xact_id()',
        store
    ) INTO members;
    IF members IS DISTINCT FROM 'replay:cutover load,replay:demo load' THEN
        RAISE EXCEPTION 'the load door opened the wrong replays: %', members;
    END IF;
    EXECUTE format('SELECT day::text || '' '' || reason FROM %I.load_days', store) INTO members;
    IF members IS DISTINCT FROM '2026-11-02 cutover load' THEN
        RAISE EXCEPTION 'the load door did not open the load day: %', members;
    END IF;
    EXECUTE format('SELECT source_id || '' '' || target_id FROM %I.cutover_source_keys', store) INTO members;
    IF members IS DISTINCT FROM 'pc1-1 5ea10000-0000-4000-8000-0000000beef2' THEN
        RAISE EXCEPTION 'the load door did not record the cutover key: %', members;
    END IF;
    SELECT string_agg(
        holder.rolname || ' admin=' || membership.admin_option
            || ' inherit=' || membership.inherit_option || ' set=' || membership.set_option,
        '; '
    )
    INTO members
    FROM pg_auth_members AS membership
    JOIN pg_roles AS holder ON holder.oid = membership.member
    WHERE membership.roleid = keeper::regrole;
    IF members IS DISTINCT FROM 'seal_proof_installer admin=true inherit=false set=false' THEN
        RAISE EXCEPTION 'the load door left the store owner with members: %', members;
    END IF;
    IF has_table_privilege('seal_proof_installer', store || '.posting_backdates', 'SELECT')
        OR has_function_privilege('seal_proof_installer', store || '.open_replay(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'the load door left the installer able to act as the store owner';
    END IF;
    IF has_function_privilege('poster_5ea100000000400080000000000beef1', 'platform.open_store_replay(text, text)', 'EXECUTE')
        OR has_function_privilege('poster_5ea100000000400080000000000beef1', 'platform.open_store_load_day(text, date, text)', 'EXECUTE')
        OR has_function_privilege('poster_5ea100000000400080000000000beef1', 'platform.record_cutover_keys(text, jsonb)', 'EXECUTE') THEN
        RAISE EXCEPTION 'a store poster can reach the load door';
    END IF;
    PERFORM platform.end_rehearsal('seal-proof');

    -- A hosted installer removes the sealed store.
    PERFORM platform.wipe_tenant('seal-proof');
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = store)
        OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN (keeper, 'poster_5ea100000000400080000000000beef1'))
        OR EXISTS (SELECT 1 FROM platform.tenants WHERE slug = 'seal-proof') THEN
        RAISE EXCEPTION 'a hosted installer could not remove a sealed store';
    END IF;
END;
$$;

ROLLBACK;
