-- Every mail passes the safety checks in platform.mail_refusal, in order: a
-- test address (platform.mail_reserved_domains), then the do-not-send list
-- (platform.mail_suppressions), then, outside the live site only, the dev
-- recipient list (platform.mail_dev_recipients). A store's poster may only
-- record a bounce, and nobody but the database owner writes the lists.
-- The script rolls back.

BEGIN;

DELETE FROM platform.mail_suppressions WHERE address LIKE '%@shop.example';
DELETE FROM platform.mail_dev_recipients WHERE address LIKE '%@shop.example';

-- Reserved names match themselves and every name that ends in them, in any case.
DO $$
DECLARE
    address text;
BEGIN
    FOREACH address IN ARRAY ARRAY[
        'desk@harbor-antique.test',
        'ada@example.test',
        'ada@EXAMPLE.COM',
        'ada@mail.example.org',
        'ada@example.net',
        'ada@shop.example',
        'ada@nowhere.invalid',
        'ada@box.localhost',
        '  Ada@Cedar-Consign.Test  '
    ] LOOP
        IF platform.mail_refusal(address, true) IS DISTINCT FROM 'test address, not sent' THEN
            RAISE EXCEPTION '% was not stopped as a test address on the live site', address;
        END IF;
        IF platform.mail_refusal(address, false) IS DISTINCT FROM 'test address, not sent' THEN
            RAISE EXCEPTION '% was not stopped as a test address off the live site', address;
        END IF;
    END LOOP;
    FOREACH address IN ARRAY ARRAY['ada@notexample.com', 'ada@test.com', 'ada@example.com.au', 'ada@mytest'] LOOP
        IF platform.mail_address_reserved(address) THEN
            RAISE EXCEPTION '% was taken for a test address', address;
        END IF;
    END LOOP;
END $$;

-- From here, shop.example stands in for a real mail host.
DELETE FROM platform.mail_reserved_domains WHERE domain = 'example';

DO $$
BEGIN
    IF platform.mail_refusal('ada@shop.example', true) IS NOT NULL THEN
        RAISE EXCEPTION 'the live site stopped a real address';
    END IF;
    IF platform.mail_refusal('ada@shop.example', false) IS DISTINCT FROM 'not on the dev recipient list, not sent' THEN
        RAISE EXCEPTION 'off the live site an unlisted real address was not stopped';
    END IF;
    INSERT INTO platform.mail_dev_recipients (address, added_by) VALUES ('ada@shop.example', 'proof');
    IF platform.mail_refusal(' ADA@Shop.Example ', false) IS NOT NULL THEN
        RAISE EXCEPTION 'a listed dev recipient was stopped';
    END IF;
END $$;

-- The do-not-send list beats the dev recipient list, and the live site.
DO $$
BEGIN
    PERFORM platform.suppress_mail_address('ADA@shop.example', 'bounce', 'proof');
    PERFORM platform.suppress_mail_address('ada@shop.example', 'complaint', 'proof again');
    IF (SELECT count(*) FROM platform.mail_suppressions WHERE address = 'ada@shop.example') <> 1 THEN
        RAISE EXCEPTION 'one address was suppressed twice';
    END IF;
    IF (SELECT reason FROM platform.mail_suppressions WHERE address = 'ada@shop.example') <> 'bounce' THEN
        RAISE EXCEPTION 'a second suppression replaced the first';
    END IF;
    IF platform.mail_refusal('ada@shop.example', true) IS DISTINCT FROM 'on the do-not-send list, not sent' THEN
        RAISE EXCEPTION 'the live site sent to a suppressed address';
    END IF;
    IF platform.mail_refusal('ada@shop.example', false) IS DISTINCT FROM 'on the do-not-send list, not sent' THEN
        RAISE EXCEPTION 'a suppressed dev recipient was not stopped';
    END IF;
END $$;

-- A test address is named as one even when it is also suppressed.
DO $$
BEGIN
    INSERT INTO platform.mail_suppressions (address, reason, source) VALUES ('ada@harbor-antique.test', 'manual', 'proof');
    IF platform.mail_refusal('ada@harbor-antique.test', true) IS DISTINCT FROM 'test address, not sent' THEN
        RAISE EXCEPTION 'the test address check did not come first';
    END IF;
END $$;

-- The check refuses to guess.
DO $$
BEGIN
    PERFORM platform.mail_refusal(NULL, true);
    RAISE EXCEPTION 'a missing address was checked';
