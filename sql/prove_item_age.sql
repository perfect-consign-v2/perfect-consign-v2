-- Days on the floor and the colour band on a vendor's items page come from the
-- database: item_floor_ages counts from business_date(), and item_age_bands
-- holds the bands (up to 30, 60 and 90 days, then the rest). A piece with none
-- on hand, or no intake day, has no band. The store's poster can read the
-- bands but not change them. The script rolls back.

BEGIN;

SELECT seed_vendor('01900000-0000-7000-8000-00000000a701', 'agev', 'Ada', 'Age');

INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
VALUES
    ('01900000-0000-7000-8000-00000000a711', 'Age0', '01900000-0000-7000-8000-00000000a701', 'New lamp', 1000, 'BC-AGE-0', business_date(), 1),
    ('01900000-0000-7000-8000-00000000a712', 'Age30', '01900000-0000-7000-8000-00000000a701', 'Month lamp', 1000, 'BC-AGE-30', business_date() - 30, 1),
    ('01900000-0000-7000-8000-00000000a713', 'Age31', '01900000-0000-7000-8000-00000000a701', 'Month and a day lamp', 1000, 'BC-AGE-31', business_date() - 31, 1),
    ('01900000-0000-7000-8000-00000000a714', 'Age90', '01900000-0000-7000-8000-00000000a701', 'Season lamp', 1000, 'BC-AGE-90', business_date() - 90, 1),
    ('01900000-0000-7000-8000-00000000a715', 'Age91', '01900000-0000-7000-8000-00000000a701', 'Old lamp', 1000, 'BC-AGE-91', business_date() - 91, 1),
    ('01900000-0000-7000-8000-00000000a716', 'AgeGone', '01900000-0000-7000-8000-00000000a701', 'Gone lamp', 1000, 'BC-AGE-GONE', business_date() - 200, 0),
    ('01900000-0000-7000-8000-00000000a717', 'AgeNew', '01900000-0000-7000-8000-00000000a701', 'Tomorrow lamp', 1000, 'BC-AGE-NEW', business_date() + 3, 1);

DO $$
DECLARE
    seen text;
BEGIN
    SELECT string_agg(item.code || '=' || COALESCE(aged.days_on_floor::text, '-') || '/' || COALESCE(aged.age_band::text, '-'), ' ' ORDER BY item.code)
    INTO seen
    FROM item_floor_ages(ARRAY[
        '01900000-0000-7000-8000-00000000a711', '01900000-0000-7000-8000-00000000a712',
        '01900000-0000-7000-8000-00000000a713', '01900000-0000-7000-8000-00000000a714',
        '01900000-0000-7000-8000-00000000a715', '01900000-0000-7000-8000-00000000a716',
        '01900000-0000-7000-8000-00000000a717'
    ]::uuid[]) AS aged
    JOIN items AS item ON item.id = aged.item_id;
    IF seen IS DISTINCT FROM 'Age0=0/0 Age30=30/0 Age31=31/1 Age90=90/2 Age91=91/3 AgeGone=200/- AgeNew=0/0' THEN
        RAISE EXCEPTION 'the floor ages were %', seen;
    END IF;

    IF (SELECT string_agg(band || ':' || COALESCE(up_to_days::text, 'rest'), ' ' ORDER BY band) FROM item_age_bands)
        IS DISTINCT FROM '0:30 1:60 2:90 3:rest' THEN
        RAISE EXCEPTION 'the age bands are not 30, 60 and 90 days, then the rest';
    END IF;

    BEGIN
        INSERT INTO item_age_bands (band, up_to_days) VALUES (4, 120);
        RAISE EXCEPTION 'a fifth band was accepted';
    EXCEPTION
        WHEN check_violation THEN
            NULL;
    END;
    BEGIN
        UPDATE item_age_bands SET up_to_days = NULL WHERE band = 1;
        RAISE EXCEPTION 'a band before the last took no day count';
    EXCEPTION
        WHEN check_violation THEN
            NULL;
    END;

    SET LOCAL ROLE pc2_poster;
    IF (SELECT count(*) FROM item_age_bands) <> 4 THEN
        RAISE EXCEPTION 'the store cannot read its age bands';
    END IF;
    BEGIN
        UPDATE item_age_bands SET up_to_days = 45 WHERE band = 0;
        RAISE EXCEPTION 'the store changed an age band';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;
    RESET ROLE;
END $$;

ROLLBACK;
