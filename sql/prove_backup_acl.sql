-- pc2_backup can read a tenant table and cannot run mutators.
-- The poster role can still call confirm_markdown.
-- The script rolls back.

BEGIN;

DO $$
BEGIN
    EXECUTE 'SET LOCAL ROLE pc2_backup';
    PERFORM count(*) FROM public.items;

    BEGIN
        PERFORM public.confirm_markdown(
            '01900000-0000-7000-8000-00000000b0a1'::uuid,
            '00000000-0000-0000-0000-000000000000'::uuid,
            'staff',
            'ada',
            'Ada',
            false
        );
        RAISE EXCEPTION 'pc2_backup confirmed a markdown';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;

    BEGIN
        PERFORM public.propose_markdowns(DATE '2026-01-01');
        RAISE EXCEPTION 'pc2_backup proposed markdowns';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;

    BEGIN
        PERFORM public.vendor_open(repeat('ab', 32));
        RAISE EXCEPTION 'pc2_backup opened a vendor link';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;

    BEGIN
        PERFORM public.vendor_prefer('hold');
        RAISE EXCEPTION 'pc2_backup changed a payout preference';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;

    BEGIN
        INSERT INTO public.markdown_proposals (item_id, step_id, proposed_minor, proposed_on)
        VALUES (
            '01900000-0000-7000-8000-00000000b0a1'::uuid,
            '01900000-0000-7000-8000-00000000b0a2'::uuid,
            100,
            DATE '2026-01-01'
        );
        RAISE EXCEPTION 'pc2_backup inserted a markdown proposal';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;
END $$;

DO $$
BEGIN
    EXECUTE 'SET LOCAL ROLE pc2_poster';
    BEGIN
        PERFORM public.confirm_markdown(
            '01900000-0000-7000-8000-00000000b0a1'::uuid,
            '00000000-0000-0000-0000-000000000000'::uuid,
            'staff',
            'ada',
            'Ada',
            false
        );
        RAISE EXCEPTION 'a missing markdown was confirmed';
    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE EXCEPTION 'the poster cannot confirm a markdown';
        WHEN SQLSTATE '23514' THEN
            IF SQLERRM IS DISTINCT FROM 'that markdown is not waiting' THEN
                RAISE;
            END IF;
    END;
END $$;

ROLLBACK;
