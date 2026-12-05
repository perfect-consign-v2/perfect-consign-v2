-- Proof that sales tax is worked out once on the sale total and split over
-- its lines (owner 2026-12-04): the lines always add up to the sale's tax,
-- leftover cents go to the largest remainders, then the earlier line, and an
-- untaxed line gets nothing. One transaction, then ROLLBACK.

BEGIN;

DO $$
DECLARE
    shares bigint[];
BEGIN
    -- Becca's sale S202611030014: $20.00 at 9.917% is $1.98 on the total; per
    -- line it would have been $2.00.
    shares := tax_split(ARRAY[500, 450, 500, 400, 150]::bigint[], 9917);
    IF (SELECT sum(share) FROM unnest(shares) AS share) <> 198 THEN
        RAISE EXCEPTION 'the lines do not add up to the tax on the total: %', shares;
    END IF;

    -- A tie in the remainders goes to the earlier line: 10% of 975 + 2925.
    shares := tax_split(ARRAY[975, 2925]::bigint[], 10000);
    IF shares <> ARRAY[98, 292]::bigint[] THEN
        RAISE EXCEPTION 'a tied half cent did not go to the earlier line: %', shares;
    END IF;

    -- The largest remainder takes the leftover cent.
    shares := tax_split(ARRAY[100, 100, 101]::bigint[], 10000);
    IF shares <> ARRAY[10, 10, 10]::bigint[] THEN
        RAISE EXCEPTION 'three lines at 10%% should be 10 each: %', shares;
    END IF;
    shares := tax_split(ARRAY[105, 105, 105]::bigint[], 10000);
    IF shares <> ARRAY[11, 11, 10]::bigint[] OR (SELECT sum(share) FROM unnest(shares) AS share) <> 32 THEN
        RAISE EXCEPTION '31.5 cents should round once to 32 and split 11, 11, 10: %', shares;
    END IF;

    -- An untaxed line (base 0) gets nothing; a sale with nothing taxed has no tax.
    shares := tax_split(ARRAY[0, 1000, 0]::bigint[], 9917);
    IF shares <> ARRAY[0, 99, 0]::bigint[] THEN
        RAISE EXCEPTION 'an untaxed line took tax: %', shares;
    END IF;
    IF tax_split(ARRAY[0, 0]::bigint[], 9917) <> ARRAY[0, 0]::bigint[] THEN
        RAISE EXCEPTION 'a sale with nothing taxed has tax';
    END IF;
    IF tax_split(ARRAY[]::bigint[], 9917) <> ARRAY[]::bigint[] THEN
        RAISE EXCEPTION 'an empty sale has tax';
    END IF;

    BEGIN
        PERFORM tax_split(ARRAY[100, -1]::bigint[], 9917);
        RAISE EXCEPTION 'a negative taxable amount was taken';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;
END $$;

ROLLBACK;
