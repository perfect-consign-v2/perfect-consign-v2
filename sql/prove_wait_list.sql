-- Proof for the wait list. One transaction, then ROLLBACK.
-- Run with search_path set to the mall schema. The poster role is stall_poster.
-- A person holds the name, email, and phone. The wait list row is the role extension.

BEGIN;

DO $$
DECLARE
    money_columns integer;
    size_columns integer;
BEGIN
    SELECT count(*) INTO money_columns
    FROM information_schema.columns
    WHERE table_schema = current_schema()
      AND table_name = 'wait_list'
      AND column_name NOT IN ('width_ft', 'depth_ft')
      AND (
          data_type IN ('numeric', 'money')
          OR column_name ~* '(amount|balance|minor|rate|price|total)'
      );

    IF money_columns <> 0 THEN
        RAISE EXCEPTION 'wait list carries money';
    END IF;

    SELECT count(*) INTO size_columns
    FROM information_schema.columns
    WHERE table_schema = current_schema()
      AND table_name = 'wait_list'
      AND data_type IN ('integer', 'bigint', 'smallint')
      AND column_name NOT IN ('width_ft', 'depth_ft');

    IF size_columns <> 0 THEN
        RAISE EXCEPTION 'wait list has an unexpected integer column';
    END IF;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('', 'Lane', 'ada@example.test', '555-0100');
    RAISE EXCEPTION 'blank first name was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Ada', '', 'ada@example.test', '555-0100');
    RAISE EXCEPTION 'blank last name was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('  Ada', 'Lane', 'ada@example.test', '555-0100');
    RAISE EXCEPTION 'padded first name was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Ada', 'Lane  ', 'ada@example.test', '555-0100');
    RAISE EXCEPTION 'padded last name was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Ada', 'Lane', 'not-an-email', '555-0100');
    RAISE EXCEPTION 'bad email was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Ada', 'Lane', 'ada@example.test', '');
    RAISE EXCEPTION 'empty phone was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Ada', 'Lane', 'ada@example.test', '  555');
    RAISE EXCEPTION 'padded phone was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person(
        'Ada',
        'Lane',
        'ada@example.test',
        '555-0100',
        notes => '  '
    );
    RAISE EXCEPTION 'blank notes were accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person(
        'Ada',
        'Lane',
        'ada@example.test',
        '555-0100',
        width_ft => 10
    );
    RAISE EXCEPTION 'one-sided size was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person(
        'Ada',
        'Lane',
        'ada@example.test',
        '555-0100',
        width_ft => 0,
        depth_ft => 10
    );
    RAISE EXCEPTION 'zero size was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person(
        'Ada',
        'Lane',
        'ada@example.test',
        '555-0100',
        status => 'queued'
    );
    RAISE EXCEPTION 'unknown status was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

SELECT stall_seed_wait_person(
    'Ada',
    'Lane',
    'Ada@Example.test',
    '555-0100',
    '01900000-0000-7000-8000-000000000e01'::uuid,
    10,
    8
);

DO $$
DECLARE
    row_status text;
BEGIN
    SELECT status INTO row_status
    FROM wait_list
    WHERE party_id = '01900000-0000-7000-8000-000000000e01';
    IF row_status <> 'waiting' THEN
        RAISE EXCEPTION 'a new row did not start waiting';
    END IF;
END $$;

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Bea', 'Lane', 'ada@example.test', '555-0101');
    RAISE EXCEPTION 'a second open email was accepted';
EXCEPTION
    WHEN SQLSTATE '23505' THEN
        NULL;
END $$;

SELECT stall_seed_wait_person(
    'Bea',
    'Cole',
    'bea@example.test',
    '555-0101',
    '01900000-0000-7000-8000-000000000e02'::uuid
);

DO $$
BEGIN
    UPDATE party_contacts
    SET value = 'ada@example.test'
    WHERE party_id = '01900000-0000-7000-8000-000000000e02'
      AND method = 'email'
      AND is_primary;
    SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
    RAISE EXCEPTION 'a contact-only open email collision was accepted';
EXCEPTION
    WHEN SQLSTATE '23505' THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE party_contacts
    SET value = ''
    WHERE party_id = '01900000-0000-7000-8000-000000000e02'
      AND method = 'email'
      AND is_primary;
    SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
    RAISE EXCEPTION 'clearing an open wait-list email via contacts was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE party_contacts
    SET value = ''
    WHERE party_id = '01900000-0000-7000-8000-000000000e02'
      AND method = 'phone'
      AND is_primary;
    SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
    RAISE EXCEPTION 'clearing an open wait-list phone via contacts was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    DELETE FROM party_contacts
    WHERE party_id = '01900000-0000-7000-8000-000000000e02';
    INSERT INTO party_contacts (party_id, method, label, value, is_primary)
    VALUES
        ('01900000-0000-7000-8000-000000000e02', 'phone', 'primary', '555-0101', true),
        ('01900000-0000-7000-8000-000000000e02', 'email', 'primary', 'bea-renamed@example.test', true);
    SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
    SET CONSTRAINTS party_contacts_wait_list_assert DEFERRED;
END $$;

DO $$
BEGIN
    UPDATE party_contacts
    SET value = 'ada@example.test'
    WHERE party_id = '01900000-0000-7000-8000-000000000e02'
      AND method = 'email'
      AND is_primary;
    UPDATE wait_list
    SET status = status
    WHERE party_id = '01900000-0000-7000-8000-000000000e02';
    RAISE EXCEPTION 'an open email collision was accepted';
