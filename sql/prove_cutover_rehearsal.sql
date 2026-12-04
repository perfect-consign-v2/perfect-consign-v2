-- A store being rehearsed for its move from PC1. Only the cutover rebuild
-- (wipe_rehearsal, run by the installer) can wipe it: the web's Admin delete
-- (wipe_tenant as pc2_app) is refused, a rebuild's evidence from another
-- transaction does not count, the signup worker cannot take its address, and
-- the web cannot start or end a rehearsal. The script rolls back.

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

GRANT EXECUTE ON FUNCTION pg_temp.refused(text, text, text) TO pc2_app, pc2_provisioner;

SELECT platform.start_rehearsal('rehearsed', 'proof of the rehearsal flag');
SELECT platform.start_rehearsal('rehearsed', 'a second start changes nothing');

DO $$
BEGIN
    IF (SELECT purpose FROM platform.cutover_rehearsals WHERE slug = 'rehearsed') <> 'proof of the rehearsal flag' THEN
        RAISE EXCEPTION 'the rehearsal was not kept as started';
    END IF;
    -- The web's Admin delete is refused, and the web cannot change the flag.
    SET LOCAL ROLE pc2_app;
    PERFORM pg_temp.refused('SELECT platform.wipe_tenant(''rehearsed'')', '42501', 'only the cutover rebuild can wipe it');
    PERFORM pg_temp.refused('SELECT platform.wipe_rehearsal(''rehearsed'')', '42501', 'permission denied');
    PERFORM pg_temp.refused('SELECT platform.start_rehearsal(''other'', ''sneak'')', '42501', 'permission denied');
    PERFORM pg_temp.refused('SELECT platform.end_rehearsal(''rehearsed'')', '42501', 'permission denied');
    PERFORM pg_temp.refused('DELETE FROM platform.cutover_rehearsals', '42501', 'permission denied');
    PERFORM pg_temp.refused('INSERT INTO platform.cutover_rehearsal_wipes (slug) VALUES (''rehearsed'')', '42501', 'permission denied');
    RESET ROLE;
    -- The signup worker cannot take the address.
    SET LOCAL ROLE pc2_provisioner;
    PERFORM pg_temp.refused(
        'INSERT INTO platform.tenants (id, slug, schema_name, display_name) VALUES (uuidv7(), ''rehearsed'', ''tenant_' || repeat('e', 32) || ''', ''Stolen'')',
        '23514', 'kept for a store moving from PC1'
    );
    RESET ROLE;
END $$;

-- A rebuild's evidence from another transaction does not count.
INSERT INTO platform.cutover_rehearsal_wipes (slug, written_xid) VALUES ('rehearsed', '1'::xid8);

DO $$
BEGIN
    PERFORM pg_temp.refused('SELECT platform.wipe_tenant(''rehearsed'')', '42501', 'only the cutover rebuild can wipe it');
    -- The rebuild's own wipe passes (there is no store under this address, so nothing is dropped).
    PERFORM platform.wipe_rehearsal('rehearsed');
    -- A store that is not being rehearsed cannot be wiped as one.
    PERFORM pg_temp.refused('SELECT platform.wipe_rehearsal(''proofsuite'')', '42501', 'is not being rehearsed');
    -- Going live ends the rehearsal; ending it twice is refused.
    PERFORM platform.end_rehearsal('rehearsed');
    PERFORM pg_temp.refused('SELECT platform.end_rehearsal(''rehearsed'')', '23514', 'is not being rehearsed');
    PERFORM pg_temp.refused('SELECT platform.start_rehearsal(''Bad Slug'', ''x'')', '23514', 'cutover_rehearsals_slug_chk');
    PERFORM pg_temp.refused('SELECT platform.start_rehearsal(''other'', ''  '')', '23514', 'cutover_rehearsals_purpose_chk');
END $$;

ROLLBACK;