EXCEPTION
    WHEN invalid_parameter_value THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM platform.mail_refusal('ada@shop.example', NULL);
    RAISE EXCEPTION 'a missing site was checked';
EXCEPTION
    WHEN invalid_parameter_value THEN
        NULL;
END $$;

-- The lists keep their shape.
DO $$
BEGIN
    INSERT INTO platform.mail_dev_recipients (address, added_by) VALUES ('Bob@shop.example', 'proof');
    RAISE EXCEPTION 'a dev recipient kept capitals';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_suppressions (address, reason, source) VALUES ('bob@shop.example', 'unhappy', 'proof');
    RAISE EXCEPTION 'a suppression took a reason that is not on the list';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_reserved_domains (domain, note) VALUES ('Example.Bad', 'proof');
    RAISE EXCEPTION 'a reserved domain kept capitals';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_rules (id, retry_after_minutes, give_up_after_hours, alert_after_minutes)
    VALUES (true, ARRAY[1], 1, 1);
    RAISE EXCEPTION 'a second rules row was stored';
EXCEPTION
    WHEN unique_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_rules SET retry_after_minutes = ARRAY[]::integer[];
    RAISE EXCEPTION 'the rules kept no retry steps';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_rules SET retry_after_minutes = ARRAY[0, 5];
    RAISE EXCEPTION 'the rules kept a retry with no wait';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_rules SET give_up_after_hours = 0;
    RAISE EXCEPTION 'the rules kept a mail that is given up at once';
EXCEPTION
    WHEN check_violation THEN
        NULL;
END $$;

-- A store's poster checks mail and records a bounce, and nothing more.
SET ROLE stall_poster;

DO $$
BEGIN
    IF platform.mail_refusal('ada@harbor-antique.test', false) IS DISTINCT FROM 'test address, not sent' THEN
        RAISE EXCEPTION 'a poster could not check a mail';
    END IF;
    PERFORM platform.suppress_mail_address('carl@shop.example', 'bounce', 'proof poster');
END $$;

DO $$
BEGIN
    PERFORM platform.suppress_mail_address('dora@shop.example', 'manual', 'proof poster');
    RAISE EXCEPTION 'a poster added a manual suppression';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM platform.suppress_mail_address('dora@shop.example', 'complaint', 'proof poster');
    RAISE EXCEPTION 'a poster added a complaint';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_suppressions (address, reason, source) VALUES ('dora@shop.example', 'bounce', 'proof');
    RAISE EXCEPTION 'a poster wrote the do-not-send list directly';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    DELETE FROM platform.mail_suppressions WHERE address = 'ada@shop.example';
    RAISE EXCEPTION 'a poster took an address off the do-not-send list';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_dev_recipients (address, added_by) VALUES ('dora@shop.example', 'poster');
    RAISE EXCEPTION 'a poster added a dev recipient';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    PERFORM 1 FROM platform.mail_dev_recipients;
    RAISE EXCEPTION 'a poster read the dev recipient list';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    DELETE FROM platform.mail_reserved_domains WHERE domain = 'test';
    RAISE EXCEPTION 'a poster removed a reserved domain';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_rules SET give_up_after_hours = 168;
    RAISE EXCEPTION 'a poster changed the mail rules';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

RESET ROLE;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM platform.mail_suppressions WHERE address = 'carl@shop.example' AND reason = 'bounce') THEN
        RAISE EXCEPTION 'a poster could not record a bounce';
    END IF;
END $$;

-- The web role checks and records bounces through the functions, reads the
-- rules, and writes no list.
SET ROLE stall_app;

DO $$
BEGIN
    IF platform.mail_refusal('ada@shop.example', true) IS DISTINCT FROM 'on the do-not-send list, not sent' THEN
        RAISE EXCEPTION 'the web role could not check a mail';
    END IF;
    PERFORM 1 FROM platform.mail_rules;
END $$;

DO $$
BEGIN
    INSERT INTO platform.mail_dev_recipients (address, added_by) VALUES ('erin@shop.example', 'web');
    RAISE EXCEPTION 'the web role added a dev recipient';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    DELETE FROM platform.mail_suppressions WHERE address = 'ada@shop.example';
    RAISE EXCEPTION 'the web role took an address off the do-not-send list';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

DO $$
BEGIN
    UPDATE platform.mail_rules SET alert_after_minutes = 1440;
    RAISE EXCEPTION 'the web role changed the mail rules';
EXCEPTION
    WHEN insufficient_privilege THEN
        NULL;
END $$;

RESET ROLE;

ROLLBACK;