EXCEPTION
    WHEN SQLSTATE '23505' THEN
        NULL;
END $$;

UPDATE wait_list
SET status = 'contacted'
WHERE party_id = '01900000-0000-7000-8000-000000000e01';

DO $$
BEGIN
    PERFORM stall_seed_wait_person('Cia', 'Lane', 'ada@example.test', '555-0102');
    RAISE EXCEPTION 'a contacted email was accepted again';
EXCEPTION
    WHEN SQLSTATE '23505' THEN
        NULL;
END $$;

UPDATE wait_list
SET status = 'placed'
WHERE party_id = '01900000-0000-7000-8000-000000000e01';

SELECT stall_seed_wait_person(
    'Cia',
    'Lane',
    'ada@example.test',
    '555-0102',
    '01900000-0000-7000-8000-000000000e03'::uuid
);

UPDATE wait_list
SET status = 'declined'
WHERE party_id = '01900000-0000-7000-8000-000000000e03';

SELECT stall_seed_wait_person(
    'Dia',
    'Lane',
    'ada@example.test',
    '555-0103',
    '01900000-0000-7000-8000-000000000e04'::uuid
);

DO $$
BEGIN
    TRUNCATE wait_list;
    RAISE EXCEPTION 'wait list truncate was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%table wait_list is append-only and cannot be truncated%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    ALTER TABLE wait_list DISABLE TRIGGER wait_list_no_truncate;
    RAISE EXCEPTION 'disabling the wait list trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be disabled%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    ALTER TABLE wait_list ENABLE REPLICA TRIGGER wait_list_no_truncate;
    RAISE EXCEPTION 'replica-only wait list trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be disabled%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    DROP TRIGGER wait_list_no_truncate ON wait_list;
    RAISE EXCEPTION 'dropping the wait list trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be dropped%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    SET LOCAL session_replication_role = replica;
    TRUNCATE wait_list;
    RAISE EXCEPTION 'replica wait list truncate was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%table wait_list is append-only and cannot be truncated%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    SET LOCAL ROLE stall_poster;
    DELETE FROM wait_list WHERE party_id = '01900000-0000-7000-8000-000000000e04';
    IF EXISTS (
        SELECT 1 FROM wait_list WHERE party_id = '01900000-0000-7000-8000-000000000e04'
    ) THEN
        RAISE EXCEPTION 'poster did not delete the wait list row';
    END IF;
    BEGIN
        TRUNCATE wait_list;
        RAISE EXCEPTION 'poster truncate was accepted';
    EXCEPTION
        WHEN insufficient_privilege THEN
            NULL;
    END;
    RESET ROLE;
END $$;

DO $$
DECLARE
    party uuid := '01900000-0000-7000-8000-000000000e05';
BEGIN
    PERFORM stall_seed_wait_person(
        'Eve',
        'Lane',
        'eve@example.test',
        '555-0105',
        party
    );
    INSERT INTO party_contacts (party_id, method, label, value, is_primary)
    VALUES (party, 'phone', 'mobile', '555-0106', false);
    INSERT INTO party_contacts (party_id, method, label, value, is_primary)
    VALUES (party, 'phone', 'other', '555-0107', true);
    RAISE EXCEPTION 'a second primary phone was accepted';
EXCEPTION
    WHEN SQLSTATE '23505' THEN
        NULL;
END $$;

-- Flush deferred wait-list contact asserts so TRUNCATE is not blocked by pending events.
SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
SET CONSTRAINTS party_contacts_wait_list_assert DEFERRED;

DO $$
BEGIN
    TRUNCATE party_contacts;
    RAISE EXCEPTION 'party_contacts truncate was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%cannot be truncated%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    DROP TRIGGER party_contacts_no_truncate ON party_contacts;
    RAISE EXCEPTION 'dropping party_contacts truncate trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be dropped%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    ALTER TABLE party_contacts DISABLE TRIGGER party_contacts_wait_list_assert;
    RAISE EXCEPTION 'disabling the wait-list contact assert was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be disabled%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    ALTER TABLE party_contacts ENABLE REPLICA TRIGGER party_contacts_wait_list_assert;
    RAISE EXCEPTION 'replica-only wait-list contact assert was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be disabled%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    DROP TRIGGER party_contacts_wait_list_assert ON party_contacts;
    RAISE EXCEPTION 'dropping the wait-list contact assert was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be dropped%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    SET LOCAL session_replication_role = replica;
    UPDATE party_contacts
    SET value = ''
    WHERE party_id = '01900000-0000-7000-8000-000000000e02'
      AND method = 'email'
      AND is_primary;
    SET CONSTRAINTS party_contacts_wait_list_assert IMMEDIATE;
    RAISE EXCEPTION 'replica clear of an open wait-list email was accepted';
EXCEPTION
    WHEN SQLSTATE '23514' THEN
        NULL;
END $$;

DO $$
BEGIN
    TRUNCATE party_addresses;
    RAISE EXCEPTION 'party_addresses truncate was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%cannot be truncated%' THEN
            RAISE;
        END IF;
END $$;

DO $$
BEGIN
    DROP TRIGGER party_addresses_no_truncate ON party_addresses;
    RAISE EXCEPTION 'dropping party_addresses truncate trigger was accepted';
EXCEPTION
    WHEN SQLSTATE '25006' THEN
        IF SQLERRM NOT LIKE '%append-only triggers cannot be dropped%' THEN
            RAISE;
        END IF;
END $$;

ROLLBACK;
