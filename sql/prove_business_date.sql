-- The store has one business date: stall_business_date().
-- It is today on the store's own clock, it follows the store's time zone, only
-- the store's roles may ask it, and no other function or view in the store
-- works the date out for itself.
-- The script rolls back.

BEGIN;

DO $$
DECLARE
    east date;
    west date;
    copies text;
BEGIN
    -- Kiritimati is UTC+14 and Pago Pago is UTC-11. At any instant the two
    -- calendars are a day or two apart, so a function that ignored the
    -- store's zone could not give both answers.
    UPDATE mall SET time_zone = 'Pacific/Kiritimati';
    east := stall_business_date();
    IF east IS DISTINCT FROM timezone('Pacific/Kiritimati', statement_timestamp())::date THEN
        RAISE EXCEPTION 'the business date is not today on the store clock (UTC+14)';
    END IF;

    UPDATE mall SET time_zone = 'Pacific/Pago_Pago';
    west := stall_business_date();
    IF west IS DISTINCT FROM timezone('Pacific/Pago_Pago', statement_timestamp())::date THEN
        RAISE EXCEPTION 'the business date is not today on the store clock (UTC-11)';
    END IF;
    IF east - west NOT IN (1, 2) THEN
        RAISE EXCEPTION 'the business date does not follow the store time zone';
    END IF;

    IF stall_expiring_soon_until() IS DISTINCT FROM west + 14 THEN
        RAISE EXCEPTION 'expiring soon is not fourteen days past the business date';
    END IF;

    -- Only the store's own roles may ask.
    IF EXISTS (
        SELECT 1
        FROM pg_proc AS fn, aclexplode(fn.proacl) AS grant_row
        WHERE fn.oid = 'stall_business_date()'::regprocedure AND grant_row.grantee = 0
    ) THEN
        RAISE EXCEPTION 'anyone may ask the store for its business date';
    END IF;
    IF NOT has_function_privilege('stall_poster', 'stall_business_date()', 'EXECUTE')
       OR NOT has_function_privilege('stall_vendor', 'stall_business_date()', 'EXECUTE') THEN
        RAISE EXCEPTION 'the store or its vendors cannot ask for the business date';
    END IF;
    IF has_function_privilege('stall_backup', 'stall_business_date()', 'EXECUTE') THEN
        RAISE EXCEPTION 'the backup login may run a store function';
    END IF;

    -- No other function or view in this store reads a clock in the store's
    -- time zone, or uses the session's CURRENT_DATE.
    SELECT string_agg(found.name, ', ' ORDER BY found.name) INTO copies
    FROM (
        SELECT fn.proname::text AS name, fn.prosrc AS body
        FROM pg_proc AS fn
        WHERE fn.pronamespace = (SELECT current_schema()::regnamespace)
          AND fn.proname <> 'stall_business_date'
        UNION ALL
        SELECT view.viewname::text, view.definition
        FROM pg_views AS view
        WHERE view.schemaname = current_schema()
    ) AS found
    WHERE found.body ~* '(clock_timestamp|statement_timestamp|transaction_timestamp|now)\(\)[)\s]*at\s+time\s+zone\s*\(?\s*(select\s+)?(\w+\.)?time_zone'
       OR found.body ~* '(current_timestamp|localtimestamp)[)\s]*at\s+time\s+zone\s*\(?\s*(select\s+)?(mall\w*\.)?time_zone'
       OR found.body ~* '\mcurrent_date\M';
    IF copies IS NOT NULL THEN
        RAISE EXCEPTION 'these work out the store date for themselves: %', copies;
    END IF;
END $$;

ROLLBACK;
