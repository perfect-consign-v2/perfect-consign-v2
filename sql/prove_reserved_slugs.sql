-- No store takes a reserved address. A platform word is refused for every
-- store; a demo address is refused to the worker that builds customers'
-- stores (stall_provisioner), so a store named "Shop" or "Mall" can never be
-- one that a script wipes and rebuilds. The script rolls back.

BEGIN;

DO $$
BEGIN
    BEGIN
        INSERT INTO platform.tenants (id, slug, schema_name, display_name)
        VALUES (gen_random_uuid(), 'signup', 'tenant_' || repeat('a', 32), 'Signup');
        RAISE EXCEPTION 'a store took a platform address';
    EXCEPTION
        WHEN SQLSTATE '23514' THEN
            IF SQLERRM <> 'signup is reserved for the platform' THEN
                RAISE;
            END IF;
    END;

    SET LOCAL ROLE stall_provisioner;
    BEGIN
        INSERT INTO platform.tenants (id, slug, schema_name, display_name)
        VALUES (gen_random_uuid(), 'shop', 'tenant_' || repeat('b', 32), 'Shop');
        RAISE EXCEPTION 'the store builder took a demo address';
    EXCEPTION
        WHEN SQLSTATE '23514' THEN
            IF SQLERRM <> 'shop is kept for a demo store' THEN
                RAISE;
            END IF;
    END;
    RESET ROLE;

    IF (SELECT count(*) FROM platform.reserved_slugs WHERE kind = 'demo') < 1
       OR EXISTS (
           SELECT 1 FROM platform.reserved_slugs
           WHERE slug IN ('admin', 'assets', 'forgot', 'signup') AND kind <> 'platform'
       ) THEN
        RAISE EXCEPTION 'the reserved addresses are not listed';
    END IF;
    IF has_table_privilege('stall_app', 'platform.reserved_slugs', 'INSERT')
       OR has_table_privilege('stall_provisioner', 'platform.reserved_slugs', 'INSERT') THEN
        RAISE EXCEPTION 'the web or the store builder can change the reserved addresses';
    END IF;
END $$;

ROLLBACK;
