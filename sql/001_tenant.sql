-- One mall schema. The provisioner creates the schema, then applies this file.
-- public is rewritten to that schema. stall_poster is rewritten to its poster role.
-- Apply once. An existing mall is not upgraded.

SET check_function_bodies = false;
CREATE FUNCTION public.items_reject_disabled_attribute() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    use_color boolean;
    use_category boolean;
    use_size boolean;
    use_condition boolean;
    use_department boolean;
BEGIN
    SELECT mall.use_color, mall.use_category, mall.use_size, mall.use_condition, mall.use_department
      INTO use_color, use_category, use_size, use_condition, use_department
      FROM mall;

    IF (TG_OP = 'INSERT' OR NEW.color_id IS DISTINCT FROM OLD.color_id)
       AND NEW.color_id IS NOT NULL AND NOT use_color THEN
        RAISE EXCEPTION 'color is turned off' USING ERRCODE = '23514';
    END IF;
    IF (TG_OP = 'INSERT' OR NEW.category_id IS DISTINCT FROM OLD.category_id)
       AND NEW.category_id IS NOT NULL AND NOT use_category THEN
        RAISE EXCEPTION 'category is turned off' USING ERRCODE = '23514';
    END IF;
    IF (TG_OP = 'INSERT' OR NEW.size_id IS DISTINCT FROM OLD.size_id)
       AND NEW.size_id IS NOT NULL AND NOT use_size THEN
        RAISE EXCEPTION 'size is turned off' USING ERRCODE = '23514';
    END IF;
    IF (TG_OP = 'INSERT' OR NEW.condition_id IS DISTINCT FROM OLD.condition_id)
       AND NEW.condition_id IS NOT NULL AND NOT use_condition THEN
        RAISE EXCEPTION 'condition is turned off' USING ERRCODE = '23514';
    END IF;
    IF (TG_OP = 'INSERT' OR NEW.department_id IS DISTINCT FROM OLD.department_id)
       AND NEW.department_id IS NOT NULL AND NOT use_department THEN
        RAISE EXCEPTION 'department is turned off' USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.items_reject_disabled_brand() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    use_brand boolean;
BEGIN
    SELECT mall.use_brand INTO use_brand FROM mall;

    IF (TG_OP = 'INSERT' OR NEW.brand_id IS DISTINCT FROM OLD.brand_id)
       AND NEW.brand_id IS NOT NULL AND NOT use_brand THEN
        RAISE EXCEPTION 'brand is turned off' USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_assert_journal_balance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    checked_journal_id uuid;
    header_debit bigint;
    header_credit bigint;
    line_count integer;
    debit_sum bigint;
    credit_sum bigint;
    both_sides integer;
BEGIN
    IF TG_TABLE_NAME = 'journals' THEN
        checked_journal_id := NEW.id;
    ELSE
        checked_journal_id := NEW.journal_id;
    END IF;

    SELECT debit_total_minor, credit_total_minor
    INTO header_debit, header_credit
    FROM public.journals
    WHERE id = checked_journal_id;

    SELECT count(*), COALESCE(sum(debit_minor), 0), COALESCE(sum(credit_minor), 0)
    INTO line_count, debit_sum, credit_sum
    FROM public.journal_lines
    WHERE journal_id = checked_journal_id;

    IF line_count < 2 THEN
        RAISE EXCEPTION 'a journal must have at least two lines'
            USING ERRCODE = '23514';
    END IF;
    IF debit_sum <> credit_sum OR debit_sum <> header_debit OR credit_sum <> header_credit THEN
        RAISE EXCEPTION 'journal line totals must equal the header totals'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO both_sides
    FROM (
        SELECT line.account_id
        FROM public.journal_lines AS line
        WHERE line.journal_id = checked_journal_id
        GROUP BY line.account_id
        HAVING sum(line.debit_minor) > 0
           AND sum(line.credit_minor) > 0
           AND line.account_id NOT IN (
               SELECT role.account_id
               FROM public.chart_roles AS role
               WHERE role.role = 'vendor_payable'
           )
    ) AS sided;
    IF both_sides > 0 THEN
        RAISE EXCEPTION 'an account may appear on only one side of a journal'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.ledger_assert_reversal() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    original_book uuid;
    original_currency char(3);
    original_occurred timestamptz;
    original_posting date;
    swapped_missing integer;
    extra_lines integer;
BEGIN
    IF NOT NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT book_id, currency, occurred_at, posting_date
    INTO original_book, original_currency, original_occurred, original_posting
    FROM public.journals
    WHERE id = NEW.reverses_journal_id;

    IF original_book IS NULL THEN
        RAISE EXCEPTION 'reversal target journal does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF original_book <> NEW.book_id OR original_currency <> NEW.currency THEN
        RAISE EXCEPTION 'a reversal must use the same book and currency'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.occurred_at <= original_occurred THEN
        RAISE EXCEPTION 'a reversal must be at a later time'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.posting_date < original_posting THEN
        RAISE EXCEPTION 'a reversal posting date must be on or after the original'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO swapped_missing
    FROM (
        SELECT account_id, credit_minor AS debit_minor, debit_minor AS credit_minor, subledger_type, subledger_ref
        FROM public.journal_lines
        WHERE journal_id = NEW.reverses_journal_id
        EXCEPT ALL
        SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref
        FROM public.journal_lines
        WHERE journal_id = NEW.id
    ) AS missing;

    SELECT count(*) INTO extra_lines
    FROM (
        SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref
        FROM public.journal_lines
        WHERE journal_id = NEW.id
        EXCEPT ALL
        SELECT account_id, credit_minor, debit_minor, subledger_type, subledger_ref
        FROM public.journal_lines
        WHERE journal_id = NEW.reverses_journal_id
    ) AS extra;

    IF swapped_missing > 0 OR extra_lines > 0 THEN
        RAISE EXCEPTION 'a reversal must swap the debit and credit sides'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.ledger_reject_account_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.book_id IS DISTINCT FROM OLD.book_id
        OR NEW.is_postable IS DISTINCT FROM OLD.is_postable
        OR NEW.is_control IS DISTINCT FROM OLD.is_control
        OR NEW.subledger_type IS DISTINCT FROM OLD.subledger_type
        OR NEW.account_type IS DISTINCT FROM OLD.account_type
        OR NEW.normal_balance IS DISTINCT FROM OLD.normal_balance
        OR NEW.code IS DISTINCT FROM OLD.code THEN
        IF EXISTS (SELECT 1 FROM public.journal_lines WHERE account_id = OLD.id) THEN
            RAISE EXCEPTION 'a posted account book, postable flag, control flag, subledger type, type, normal balance, and code are frozen'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_book_currency() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.currency IS DISTINCT FROM OLD.currency
        OR NEW.currency_scale IS DISTINCT FROM OLD.currency_scale THEN
        IF EXISTS (SELECT 1 FROM public.journals WHERE book_id = OLD.id) THEN
            RAISE EXCEPTION 'book currency and scale are frozen once a journal exists'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_journal_context() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    book_currency char(3);
    period_start date;
    period_end date;
    period_status text;
    next_no bigint;
BEGIN
    IF NEW.journal_no IS NOT NULL THEN
        RAISE EXCEPTION 'a journal number is assigned by the database'
            USING ERRCODE = '23514';
    END IF;

    SELECT last_no INTO next_no
    FROM public.book_journal_counters
    WHERE book_id = NEW.book_id
    FOR UPDATE;
    IF next_no IS NULL THEN
        RAISE EXCEPTION 'journal book has no number counter'
            USING ERRCODE = '23503';
    END IF;
    next_no := next_no + 1;
    UPDATE public.book_journal_counters
    SET last_no = next_no
    WHERE book_id = NEW.book_id;
    NEW.journal_no := next_no;

    SELECT currency INTO book_currency
    FROM public.ledger_books
    WHERE id = NEW.book_id
    FOR UPDATE;
    IF book_currency IS NULL THEN
        RAISE EXCEPTION 'journal book does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.currency <> book_currency THEN
        RAISE EXCEPTION 'journal currency must equal its book currency'
            USING ERRCODE = '23514';
    END IF;

    SELECT starts_on, ends_on, status
    INTO period_start, period_end, period_status
    FROM public.accounting_periods
    WHERE id = NEW.period_id
    FOR UPDATE;
    IF period_start IS NULL THEN
        RAISE EXCEPTION 'journal period does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.posting_date < period_start OR NEW.posting_date > period_end THEN
        RAISE EXCEPTION 'journal posting date must fall inside its period'
            USING ERRCODE = '23514';
    END IF;
    IF period_status <> 'open' THEN
        RAISE EXCEPTION 'a closed period refuses a new journal'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_line_account() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    account_postable boolean;
    account_control boolean;
    account_subledger text;
BEGIN
    SELECT is_postable, is_control, subledger_type
    INTO account_postable, account_control, account_subledger
    FROM public.accounts
    WHERE id = NEW.account_id
    FOR UPDATE;
    IF account_postable IS NULL THEN
        RAISE EXCEPTION 'journal line account does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF NOT account_postable THEN
        RAISE EXCEPTION 'journal line account must be postable'
            USING ERRCODE = '23514';
    END IF;
    IF account_control THEN
        IF NEW.subledger_type IS DISTINCT FROM account_subledger OR NEW.subledger_ref IS NULL THEN
            RAISE EXCEPTION 'a line on a control account requires that subledger'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.subledger_type IS NOT NULL THEN
        RAISE EXCEPTION 'a line on a non-control account must not carry a subledger'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_line_after_post() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    journal_xid xid8;
BEGIN
    SELECT posting_xid INTO journal_xid
    FROM public.journals
    WHERE id = NEW.journal_id;
    IF journal_xid IS NULL THEN
        RAISE EXCEPTION 'journal line journal does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF journal_xid IS DISTINCT FROM pg_current_xact_id() THEN
        RAISE EXCEPTION 'a journal line cannot be added after its journal is posted'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a posted journal and its lines cannot be updated or deleted'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.ledger_reject_period_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.status = 'closed' OR EXISTS (
            SELECT 1 FROM public.journals WHERE period_id = OLD.id
        ) THEN
            RAISE EXCEPTION 'a closed or referenced period cannot be deleted'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;

    IF OLD.status = 'closed' AND (
        NEW.status IS DISTINCT FROM OLD.status
        OR NEW.starts_on IS DISTINCT FROM OLD.starts_on
        OR NEW.ends_on IS DISTINCT FROM OLD.ends_on
        OR NEW.book_id IS DISTINCT FROM OLD.book_id
    ) THEN
        RAISE EXCEPTION 'a closed period cannot be reopened or moved'
            USING ERRCODE = '23514';
    END IF;

    IF (
        NEW.book_id IS DISTINCT FROM OLD.book_id
        OR NEW.starts_on IS DISTINCT FROM OLD.starts_on
        OR NEW.ends_on IS DISTINCT FROM OLD.ends_on
    ) AND EXISTS (
        SELECT 1 FROM public.journals WHERE period_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'a referenced period cannot be moved'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.ledger_reject_truncate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'table % is append-only and cannot be truncated', TG_TABLE_NAME
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.ledger_seed_journal_counter() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    INSERT INTO public.book_journal_counters (book_id, last_no)
    VALUES (NEW.id, 0);
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.mall_reject_delete() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'the mall clock cannot be removed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.mall_reject_zone() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    BEGIN
        PERFORM (CURRENT_TIMESTAMP AT TIME ZONE NEW.time_zone);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            RAISE EXCEPTION 'mall time zone is not an IANA name'
                USING ERRCODE = '23514';
    END;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.staff_sign_in_directory() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_id uuid;
    who text;
BEGIN
    SELECT tenants.id INTO mall_id
    FROM platform.tenants AS tenants
    WHERE tenants.schema_name = TG_TABLE_SCHEMA;
    IF mall_id IS NULL THEN
        RAISE EXCEPTION 'the tenant for this schema is missing';
    END IF;
    IF TG_OP = 'DELETE' THEN
        PERFORM platform.clear_sign_in_directory('staff', OLD.id);
        RETURN OLD;
    END IF;
    who := lower(NEW.username);
    IF TG_OP = 'UPDATE' AND OLD.email IS NOT NULL AND NEW.email IS NULL THEN
        PERFORM platform.clear_sign_in_directory('staff', NEW.id);
        RETURN NEW;
    END IF;
    PERFORM platform.put_sign_in_directory(
        NEW.email,
        mall_id,
        'staff',
        NEW.id,
        who
    );
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_commission_rate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    prior integer;
    chosen integer;
    sale_date date;
BEGIN
    IF current_setting('stall.snap_priced', true) = '1' THEN
        RETURN NEW;
    END IF;
    SELECT journal.posting_date INTO sale_date
    FROM public.journals AS journal
    WHERE journal.id = NEW.journal_id;
    SELECT item.commission_bps INTO prior
    FROM public.items AS item
    WHERE item.id = NEW.item_id;
    chosen := public.stall_commission_for(NEW.item_id, NEW.price_minor, sale_date);
    PERFORM set_config('stall.prior_bps', COALESCE(prior::text, ''), true);
    UPDATE public.items
    SET commission_bps = chosen
    WHERE id = NEW.item_id
      AND placement <> 'store';

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_disposition() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
BEGIN
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
    IF NOT EXISTS (
        SELECT 1 FROM public.items
        WHERE id = NEW.item_id
          AND placement = 'consigned'
          AND quantity > 0
          AND expires_on IS NOT NULL
          AND expires_on < today
    ) THEN
        RAISE EXCEPTION 'only an expired consigned piece can leave the floor'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.kind = 'return' THEN
        PERFORM public.stall_count_item(NEW.item_id, -(SELECT quantity FROM public.items WHERE id = NEW.item_id), 'returned_to_consignor', NULL);
    ELSIF NEW.kind = 'donate' THEN
        UPDATE public.items
        SET placement = 'store', vendor_id = NULL, expires_on = NULL, commission_bps = NULL, cost_minor = NULL
        WHERE id = NEW.item_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_item_buy() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    expense bigint;
    payable bigint;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.journals
        WHERE id = NEW.journal_id AND source_type = 'store_purchase' AND is_reversal = false
    ) THEN
        RAISE EXCEPTION 'a buy belongs on a store purchase'
            USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO expense
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id AND role.role = 'store_purchases' AND line.debit_minor > 0;
    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO payable
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.credit_minor > 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;
    IF expense <> NEW.amount_minor OR payable <> NEW.amount_minor THEN
        RAISE EXCEPTION 'a buy pays the consignor'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.sale_lines WHERE item_id = NEW.item_id) THEN
        RAISE EXCEPTION 'a sold piece cannot be bought'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.items
    SET placement = 'store',
        vendor_id = NULL,
        expires_on = NULL,
        commission_bps = NULL,
        cost_minor = NEW.amount_minor
    WHERE id = NEW.item_id
      AND placement = 'consigned'
      AND vendor_id = NEW.vendor_id
      AND quantity > 0;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'a buy takes a consigned piece'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_markdown() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    original bigint;
    expected bigint;
    next_step uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.items
        WHERE id = NEW.item_id AND placement = 'consigned' AND quantity > 0
    ) THEN
        RAISE EXCEPTION 'a markdown is for a consigned piece'
            USING ERRCODE = '23514';
    END IF;
    SELECT step.id
    INTO next_step
    FROM public.markdown_steps AS step
    WHERE NOT EXISTS (
        SELECT 1 FROM public.item_price_events AS prior
        WHERE prior.item_id = NEW.item_id AND prior.step_id = step.id
    )
    ORDER BY step.days_on_floor
    LIMIT 1;
    IF next_step IS DISTINCT FROM NEW.step_id THEN
        RAISE EXCEPTION 'a markdown follows the schedule'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.items AS aged
        JOIN public.markdown_steps AS step ON step.id = NEW.step_id
        CROSS JOIN public.mall AS mall_clock
        WHERE aged.id = NEW.item_id
          AND aged.intake_on + step.days_on_floor > (clock_timestamp() AT TIME ZONE mall_clock.time_zone)::date
    ) THEN
        RAISE EXCEPTION 'a markdown waits for its day'
            USING ERRCODE = '23514';
    END IF;
    SELECT price_minor INTO original FROM public.items WHERE id = NEW.item_id;
    SELECT event.prior_minor INTO original
    FROM public.item_price_events AS event
    WHERE event.item_id = NEW.item_id
    ORDER BY event.applied_on, event.id
    LIMIT 1;
    IF original IS NULL THEN
        SELECT price_minor INTO original FROM public.items WHERE id = NEW.item_id;
    END IF;
    SELECT public.stall_half_up(original, 10000 - step.percent * 100)
    INTO expected
    FROM public.markdown_steps AS step
    WHERE step.id = NEW.step_id;
    IF NEW.price_minor IS DISTINCT FROM expected OR NEW.prior_minor IS DISTINCT FROM (
        SELECT price_minor FROM public.items WHERE id = NEW.item_id
    ) THEN
        RAISE EXCEPTION 'a markdown keeps the schedule price'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.items SET price_minor = NEW.price_minor WHERE id = NEW.item_id;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_missed_sale() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    rate integer;
    share bigint;
    expense bigint;
    payable bigint;
    on_hand integer;
    placement text;
    owner uuid;
BEGIN
    -- Sold but not rung up: the store's own mistake on a tagged piece. The
    -- vendor carries theft and loss ("Lost or stolen" on the count), so an
    -- untagged piece is never paid for this way (item_id is NOT NULL).
    SELECT item.placement, item.vendor_id, item.quantity,
           COALESCE(item.commission_bps, vendor.commission_bps, mall.commission_bps)
    INTO placement, owner, on_hand, rate
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    CROSS JOIN public.mall AS mall
    WHERE item.id = NEW.item_id
    FOR UPDATE OF item;
    IF placement IS NULL THEN
        RAISE EXCEPTION 'a missed sale needs an item'
            USING ERRCODE = '23514';
    END IF;
    IF placement = 'store' OR owner IS DISTINCT FROM NEW.vendor_id THEN
        RAISE EXCEPTION 'a missed sale stays with the vendor'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.sale_lines WHERE item_id = NEW.item_id) THEN
        RAISE EXCEPTION 'a sold piece cannot be a missed sale'
            USING ERRCODE = '23514';
    END IF;
    IF on_hand < 1 THEN
        RAISE EXCEPTION 'there are not enough on hand'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.missed_sales AS prior
        JOIN public.journals AS posted ON posted.id = prior.journal_id
        WHERE prior.item_id = NEW.item_id
          AND NOT EXISTS (
              SELECT 1
              FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = posted.id
                AND reversal.is_reversal = true
          )
    ) THEN
        RAISE EXCEPTION 'a missed sale is already posted for that piece'
            USING ERRCODE = '23514';
    END IF;

    IF rate IS NULL THEN
        RAISE EXCEPTION 'a missed sale needs a vendor'
            USING ERRCODE = '23514';
    END IF;

    share := NEW.price_minor - public.stall_half_up(NEW.price_minor, rate);
    IF share < 1 THEN
        RAISE EXCEPTION 'a missed sale owes the vendor'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO expense
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'operating_expense'
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO payable
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.credit_minor > 0
      AND line.debit_minor = 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;

    IF expense <> share OR payable <> share OR (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.journal_id
    ) <> 2 THEN
        RAISE EXCEPTION 'a missed sale debits the loss and credits the vendor'
            USING ERRCODE = '23514';
    END IF;

    PERFORM public.stall_count_item(NEW.item_id, -1, 'missed_sale', NEW.journal_id);

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_snap_price() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    snap_price bigint;
    posting text;
BEGIN
    SELECT journal.posting_key INTO posting
    FROM public.journals AS journal
    WHERE journal.id = NEW.journal_id;
    SELECT snap.price_minor
    INTO snap_price
    FROM public.register_snaps AS snap
    WHERE snap.posting_key = posting
      AND snap.item_id = NEW.item_id;
    IF snap_price IS NULL THEN
        RETURN NEW;
    END IF;
    IF NEW.price_minor IS DISTINCT FROM snap_price THEN
        RAISE EXCEPTION 'a snapped sale keeps its price'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.snap_priced', '1', true);

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_store_use() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    expense bigint;
    payable bigint;
    on_hand integer;
    placement text;
    owner uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.journals
        WHERE id = NEW.journal_id AND source_type = 'store_use' AND is_reversal = false
    ) THEN
        RAISE EXCEPTION 'a use belongs on a store use'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.item_buys
        WHERE journal_id = NEW.journal_id
           OR (NEW.item_id IS NOT NULL AND item_id = NEW.item_id)
    ) THEN
        RAISE EXCEPTION 'inventory cannot be a use'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.item_id IS NOT NULL THEN
        SELECT item.placement, item.vendor_id, item.quantity
        INTO placement, owner, on_hand
        FROM public.items AS item
        WHERE item.id = NEW.item_id
        FOR UPDATE OF item;
        IF placement IS NULL THEN
            RAISE EXCEPTION 'a store use needs an item'
                USING ERRCODE = '23514';
        END IF;
        IF placement = 'store' OR owner IS DISTINCT FROM NEW.vendor_id THEN
            RAISE EXCEPTION 'a store use stays with the vendor'
                USING ERRCODE = '23514';
        END IF;
        IF EXISTS (SELECT 1 FROM public.sale_lines WHERE item_id = NEW.item_id) THEN
            RAISE EXCEPTION 'a sold piece cannot be a store use'
                USING ERRCODE = '23514';
        END IF;
        IF on_hand < 1 THEN
            RAISE EXCEPTION 'there are not enough on hand'
                USING ERRCODE = '23514';
        END IF;
        IF EXISTS (
            SELECT 1
            FROM public.store_uses AS prior
            JOIN public.journals AS posted ON posted.id = prior.journal_id
            WHERE prior.item_id = NEW.item_id
              AND NOT EXISTS (
                  SELECT 1
                  FROM public.journals AS reversal
                  WHERE reversal.reverses_journal_id = posted.id
                    AND reversal.is_reversal = true
              )
        ) THEN
            RAISE EXCEPTION 'that piece is already used by the store'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO expense
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'store_purchases'
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;
    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO payable
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.credit_minor > 0
      AND line.debit_minor = 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;
    IF expense <> NEW.amount_minor OR payable <> NEW.amount_minor OR (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.journal_id
    ) <> 2 THEN
        RAISE EXCEPTION 'a store use pays the agreed price'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.item_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1
            FROM public.items AS piece
            WHERE piece.id = NEW.item_id
              AND piece.placement = ANY (ARRAY['consigned'::text, 'booth'::text])
              AND piece.vendor_id = NEW.vendor_id
              AND piece.cost_minor IS NULL
        ) THEN
            RAISE EXCEPTION 'a store use stays with the vendor'
                USING ERRCODE = '23514';
        END IF;
        PERFORM public.stall_count_item(NEW.item_id, -1, 'store_use', NEW.journal_id);
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_vendor_letter_copy() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    standing boolean;
    address text;
    bounced boolean;
BEGIN
    SELECT vendor.active, vendor.email, vendor.email_bounced
    INTO standing, address, bounced
    FROM public.vendors AS vendor
    WHERE vendor.id = NEW.vendor_id;
    IF standing IS NULL OR standing = false THEN
        RAISE EXCEPTION 'an inactive consignor is left out'
            USING ERRCODE = '23514';
    END IF;
    IF bounced THEN
        RAISE EXCEPTION 'a bounced address is left out'
            USING ERRCODE = '23514';
    END IF;
    IF address IS NULL OR lower(address) IS DISTINCT FROM lower(NEW.email) THEN
        RAISE EXCEPTION 'the letter address is not the consignor email'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_apply_vendor_memo() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    allowance bigint;
    charge bigint;
    payable_credit bigint;
    payable_debit bigint;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.journals
        WHERE id = NEW.journal_id
          AND source_type = 'vendor_memo'
          AND is_reversal = false
          AND posting_key = 'vendor-memo:' || source_reference
    ) THEN
        RAISE EXCEPTION 'a vendor memo names its journal'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO allowance
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_allowance'
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO charge
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_charge'
      AND line.credit_minor > 0
      AND line.debit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO payable_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.credit_minor > 0
      AND line.debit_minor = 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO payable_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;

    IF (SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.journal_id) <> 2 THEN
        RAISE EXCEPTION 'a vendor memo posts the vendor and one other account'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.direction = 'credit' AND (allowance <> NEW.amount_minor OR payable_credit <> NEW.amount_minor OR charge <> 0 OR payable_debit <> 0) THEN
        RAISE EXCEPTION 'a vendor memo posts the vendor and one other account'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.direction = 'debit' AND (charge <> NEW.amount_minor OR payable_debit <> NEW.amount_minor OR allowance <> 0 OR payable_credit <> 0) THEN
        RAISE EXCEPTION 'a vendor memo posts the vendor and one other account'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_assert_adjustment() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_count integer;
    bad_lines integer;
BEGIN
    IF NEW.source_type <> 'adjustment' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF NEW.posting_key <> 'adjustment:' || NEW.source_reference THEN
        RAISE EXCEPTION 'an adjustment posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO bad_lines
    FROM public.journal_lines AS line
    WHERE line.journal_id = NEW.id
      AND (
          line.subledger_type IS NOT NULL
          OR NOT EXISTS (
              SELECT 1
              FROM public.chart_roles AS role
              WHERE role.account_id = line.account_id
                AND role.role IN (
                    'cash', 'bank', 'card', 'commission_revenue',
                    'sales_tax_payable', 'rent_revenue', 'operating_expense'
                )
          )
      );

    IF line_count < 2 OR bad_lines > 0 THEN
        RAISE EXCEPTION 'an adjustment posts only to non-control chart accounts'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_booth_on_floor(booth uuid, place_floor uuid, place_x integer, place_z integer, place_width integer, place_depth integer, default_width integer, default_depth integer, floor_width integer, floor_depth integer) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    resolved_width integer;
    resolved_depth integer;
BEGIN
    IF place_x IS NULL THEN
        RETURN;
    END IF;
    resolved_width := COALESCE(place_width, default_width);
    resolved_depth := COALESCE(place_depth, default_depth);
    IF place_x + resolved_width > floor_width OR place_z + resolved_depth > floor_depth THEN
        RAISE EXCEPTION 'a booth cannot extend past the floor'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.booths AS other
        WHERE other.id IS DISTINCT FROM booth
          AND other.x_ft IS NOT NULL
          AND other.floor_id IS NOT DISTINCT FROM place_floor
          AND NOT (
              place_x + resolved_width <= other.x_ft
              OR other.x_ft + COALESCE(other.width_ft, default_width) <= place_x
              OR place_z + resolved_depth <= other.z_ft
              OR other.z_ft + COALESCE(other.depth_ft, default_depth) <= place_z
          )
    ) THEN
        RAISE EXCEPTION 'a booth cannot overlap another booth'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_assert_cash_drop() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_count integer;
    safe_ok integer;
    cash_ok integer;
BEGIN
    IF NEW.source_type <> 'cash_drop' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO safe_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash_in_safe'
      AND line.debit_minor = NEW.debit_total_minor
      AND line.credit_minor = 0;

    SELECT count(*) INTO cash_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash'
      AND line.credit_minor = NEW.credit_total_minor
      AND line.debit_minor = 0;

    IF NEW.debit_total_minor < 1 OR line_count <> 2 OR safe_ok <> 1 OR cash_ok <> 1 THEN
        RAISE EXCEPTION 'a cash drop moves drawer cash into the safe'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_clawback() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    lines integer;
    payable_debit bigint;
    payable_credit bigint;
    receivable_debit bigint;
    receivable_credit bigint;
    vendor_ref text;
BEGIN
    IF NEW.source_type NOT IN ('clawback_reclass', 'clawback_apply') OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT count(*) INTO lines FROM public.journal_lines WHERE journal_id = NEW.id;
    IF lines <> 2 THEN
        RAISE EXCEPTION 'a clawback posts payable and receivable for one vendor'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0), COALESCE(sum(line.credit_minor), 0), min(line.subledger_ref)
    INTO payable_debit, payable_credit, vendor_ref
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_payable'
      AND line.subledger_type = 'vendor';

    SELECT COALESCE(sum(line.debit_minor), 0), COALESCE(sum(line.credit_minor), 0)
    INTO receivable_debit, receivable_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_receivable'
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref IS NOT DISTINCT FROM vendor_ref;

    IF vendor_ref IS NULL THEN
        RAISE EXCEPTION 'a clawback posts payable and receivable for one vendor'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type = 'clawback_reclass' THEN
        IF receivable_debit < 1 OR payable_credit <> receivable_debit OR payable_debit <> 0 OR receivable_credit <> 0 THEN
            RAISE EXCEPTION 'a clawback reclass debits receivable and credits payable'
                USING ERRCODE = '23514';
        END IF;
    ELSIF payable_debit < 1 OR receivable_credit <> payable_debit OR payable_credit <> 0 OR receivable_debit <> 0 THEN
        RAISE EXCEPTION 'a clawback apply debits payable and credits receivable'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.posting_key IS DISTINCT FROM NEW.source_type || ':' || NEW.source_reference THEN
        RAISE EXCEPTION 'a clawback posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;

    -- The entry names the vendor it moves, and a reclass names the sale it
    -- comes from and moves no more than that vendor was credited on it.
    IF right(NEW.source_reference, 37) IS DISTINCT FROM ':' || vendor_ref THEN
        RAISE EXCEPTION 'a clawback names its vendor'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.source_type = 'clawback_reclass' AND receivable_debit > (
        SELECT COALESCE(sum(line.credit_minor), 0)
        FROM public.journals AS sale
        JOIN public.journal_lines AS line ON line.journal_id = sale.id
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
        WHERE sale.id::text = left(NEW.source_reference, 36)
          AND sale.source_type = 'sale'
          AND NOT sale.is_reversal
          AND line.subledger_type = 'vendor'
          AND line.subledger_ref = vendor_ref
    ) THEN
        RAISE EXCEPTION 'a clawback reclass moves no more than the sale credited'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_disbursement() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    open_payable bigint;
    tender text;
    amount bigint;
BEGIN
    IF NEW.is_reversal OR NEW.source_type NOT IN ('check_disbursement', 'cash_disbursement', 'safe_disbursement') THEN
        RETURN NULL;
    END IF;
    tender := CASE NEW.source_type
        WHEN 'check_disbursement' THEN 'bank'
        WHEN 'cash_disbursement' THEN 'cash'
        ELSE 'cash_in_safe'
    END;

    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0) INTO open_payable
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id <> NEW.id
      AND role.role = 'vendor_payable'
      AND line.subledger_ref = NEW.source_reference;

    SELECT line.debit_minor INTO amount
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_payable'
      AND line.credit_minor = 0
      AND line.subledger_ref = NEW.source_reference;

    IF amount IS NULL OR amount <= 0 OR amount > open_payable THEN
        RAISE EXCEPTION 'a disbursement pays the open payable'
            USING ERRCODE = '23514';
    END IF;

    IF (
        SELECT count(*)
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = tender
          AND line.credit_minor = amount
          AND line.debit_minor = 0
    ) <> 1 OR (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.id
    ) <> 2 THEN
        RAISE EXCEPTION 'a disbursement credits only its tender'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_frozen_checksum(run uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    reviewed text;
    frozen text;
BEGIN
    SELECT reviewed_checksum INTO reviewed FROM public.payout_runs WHERE id = run;
    frozen := public.stall_pack_checksum_frozen(run);
    IF reviewed IS NULL OR reviewed IS DISTINCT FROM frozen THEN
        RAISE EXCEPTION 'the stored report does not match the review'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_assert_item_return() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    sale_price bigint;
    sale_commission bigint;
    sale_tax bigint;
    sale_discount bigint;
    sale_store bigint;
    sale_quantity integer;
    prior_quantity integer;
    prior_price bigint;
    prior_commission bigint;
    prior_tax bigint;
    prior_discount bigint;
    prior_store bigint;
    expected_price bigint;
    expected_commission bigint;
    expected_tax bigint;
    expected_discount bigint;
    expected_store bigint;
    tender_credit bigint;
    tender_lines integer;
    commission_debit bigint;
    tax_debit bigint;
    payable_debit bigint;
    receivable_debit bigint;
    promo_credit bigint;
    promo_debit bigint;
    store_debit bigint;
    placement text;
    cogs_credit bigint;
    inventory_debit bigint;
    holder_owed bigint;
BEGIN
    IF TG_TABLE_NAME = 'item_returns' THEN
        IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'a return cannot be changed'
                USING ERRCODE = '23514';
        END IF;
        IF NOT EXISTS (
            SELECT 1
            FROM public.journals AS journal
            WHERE journal.id = NEW.journal_id
              AND journal.source_type = 'item_return'
              AND journal.is_reversal = false
        ) THEN
            RAISE EXCEPTION 'a return belongs on a return'
                USING ERRCODE = '23514';
        END IF;
        SELECT sale.price_minor, sale.commission_minor, sale.tax_minor, sale.discount_minor,
               sale.store_discount_minor, sale.quantity
        INTO sale_price, sale_commission, sale_tax, sale_discount, sale_store, sale_quantity
        FROM public.sale_lines AS sale
        JOIN public.journals AS journal ON journal.id = sale.journal_id
        WHERE sale.journal_id = NEW.sale_journal_id
          AND sale.item_id = NEW.item_id
          AND journal.source_type = 'sale'
          AND journal.is_reversal = false
          AND NOT EXISTS (
              SELECT 1
              FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = journal.id
                AND reversal.is_reversal = true
          );
        SELECT COALESCE(sum(returned.quantity), 0),
               COALESCE(sum(returned.price_minor), 0),
               COALESCE(sum(returned.commission_minor), 0),
               COALESCE(sum(returned.tax_minor), 0),
               COALESCE(sum(returned.discount_minor), 0),
               COALESCE(sum(returned.store_discount_minor), 0)
        INTO prior_quantity, prior_price, prior_commission, prior_tax, prior_discount, prior_store
        FROM public.item_returns AS returned
        JOIN public.journals AS return_journal ON return_journal.id = returned.journal_id
        WHERE returned.sale_journal_id = NEW.sale_journal_id
          AND returned.item_id = NEW.item_id
          AND return_journal.is_reversal = false
          AND NOT EXISTS (
              SELECT 1
              FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = return_journal.id
                AND reversal.is_reversal = true
          );
        IF sale_price IS NULL
            OR sale_quantity IS NULL
            OR NEW.quantity < 1
            OR prior_quantity + NEW.quantity > sale_quantity THEN
            RAISE EXCEPTION 'a return is more than what was sold'
                USING ERRCODE = '23514';
        END IF;
        IF prior_quantity + NEW.quantity = sale_quantity THEN
            expected_price := sale_price * sale_quantity - prior_price;
            expected_commission := sale_commission - prior_commission;
            expected_tax := sale_tax - prior_tax;
            expected_discount := sale_discount - prior_discount;
            expected_store := sale_store - prior_store;
        ELSE
            expected_price := (sale_price * sale_quantity * NEW.quantity) / sale_quantity;
            expected_commission := (sale_commission * NEW.quantity) / sale_quantity;
            expected_tax := (sale_tax * NEW.quantity) / sale_quantity;
            expected_discount := (sale_discount * NEW.quantity) / sale_quantity;
            expected_store := (sale_store * NEW.quantity) / sale_quantity;
        END IF;
        IF NEW.price_minor <> expected_price
            OR NEW.commission_minor <> expected_commission
            OR NEW.tax_minor <> expected_tax
            OR NEW.discount_minor <> expected_discount
            OR NEW.store_discount_minor <> expected_store THEN
            RAISE EXCEPTION 'a return reverses that item'
                USING ERRCODE = '23514';
        END IF;

        PERFORM public.stall_count_item(NEW.item_id, NEW.quantity, 'customer_return', NEW.journal_id);

        RETURN NEW;
    END IF;

    IF NEW.source_type <> 'item_return' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.item_returns WHERE journal_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'a return needs an item'
            USING ERRCODE = '23514';
    END IF;

    SELECT price_minor, commission_minor, tax_minor, discount_minor, store_discount_minor
    INTO sale_price, sale_commission, sale_tax, sale_discount, sale_store
    FROM public.item_returns
    WHERE journal_id = NEW.id;

    SELECT count(*), COALESCE(sum(line.credit_minor), 0)
    INTO tender_lines, tender_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND line.credit_minor > 0
      AND role.role IN ('cash', 'card', 'checks', 'gift_certificate', 'gift_card', 'store_credit');

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO commission_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'commission_revenue'
      AND line.debit_minor > 0;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO tax_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'sales_tax_payable'
      AND line.debit_minor > 0;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO payable_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_payable'
      AND line.debit_minor > 0
      AND line.subledger_type = 'vendor';

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO receivable_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_receivable'
      AND line.debit_minor > 0
      AND line.subledger_type = 'vendor';

    SELECT COALESCE(sum(line.credit_minor), 0), COALESCE(sum(line.debit_minor), 0)
    INTO promo_credit, promo_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'promotion_expense';

    IF tender_lines <> 1
        OR tender_credit <> sale_price - sale_discount - sale_store + sale_tax
        OR commission_debit <> sale_commission
        OR tax_debit <> sale_tax
        OR promo_credit <> sale_store
        OR promo_debit <> 0 THEN
        RAISE EXCEPTION 'a return reverses that item'
            USING ERRCODE = '23514';
    END IF;

    SELECT item.placement
    INTO placement
    FROM public.item_returns AS returned_row
    JOIN public.items AS item ON item.id = returned_row.item_id
    WHERE returned_row.journal_id = NEW.id;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO store_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'store_sales'
      AND line.debit_minor > 0;

    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO cogs_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cost_of_goods'
      AND line.credit_minor > 0;

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO inventory_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'inventory'
      AND line.debit_minor > 0;

    holder_owed := sale_price - sale_discount - sale_commission;

    IF placement = 'store' THEN
        IF payable_debit <> 0
            OR receivable_debit <> 0
            OR store_debit <> sale_price - sale_discount
            OR commission_debit <> 0
            OR cogs_credit <> inventory_debit THEN
            RAISE EXCEPTION 'a return reverses that item'
                USING ERRCODE = '23514';
        END IF;
    ELSIF payable_debit + receivable_debit <> holder_owed
        OR store_debit <> 0 THEN
        RAISE EXCEPTION 'a return reverses that item'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_layaway() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    lines integer;
    layaway_credit bigint;
    tender_debit bigint;
    held_ticket text;
BEGIN
    IF NEW.source_type NOT IN ('layaway_deposit', 'layaway_refund') THEN
        RETURN NULL;
    END IF;

    SELECT count(*)::integer INTO lines FROM public.journal_lines WHERE journal_id = NEW.id;
    IF lines <> 2 THEN
        RAISE EXCEPTION 'a layaway deposit is the tender and the deposit'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type = 'layaway_deposit' THEN
        SELECT COALESCE(sum(line.debit_minor), 0) INTO tender_debit
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role IN ('cash', 'card', 'checks')
          AND line.subledger_type IS NULL;
        SELECT COALESCE(sum(line.credit_minor), 0), min(line.subledger_ref) INTO layaway_credit, held_ticket
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'layaway_deposit'
          AND line.subledger_type = 'ticket';
    ELSE
        SELECT COALESCE(sum(line.credit_minor), 0) INTO tender_debit
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role IN ('cash', 'card', 'checks')
          AND line.subledger_type IS NULL;
        SELECT COALESCE(sum(line.debit_minor), 0), min(line.subledger_ref) INTO layaway_credit, held_ticket
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'layaway_deposit'
          AND line.subledger_type = 'ticket';
    END IF;

    IF tender_debit < 1 OR tender_debit IS DISTINCT FROM layaway_credit THEN
        RAISE EXCEPTION 'a layaway deposit is the tender and the deposit'
            USING ERRCODE = '23514';
    END IF;

    IF held_ticket IS NULL THEN
        RAISE EXCEPTION 'a layaway deposit needs its ticket'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type = 'layaway_deposit' AND NOT EXISTS (
        SELECT 1 FROM public.tickets WHERE id = held_ticket::uuid AND status IN ('open', 'layaway')
    ) THEN
        RAISE EXCEPTION 'a layaway deposit needs its ticket'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type = 'layaway_deposit' AND tender_debit > COALESCE((
        SELECT sum(line.price_minor * line.quantity - line.line_discount_minor)
        FROM public.ticket_lines AS line
        WHERE line.ticket_id = held_ticket::uuid
    ), 0) - COALESCE((
        SELECT sum(prior.credit_minor - prior.debit_minor)
        FROM public.journal_lines AS prior
        JOIN public.chart_roles AS role ON role.account_id = prior.account_id
        WHERE role.role = 'layaway_deposit'
          AND prior.subledger_ref = held_ticket
          AND prior.journal_id <> NEW.id
    ), 0) THEN
        RAISE EXCEPTION 'a layaway deposit cannot pass the amount due'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type = 'layaway_refund' AND tender_debit > COALESCE((
        SELECT sum(prior.credit_minor - prior.debit_minor)
        FROM public.journal_lines AS prior
        JOIN public.chart_roles AS role ON role.account_id = prior.account_id
        WHERE role.role = 'layaway_deposit'
          AND prior.subledger_ref = held_ticket
          AND prior.journal_id <> NEW.id
    ), 0) THEN
        RAISE EXCEPTION 'a layaway refund cannot pass what was paid in'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_missed_sale() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.source_type <> 'missed_sale' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF NEW.posting_key <> 'missed-sale:' || NEW.source_reference THEN
        RAISE EXCEPTION 'a missed sale posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.missed_sales WHERE journal_id = NEW.id
    ) OR (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.id
    ) <> 2 THEN
        RAISE EXCEPTION 'a missed sale names the piece'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_offer() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    tag bigint;
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF EXISTS (SELECT 1 FROM public.ticket_lines WHERE offer_id = OLD.id)
            OR EXISTS (SELECT 1 FROM public.sale_lines WHERE offer_id = OLD.id) THEN
            RAISE EXCEPTION 'a deal that has been rung cannot be deleted'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;

    IF NEW.scope = 'item' THEN
        SELECT item.price_minor INTO tag
        FROM public.items AS item
        WHERE item.id = NEW.scope_id;
        IF tag IS NULL THEN
            RAISE EXCEPTION 'that item is not on the floor'
                USING ERRCODE = '23514';
        END IF;
        IF NEW.kind = 'bundle' AND NEW.deal_minor >= tag * NEW.threshold_qty THEN
            RAISE EXCEPTION 'the deal is not cheaper than the tag'
                USING ERRCODE = '23514';
        END IF;
        IF NEW.kind = 'unit_break' AND NEW.deal_minor >= tag THEN
            RAISE EXCEPTION 'the deal is not cheaper than the tag'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.scope = 'vendor' AND NOT EXISTS (
        SELECT 1 FROM public.vendors WHERE id = NEW.scope_id
    ) THEN
        RAISE EXCEPTION 'that vendor is not in this mall'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_assert_opening() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_count integer;
    bad_lines integer;
BEGIN
    IF NEW.source_type <> 'opening' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF NEW.posting_key <> 'opening' THEN
        RAISE EXCEPTION 'an opening posting key is opening'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO bad_lines
    FROM public.journal_lines AS line
    WHERE line.journal_id = NEW.id
      AND NOT EXISTS (
          SELECT 1
          FROM public.chart_roles AS role
          WHERE role.account_id = line.account_id
      );

    IF line_count < 2 OR bad_lines > 0 THEN
        RAISE EXCEPTION 'an opening posts only to chart accounts'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_pack_checksum(run uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    reviewed text;
    live text;
BEGIN
    SELECT reviewed_checksum INTO reviewed FROM public.payout_runs WHERE id = run;
    live := public.stall_pack_checksum(run);
    IF reviewed IS NULL OR reviewed IS DISTINCT FROM live THEN
        RAISE EXCEPTION 'the ledger moved since you reviewed'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_assert_payout() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.source_type = 'payout' AND NOT NEW.is_reversal THEN
        RAISE EXCEPTION 'a payout journal is retired'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_period_close() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    retained_id uuid;
    period_start date;
BEGIN
    IF NEW.is_reversal THEN
        IF EXISTS (
            SELECT 1
            FROM public.journals AS original
            WHERE original.id = NEW.reverses_journal_id
              AND original.source_type = 'period_close'
        ) THEN
            RAISE EXCEPTION 'a period close is not reversible'
                USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
    END IF;

    IF NEW.source_type <> 'period_close' THEN
        RETURN NULL;
    END IF;

    IF NEW.posting_key <> 'period-close:' || NEW.period_id::text THEN
        RAISE EXCEPTION 'a period close posting key is its period'
            USING ERRCODE = '23514';
    END IF;

    SELECT starts_on INTO period_start
    FROM public.accounting_periods
    WHERE id = NEW.period_id;
    PERFORM public.stall_reject_earlier_open_period(NEW.book_id, period_start);

    SELECT account_id INTO retained_id
    FROM public.chart_roles
    WHERE role = 'retained_earnings';
    IF retained_id IS NULL THEN
        RAISE EXCEPTION 'a period close requires retained earnings'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        WITH movement AS (
            SELECT
                account.id AS account_id,
                sum(line.credit_minor - line.debit_minor) AS net_minor
            FROM public.journal_lines AS line
            JOIN public.journals AS posted ON posted.id = line.journal_id
            JOIN public.accounts AS account ON account.id = line.account_id
            WHERE posted.period_id = NEW.period_id
              AND posted.id <> NEW.id
              AND account.account_type IN ('revenue', 'expense')
            GROUP BY account.id
            HAVING sum(line.credit_minor - line.debit_minor) <> 0
        ),
        expected AS (
            SELECT
                movement.account_id,
                CASE WHEN movement.net_minor > 0 THEN movement.net_minor ELSE 0 END AS debit_minor,
                CASE WHEN movement.net_minor < 0 THEN -movement.net_minor ELSE 0 END AS credit_minor,
                NULL::text AS subledger_type,
                NULL::text AS subledger_ref
            FROM movement
            UNION ALL
            SELECT
                retained_id,
                CASE WHEN income.net_minor < 0 THEN -income.net_minor ELSE 0 END,
                CASE WHEN income.net_minor > 0 THEN income.net_minor ELSE 0 END,
                NULL::text,
                NULL::text
            FROM (
                SELECT COALESCE(sum(movement.net_minor), 0) AS net_minor
                FROM movement
            ) AS income
            WHERE income.net_minor <> 0
        ),
        actual AS (
            SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref
            FROM public.journal_lines
            WHERE journal_id = NEW.id
        )
        SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref FROM expected
        EXCEPT ALL
        SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref FROM actual
        UNION ALL
        (
            SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref FROM actual
            EXCEPT ALL
            SELECT account_id, debit_minor, credit_minor, subledger_type, subledger_ref FROM expected
        )
    ) THEN
        RAISE EXCEPTION 'a period close zeros that period income and expense into retained earnings'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_periods
    SET status = 'closed'
    WHERE id = NEW.period_id
      AND status = 'open';

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_register_close() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    expected bigint;
    difference bigint;
    variance_count integer;
    variance_cash bigint;
BEGIN
    IF TG_OP <> 'UPDATE' OR OLD.closed_at IS NOT NULL OR NEW.closed_at IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT session.opening_cash_minor + COALESCE((
        SELECT sum(line.debit_minor - line.credit_minor)
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        JOIN public.register_session_posts AS post ON post.journal_id = line.journal_id
        JOIN public.journals AS journal ON journal.id = line.journal_id
        WHERE post.session_id = session.id
          AND role.role = 'cash'
          AND journal.source_type <> 'register_variance'
    ), 0)
    INTO expected
    FROM public.register_sessions AS session
    WHERE session.id = NEW.id;

    difference := NEW.counted_cash_minor - expected;

    SELECT count(*), COALESCE(sum(line.debit_minor - line.credit_minor), 0)
    INTO variance_count, variance_cash
    FROM public.register_session_posts AS post
    JOIN public.journals AS journal ON journal.id = post.journal_id
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE post.session_id = NEW.id
      AND journal.source_type = 'register_variance'
      AND role.role = 'cash';

    IF difference = 0 AND variance_count = 0 THEN
        RETURN NEW;
    END IF;

    IF difference <> 0 AND variance_count = 1 AND variance_cash = difference THEN
        RETURN NEW;
    END IF;

    RAISE EXCEPTION 'counted cash does not match the expected drawer'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_assert_register_session() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    checks_count integer;
    check_row integer;
BEGIN
    IF NEW.source_type IN (
        'sale',
        'item_return',
        'rent_payment',
        'cash_disbursement',
        'gift_certificate_issue',
        'gift_card_issue',
        'store_credit_issue',
        'cash_drop',
        'register_variance',
        'layaway_deposit',
        'layaway_refund',
        'booth_deposit'
    ) AND NOT EXISTS (
        SELECT 1
        FROM public.register_session_posts
        WHERE journal_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'a drawer journal needs an open register'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_type IN ('sale', 'item_return', 'layaway_deposit', 'layaway_refund') AND NOT NEW.is_reversal THEN
        SELECT count(*) INTO checks_count
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'checks'
          AND (
              (NEW.source_type IN ('sale', 'layaway_deposit') AND line.debit_minor > 0)
              OR (NEW.source_type IN ('item_return', 'layaway_refund') AND line.credit_minor > 0)
          );

        SELECT count(*) INTO check_row
        FROM public.register_checks
        WHERE journal_id = NEW.id;

        IF checks_count <> check_row THEN
            RAISE EXCEPTION 'a check sale needs a check number'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_register_variance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_count integer;
    cash_line integer;
    short_line integer;
BEGIN
    IF NEW.source_type <> 'register_variance' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO cash_line
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash'
      AND line.subledger_type IS NULL
      AND (
          (line.debit_minor = NEW.debit_total_minor AND line.credit_minor = 0)
          OR (line.credit_minor = NEW.credit_total_minor AND line.debit_minor = 0)
      );

    SELECT count(*) INTO short_line
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash_over_short'
      AND line.subledger_type IS NULL
      AND (
          (line.debit_minor = NEW.debit_total_minor AND line.credit_minor = 0)
          OR (line.credit_minor = NEW.credit_total_minor AND line.debit_minor = 0)
      );

    IF NEW.debit_total_minor < 1 OR line_count <> 2 OR cash_line <> 1 OR short_line <> 1 THEN
        RAISE EXCEPTION 'register variance moves the difference between cash and over/short'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_rent_charge() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    assignment_ref text;
    charge_start date;
    expected bigint;
    line_count integer;
    debit_ok integer;
    credit_ok integer;
BEGIN
    IF NEW.source_type <> 'rent_charge' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF NOT (SELECT booth_rentals_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'booth rentals are turned off'
            USING ERRCODE = '23514';
    END IF;

    SELECT line.subledger_ref INTO assignment_ref
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'booth_rent_receivable'
      AND line.debit_minor > 0
      AND line.subledger_type = 'assignment';

    -- The key names the assignment and the rent period. The posting date may
    -- fall after the assignment ended (a departed vendor's last month), never
    -- before the period it charges.
    charge_start := public.stall_rent_period_of(substring(NEW.posting_key FROM '^rent-charge:[0-9a-f-]{36}:(.+)$'));
    IF assignment_ref IS NULL
       OR charge_start IS NULL
       OR NEW.posting_key <> 'rent-charge:' || assignment_ref || ':' || public.stall_rent_charge_suffix(charge_start)
       OR NEW.source_reference <> assignment_ref || ':' || public.stall_rent_charge_suffix(charge_start) THEN
        RAISE EXCEPTION 'a rent charge posting key is one booth assignment and one rent period'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.posting_date < charge_start THEN
        RAISE EXCEPTION 'rent is charged on or after the first day of its period'
            USING ERRCODE = '23514';
    END IF;

    PERFORM 1 FROM public.booth_assignments WHERE id = assignment_ref::uuid FOR UPDATE;
    expected := public.stall_rent_quote(assignment_ref::uuid, charge_start);

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO debit_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'booth_rent_receivable'
      AND line.debit_minor = expected
      AND line.subledger_type = 'assignment'
      AND line.subledger_ref = assignment_ref;

    SELECT count(*) INTO credit_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'rent_revenue'
      AND line.credit_minor = expected
      AND line.subledger_type IS NULL;

    IF line_count <> 2 OR debit_ok <> 1 OR credit_ok <> 1 THEN
        RAISE EXCEPTION 'a rent charge debits that assignment receivable and credits rent revenue for the stored rate'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_rent_payment() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    tender bigint;
    credit bigint;
    other integer;
    checks_debit bigint;
    check_rows integer;
BEGIN
    IF NEW.source_type <> 'rent_payment' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0) INTO tender
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role IN ('cash', 'checks', 'card')
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT COALESCE(sum(line.credit_minor), 0) INTO credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'booth_rent_receivable'
      AND line.credit_minor > 0
      AND line.debit_minor = 0
      AND line.subledger_type = 'assignment'
      AND line.subledger_ref IS NOT NULL;

    SELECT count(*) INTO other
    FROM public.journal_lines AS line
    WHERE line.journal_id = NEW.id
      AND NOT EXISTS (
          SELECT 1
          FROM public.chart_roles AS role
          WHERE role.account_id = line.account_id
            AND role.role IN ('cash', 'checks', 'card')
            AND line.debit_minor > 0
            AND line.credit_minor = 0
            AND line.subledger_type IS NULL
      )
      AND NOT EXISTS (
          SELECT 1
          FROM public.chart_roles AS role
          WHERE role.account_id = line.account_id
            AND role.role = 'booth_rent_receivable'
            AND line.credit_minor > 0
            AND line.debit_minor = 0
            AND line.subledger_type = 'assignment'
            AND line.subledger_ref IS NOT NULL
      );

    SELECT COALESCE(sum(line.debit_minor), 0) INTO checks_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'checks'
      AND line.debit_minor > 0
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT count(*) INTO check_rows
    FROM public.register_checks
    WHERE journal_id = NEW.id;

    IF tender < 1
        OR tender <> credit
        OR tender <> NEW.debit_total_minor
        OR credit <> NEW.credit_total_minor
        OR other <> 0
    THEN
        RAISE EXCEPTION 'a rent receipt debits a tender and credits those booth assignments'
            USING ERRCODE = '23514';
    END IF;

    IF checks_debit > 0 AND check_rows <> 1 THEN
        RAISE EXCEPTION 'a rent check needs a check number'
            USING ERRCODE = '23514';
    END IF;

    IF checks_debit = 0 AND check_rows <> 0 THEN
        RAISE EXCEPTION 'a cash or card rent receipt has no check number'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_sale_not_on_ticket() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    held integer;
    on_hand integer;
BEGIN
    SELECT COALESCE(sum(line.quantity), 0)::integer INTO held
    FROM public.ticket_lines AS line
    JOIN public.tickets AS ticket ON ticket.id = line.ticket_id
    WHERE line.item_id = NEW.item_id
      AND ticket.status IN ('open', 'parked', 'layaway');

    SELECT item.quantity INTO on_hand
    FROM public.items AS item
    WHERE item.id = NEW.item_id;

    IF held > on_hand THEN
        RAISE EXCEPTION 'an item is already on a ticket'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

-- The mall-wide sale's discount on a line worth `extended`, on that day, when
-- the sale is absorbed by `absorbed` ('vendor' or 'mall'); zero otherwise.
CREATE FUNCTION public.stall_mall_sale_off(extended bigint, on_date date, absorbed text) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE((
        SELECT public.stall_half_up(extended, sale.percent_bps)
        FROM public.mall_sales AS sale
        WHERE sale.starts_on <= on_date
          AND sale.ends_on >= on_date
          AND sale.absorbed_by = absorbed
        ORDER BY sale.starts_on DESC
        LIMIT 1
    ), 0)::bigint
$$;

CREATE FUNCTION public.stall_assert_sale_shape() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    sale_source text;
    sale_reversal boolean;
    sale_date date;
    tax_exempt boolean;
    commission_bps integer;
    tax_bps integer;
    snap_priced boolean;
    expected_commission bigint;
    expected_tax bigint;
    expected_discount bigint;
    expected_store bigint;
    picked_offer uuid;
    waiver boolean;
    tender_lines integer;
    tender_roles integer;
    tender_sum bigint;
    prices bigint;
    commissions bigint;
    taxes bigint;
    discounts bigint;
    store_discounts bigint;
    promo_debit bigint;
    promo_lines integer;
    net_commission bigint;
    commission_lines integer;
    commission_credit bigint;
    tax_lines integer;
    tax_credit bigint;
    payable_gaps integer;
    on_hand integer;
    foreign_lines integer;
    round_debit bigint;
    round_credit bigint;
    round_lines integer;
    cash_debit bigint;
    exact_cash bigint;
    round_delta integer;
    round_step integer;
    placement text;
    store_net bigint;
    store_lines integer;
    store_credit bigint;
    cogs_amount bigint;
    cogs_lines integer;
    cogs_debit bigint;
    inventory_credit bigint;
BEGIN
    IF TG_TABLE_NAME = 'sale_lines' THEN
        IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'a sale line cannot be changed'
                USING ERRCODE = '23514';
        END IF;

        SELECT journal.source_type, journal.is_reversal, journal.posting_date
        INTO sale_source, sale_reversal, sale_date
        FROM public.journals AS journal
        WHERE journal.id = NEW.journal_id;

        IF sale_source IS DISTINCT FROM 'sale' OR sale_reversal IS DISTINCT FROM false THEN
            RAISE EXCEPTION 'a sale line belongs on a sale'
                USING ERRCODE = '23514';
        END IF;

        snap_priced := current_setting('stall.snap_priced', true) = '1';

        SELECT item.placement,
               vendor.tax_exempt,
               CASE
                   WHEN item.placement = 'store' THEN 0
                   WHEN snap_priced THEN public.stall_commission_for(item.id, NEW.price_minor, sale_date)
                   ELSE COALESCE(item.commission_bps, vendor.commission_bps, mall.commission_bps)
               END,
               mall.tax_bps,
               item.quantity
        INTO placement, tax_exempt, commission_bps, tax_bps, on_hand
        FROM public.items AS item
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        CROSS JOIN public.mall AS mall
        WHERE item.id = NEW.item_id
        FOR UPDATE OF item;

        IF placement IS NULL THEN
            RAISE EXCEPTION 'a sale line needs an item'
                USING ERRCODE = '23514';
        END IF;

        IF placement = 'store' THEN
            tax_exempt := false;
        ELSIF tax_exempt IS NULL THEN
            RAISE EXCEPTION 'a sale line needs an item'
                USING ERRCODE = '23514';
        END IF;

        IF placement = 'consigned'
            AND EXISTS (
                SELECT 1
                FROM public.items AS aged
                CROSS JOIN public.mall AS mall_clock
                WHERE aged.id = NEW.item_id
                  AND aged.expires_on IS NOT NULL
                  AND aged.expires_on < (clock_timestamp() AT TIME ZONE mall_clock.time_zone)::date
                  AND aged.quantity > 0
                  AND NOT EXISTS (
                      SELECT 1 FROM public.item_dispositions AS disposition
                      WHERE disposition.item_id = aged.id
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM public.item_buys AS bought
                      WHERE bought.item_id = aged.id
                  )
            ) THEN
            RAISE EXCEPTION 'an expired piece needs a disposition'
                USING ERRCODE = '23514';
        END IF;

        expected_discount := 0;
        expected_store := 0;
        picked_offer := NULL;
        waiver := false;
        SELECT public.stall_line_discount(ticket.id, NEW.item_id, ticket.discount_kind, ticket.discount_value)
                   + line.line_discount_minor
                   + line.offer_discount_minor
                   + public.stall_mall_sale_off(NEW.price_minor * NEW.quantity, sale_date, 'vendor'),
               line.store_discount_minor
                   + public.stall_mall_sale_off(NEW.price_minor * NEW.quantity, sale_date, 'mall'),
               line.offer_id,
               ticket.tax_waiver_reason IS NOT NULL
        INTO expected_discount, expected_store, picked_offer, waiver
        FROM public.tickets AS ticket
        JOIN public.ticket_lines AS line ON line.ticket_id = ticket.id
        WHERE line.item_id = NEW.item_id
          AND ticket.status = 'open';
        IF NOT FOUND THEN
            expected_discount := 0;
            expected_store := 0;
            picked_offer := NULL;
            waiver := false;
        END IF;

        NEW.offer_id := picked_offer;

        IF NEW.discount_minor IS DISTINCT FROM expected_discount
            OR NEW.store_discount_minor IS DISTINCT FROM expected_store
            OR NEW.discount_minor < 0
            OR NEW.store_discount_minor < 0
            OR NEW.discount_minor + NEW.store_discount_minor > NEW.price_minor * NEW.quantity THEN
            RAISE EXCEPTION 'a sale discount does not match the ticket'
                USING ERRCODE = '23514';
        END IF;

        expected_commission := public.stall_half_up(NEW.price_minor * NEW.quantity - NEW.discount_minor, commission_bps);

        IF snap_priced THEN
            expected_tax := NEW.tax_minor;
        ELSIF tax_exempt OR waiver THEN
            expected_tax := 0;
        ELSE
            expected_tax := public.stall_tax_minor(
                NEW.price_minor * NEW.quantity - NEW.discount_minor - NEW.store_discount_minor,
                tax_bps
            );
        END IF;

        IF NEW.commission_minor IS DISTINCT FROM expected_commission THEN
            RAISE EXCEPTION 'a sale commission does not match the store take'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.tax_minor IS DISTINCT FROM expected_tax THEN
            RAISE EXCEPTION 'a sale tax does not match the mall rate'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.quantity > on_hand THEN
            RAISE EXCEPTION 'there are not enough on hand'
                USING ERRCODE = '23514';
        END IF;

        PERFORM public.stall_count_item(NEW.item_id, -NEW.quantity, 'sold', NEW.journal_id);

        RETURN NEW;
    END IF;

    IF NEW.source_type <> 'sale' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    SELECT count(*), count(DISTINCT role.role), COALESCE(sum(line.debit_minor), 0)
    INTO tender_lines, tender_roles, tender_sum
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND line.debit_minor > 0
      AND (
          role.role IN ('cash', 'card', 'checks', 'gift_certificate', 'gift_card', 'store_credit', 'layaway_deposit')
          OR (role.role = 'vendor_payable' AND line.subledger_type = 'vendor')
      );

    IF tender_lines < 1 OR tender_lines <> tender_roles THEN
        RAISE EXCEPTION 'a sale debits each tender once'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND line.debit_minor > 0
          AND (
              (role.role IN ('cash', 'card', 'checks') AND line.subledger_type IS NOT NULL)
              OR (
                  role.role IN ('gift_certificate', 'gift_card', 'store_credit')
                  AND line.subledger_type IS DISTINCT FROM role.role
              )
          )
    ) THEN
        RAISE EXCEPTION 'a sale debits each tender once'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.sale_lines WHERE journal_id = NEW.id) THEN
        RAISE EXCEPTION 'a sale needs an item'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(price_minor * quantity), 0),
           COALESCE(sum(commission_minor), 0),
           COALESCE(sum(tax_minor), 0),
           COALESCE(sum(discount_minor), 0),
           COALESCE(sum(store_discount_minor), 0)
    INTO prices, commissions, taxes, discounts, store_discounts
    FROM public.sale_lines
    WHERE journal_id = NEW.id;

    net_commission := commissions;

    SELECT COALESCE(sum(line.debit_minor), 0), count(*)::integer
    INTO promo_debit, promo_lines
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'promotion_expense'
      AND line.debit_minor > 0
      AND line.credit_minor = 0;

    IF store_discounts = 0 THEN
        IF promo_lines <> 0 OR promo_debit <> 0 THEN
            RAISE EXCEPTION 'a store deal is the mall''s expense'
                USING ERRCODE = '23514';
        END IF;
    ELSIF promo_lines <> 1 OR promo_debit <> store_discounts THEN
        RAISE EXCEPTION 'a store deal is the mall''s expense'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(line.debit_minor), 0), COALESCE(sum(line.credit_minor), 0), count(*)
    INTO round_debit, round_credit, round_lines
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash_rounding'
      AND (line.debit_minor > 0 OR line.credit_minor > 0);

    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO cash_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cash'
      AND line.debit_minor > 0;

    SELECT cash_round_minor INTO round_step FROM public.mall;

    exact_cash := prices - discounts - store_discounts + taxes - (tender_sum - cash_debit);
    round_delta := public.stall_cash_round_delta(exact_cash, round_step);

    IF cash_debit = 0 OR cash_debit <> tender_sum OR round_step IS NULL OR round_step < 1 THEN
        IF round_lines <> 0 OR tender_sum <> prices - discounts - store_discounts + taxes THEN
            RAISE EXCEPTION 'a sale debits the sold prices plus tax'
                USING ERRCODE = '23514';
        END IF;
    ELSIF exact_cash < 0
        OR cash_debit <> exact_cash + round_delta
        OR (round_delta = 0 AND round_lines <> 0)
        OR (round_delta > 0 AND (round_lines <> 1 OR round_credit <> round_delta OR round_debit <> 0))
        OR (round_delta < 0 AND (round_lines <> 1 OR round_debit <> -round_delta OR round_credit <> 0)) THEN
        RAISE EXCEPTION 'a cash sale rounds to the cash step'
            USING ERRCODE = '23514';
    END IF;

    IF tender_sum <> prices - discounts - store_discounts + taxes + round_credit - round_debit THEN
        RAISE EXCEPTION 'a sale debits the sold prices plus tax'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*), COALESCE(sum(line.credit_minor), 0)
    INTO commission_lines, commission_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'commission_revenue'
      AND line.credit_minor > 0;

    IF net_commission = 0 THEN
        IF commission_lines <> 0 THEN
            RAISE EXCEPTION 'a sale commission does not match the store take'
                USING ERRCODE = '23514';
        END IF;
    ELSIF commission_lines <> 1 OR commission_credit <> net_commission THEN
        RAISE EXCEPTION 'a sale commission does not match the store take'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*), COALESCE(sum(line.credit_minor), 0)
    INTO tax_lines, tax_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'sales_tax_payable'
      AND line.credit_minor > 0;

    IF taxes = 0 THEN
        IF tax_lines <> 0 THEN
            RAISE EXCEPTION 'a sale tax does not match the mall rate'
                USING ERRCODE = '23514';
        END IF;
    ELSIF tax_lines <> 1 OR tax_credit <> taxes THEN
        RAISE EXCEPTION 'a sale tax does not match the mall rate'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO payable_gaps
    FROM (
        SELECT item.vendor_id, sum(sale.price_minor * sale.quantity - sale.discount_minor - sale.commission_minor) AS owed
        FROM public.sale_lines AS sale
        JOIN public.items AS item ON item.id = sale.item_id
        WHERE sale.journal_id = NEW.id
          AND item.vendor_id IS NOT NULL
        GROUP BY item.vendor_id
    ) AS owed
    FULL OUTER JOIN (
        SELECT line.subledger_ref::uuid AS vendor_id,
               sum(line.credit_minor)::bigint AS credit_minor,
               count(*)::integer AS line_count
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'vendor_payable'
          AND line.credit_minor > 0
          AND line.subledger_type = 'vendor'
        GROUP BY line.subledger_ref
    ) AS posted ON posted.vendor_id = owed.vendor_id
    WHERE COALESCE(owed.owed, 0) IS DISTINCT FROM COALESCE(posted.credit_minor, 0)
       OR COALESCE(posted.line_count, 0) > 1
       OR (COALESCE(owed.owed, 0) = 0 AND posted.vendor_id IS NOT NULL)
       OR (COALESCE(owed.owed, 0) > 0 AND COALESCE(posted.line_count, 0) <> 1);

    IF payable_gaps > 0 THEN
        RAISE EXCEPTION 'a sale credits that vendor''s payable'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(sale.price_minor * sale.quantity - sale.discount_minor), 0)
    INTO store_net
    FROM public.sale_lines AS sale
    JOIN public.items AS item ON item.id = sale.item_id
    WHERE sale.journal_id = NEW.id
      AND item.placement = 'store';

    SELECT count(*), COALESCE(sum(line.credit_minor), 0)
    INTO store_lines, store_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'store_sales'
      AND line.credit_minor > 0;

    IF store_net = 0 THEN
        IF store_lines <> 0 THEN
            RAISE EXCEPTION 'a store sale credits store sales'
                USING ERRCODE = '23514';
        END IF;
    ELSIF store_lines <> 1 OR store_credit <> store_net THEN
        RAISE EXCEPTION 'a store sale credits store sales'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(item.cost_minor * sale.quantity), 0)
    INTO cogs_amount
    FROM public.sale_lines AS sale
    JOIN public.items AS item ON item.id = sale.item_id
    WHERE sale.journal_id = NEW.id
      AND item.placement = 'store'
      AND item.cost_minor IS NOT NULL;

    SELECT count(*), COALESCE(sum(line.debit_minor), 0)
    INTO cogs_lines, cogs_debit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'cost_of_goods'
      AND line.debit_minor > 0;

    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO inventory_credit
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'inventory'
      AND line.credit_minor > 0;

    IF tender_sum + round_debit + promo_debit + cogs_amount <> NEW.debit_total_minor
        OR tender_sum <> prices - discounts - store_discounts + taxes + round_credit - round_debit THEN
        RAISE EXCEPTION 'a sale debits the sold prices plus tax'
            USING ERRCODE = '23514';
    END IF;

    IF cogs_amount = 0 THEN
        IF cogs_lines <> 0 OR inventory_credit <> 0 THEN
            RAISE EXCEPTION 'a store sale relieves its cost'
                USING ERRCODE = '23514';
        END IF;
    ELSIF cogs_lines <> 1 OR cogs_debit <> cogs_amount OR inventory_credit <> cogs_amount THEN
        RAISE EXCEPTION 'a store sale relieves its cost'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS draw
        JOIN public.chart_roles AS draw_role ON draw_role.account_id = draw.account_id
        WHERE draw.journal_id = NEW.id
          AND draw_role.role = 'vendor_payable'
          AND draw.debit_minor > 0
          AND (
              draw.subledger_type IS DISTINCT FROM 'vendor'
              OR draw.debit_minor > COALESCE((
                  SELECT sum(prior.credit_minor - prior.debit_minor)
                  FROM public.journal_lines AS prior
                  JOIN public.chart_roles AS prior_role ON prior_role.account_id = prior.account_id
                  WHERE prior.journal_id <> NEW.id
                    AND prior_role.role = 'vendor_payable'
                    AND prior.subledger_type = 'vendor'
                    AND prior.subledger_ref = draw.subledger_ref
              ), 0)
          )
    ) THEN
        RAISE EXCEPTION 'a vendor draw is limited to the open payable'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS layaway
        JOIN public.chart_roles AS layaway_role ON layaway_role.account_id = layaway.account_id
        WHERE layaway.journal_id = NEW.id
          AND layaway_role.role = 'layaway_deposit'
          AND layaway.debit_minor > 0
          AND (
              layaway.subledger_type IS DISTINCT FROM 'ticket'
              OR layaway.debit_minor > COALESCE((
                  SELECT sum(prior.credit_minor - prior.debit_minor)
                  FROM public.journal_lines AS prior
                  JOIN public.chart_roles AS prior_role ON prior_role.account_id = prior.account_id
                  WHERE prior.journal_id <> NEW.id
                    AND prior_role.role = 'layaway_deposit'
                    AND prior.subledger_type = 'ticket'
                    AND prior.subledger_ref = layaway.subledger_ref
              ), 0)
          )
    ) THEN
        RAISE EXCEPTION 'a layaway deposit is limited to what was paid in'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO foreign_lines
    FROM public.journal_lines AS line
    WHERE line.journal_id = NEW.id
      AND NOT EXISTS (
          SELECT 1
          FROM public.chart_roles AS role
          WHERE role.account_id = line.account_id
            AND (
                (role.role IN ('cash', 'card', 'checks', 'gift_certificate', 'gift_card', 'store_credit', 'layaway_deposit') AND line.debit_minor > 0)
                OR (role.role = 'commission_revenue' AND line.credit_minor > 0)
                OR (role.role = 'sales_tax_payable' AND line.credit_minor > 0)
                OR (role.role = 'vendor_payable' AND line.credit_minor > 0)
                OR (role.role = 'vendor_payable' AND line.debit_minor > 0 AND line.subledger_type = 'vendor')
                OR (role.role = 'cash_rounding' AND (line.debit_minor > 0 OR line.credit_minor > 0))
                OR (role.role = 'promotion_expense' AND line.debit_minor > 0 AND line.credit_minor = 0)
                OR (role.role = 'store_sales' AND line.credit_minor > 0)
                OR (role.role = 'cost_of_goods' AND line.debit_minor > 0 AND line.credit_minor = 0)
                OR (role.role = 'inventory' AND line.credit_minor > 0 AND line.debit_minor = 0)
            )
      );

    IF foreign_lines > 0 THEN
        RAISE EXCEPTION 'a sale only credits commission, sales tax, and vendor payable'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_settlement() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    open_payable bigint;
    open_rent bigint;
    applied bigint;
    payable_ok integer;
    rent_gap integer;
BEGIN
    IF NEW.source_type <> 'settlement' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    -- A check already written has left the payable. Counting it again lets the
    -- settlement ask for more than the vendor is owed when rent sits between
    -- the real payable and that inflated figure.
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0) INTO open_payable
    FROM public.journal_lines AS line
    JOIN public.journals AS posted ON posted.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id <> NEW.id
      AND role.role = 'vendor_payable'
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.source_reference;

    SELECT COALESCE(sum(open_minor), 0) INTO open_rent
    FROM (
        SELECT sum(line.debit_minor - line.credit_minor) AS open_minor
        FROM public.journal_lines AS line
        JOIN public.journals AS posted ON posted.id = line.journal_id
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id <> NEW.id
          AND role.role = 'booth_rent_receivable'
          AND line.subledger_type = 'assignment'
          AND line.subledger_ref IN (
              SELECT assignment.id::text
              FROM public.booth_assignments AS assignment
              WHERE assignment.vendor_id = NEW.source_reference::uuid
          )
        GROUP BY line.subledger_ref
        HAVING sum(line.debit_minor - line.credit_minor) > 0
    ) AS booths;

    applied := LEAST(open_payable, open_rent);
    IF applied <= 0 THEN
        RAISE EXCEPTION 'a settlement nets a positive payable and open rent'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO payable_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'vendor_payable'
      AND line.debit_minor = applied
      AND line.credit_minor = 0
      AND line.subledger_ref = NEW.source_reference;

    SELECT count(*) INTO rent_gap
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'booth_rent_receivable'
      AND (
          line.debit_minor <> 0
          OR line.credit_minor <= 0
          OR line.credit_minor > COALESCE((
              SELECT sum(earlier.debit_minor - earlier.credit_minor)
              FROM public.journal_lines AS earlier
              JOIN public.chart_roles AS earlier_role ON earlier_role.account_id = earlier.account_id
              WHERE earlier.journal_id <> NEW.id
                AND earlier_role.role = 'booth_rent_receivable'
                AND earlier.subledger_type = 'assignment'
                AND earlier.subledger_ref = line.subledger_ref
          ), 0)
          OR line.subledger_type IS DISTINCT FROM 'assignment'
          OR NOT EXISTS (
              SELECT 1
              FROM public.booth_assignments AS assignment
              WHERE assignment.id::text = line.subledger_ref
                AND assignment.vendor_id = NEW.source_reference::uuid
          )
      );
    IF rent_gap = 0 AND (
        SELECT COALESCE(sum(line.credit_minor), 0)
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'booth_rent_receivable'
    ) <> applied THEN
        rent_gap := 1;
    END IF;

    IF payable_ok <> 1 OR rent_gap <> 0 THEN
        RAISE EXCEPTION 'a settlement clears the smaller of the open payable and the open rent'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role IN ('cash', 'bank', 'cash_in_safe')
    ) THEN
        RAISE EXCEPTION 'a settlement does not move cash'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_store_purchase() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.source_type <> 'store_purchase' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.id
    ) <> 2 OR NOT EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND role.role = 'store_purchases'
          AND line.debit_minor > 0
          AND line.credit_minor = 0
    ) OR NOT EXISTS (
        SELECT 1
        FROM public.journal_lines AS expense
        JOIN public.chart_roles AS expense_role ON expense_role.account_id = expense.account_id
        JOIN public.journal_lines AS payable ON payable.journal_id = NEW.id
        JOIN public.chart_roles AS payable_role ON payable_role.account_id = payable.account_id
        WHERE expense.journal_id = NEW.id
          AND expense_role.role = 'store_purchases'
          AND payable_role.role = 'vendor_payable'
          AND payable.credit_minor = expense.debit_minor
          AND payable.debit_minor = 0
          AND payable.subledger_type = 'vendor'
    ) THEN
        RAISE EXCEPTION 'a store purchase debits store purchases and credits the vendor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_store_use() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.source_type <> 'store_use' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF NEW.posting_key <> 'store-use:' || NEW.source_reference THEN
        RAISE EXCEPTION 'a store use posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.store_uses WHERE journal_id = NEW.id
    ) OR (
        SELECT count(*) FROM public.journal_lines WHERE journal_id = NEW.id
    ) <> 2 THEN
        RAISE EXCEPTION 'a store use names the piece'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_stored_value_issue() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    kind text;
    line_count integer;
    debit_ok integer;
    credit_ok integer;
BEGIN
    IF NEW.is_reversal OR NEW.source_type NOT IN (
        'gift_certificate_issue',
        'gift_card_issue',
        'store_credit_issue'
    ) THEN
        RETURN NULL;
    END IF;

    kind := CASE NEW.source_type
        WHEN 'gift_certificate_issue' THEN 'gift_certificate'
        WHEN 'gift_card_issue' THEN 'gift_card'
        ELSE 'store_credit'
    END;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO debit_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role IN ('cash', 'card', 'checks')
      AND line.debit_minor = NEW.debit_total_minor
      AND line.credit_minor = 0
      AND line.subledger_type IS NULL;

    SELECT count(*) INTO credit_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = kind
      AND line.credit_minor = NEW.credit_total_minor
      AND line.debit_minor = 0
      AND line.subledger_type = kind;

    IF NEW.debit_total_minor < 1 OR line_count <> 2 OR debit_ok <> 1 OR credit_ok <> 1 THEN
        RAISE EXCEPTION 'stored value is issued for cash, card, or a check'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_subledger_non_negative() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    journal_source text;
    worsened integer;
    negative_rent integer;
    negative_receivable integer;
    tax_balance bigint;
    stored_role text;
BEGIN
    SELECT source_type INTO journal_source
    FROM public.journals
    WHERE id = NEW.id;

    SELECT count(*) INTO worsened
    FROM (
        SELECT touched.subledger_ref
        FROM public.journal_lines AS touched
        JOIN public.chart_roles AS touched_role ON touched_role.account_id = touched.account_id
        WHERE touched.journal_id = NEW.id
          AND touched_role.role = 'vendor_payable'
          AND touched.subledger_type = 'vendor'
        GROUP BY touched.subledger_ref
        HAVING COALESCE((
            SELECT sum(line.credit_minor - line.debit_minor)
            FROM public.journal_lines AS line
            JOIN public.chart_roles AS role ON role.account_id = line.account_id
            WHERE role.role = 'vendor_payable'
              AND line.subledger_type = 'vendor'
              AND line.subledger_ref = touched.subledger_ref
        ), 0) < 0
        AND COALESCE((
            SELECT sum(line.credit_minor - line.debit_minor)
            FROM public.journal_lines AS line
            JOIN public.chart_roles AS role ON role.account_id = line.account_id
            WHERE role.role = 'vendor_payable'
              AND line.subledger_type = 'vendor'
              AND line.subledger_ref = touched.subledger_ref
        ), 0) < COALESCE((
            SELECT sum(prior.credit_minor - prior.debit_minor)
            FROM public.journal_lines AS prior
            JOIN public.chart_roles AS prior_role ON prior_role.account_id = prior.account_id
            WHERE prior.journal_id <> NEW.id
              AND prior_role.role = 'vendor_payable'
              AND prior.subledger_type = 'vendor'
              AND prior.subledger_ref = touched.subledger_ref
        ), 0)
    ) AS worse;

    IF worsened > 0 AND journal_source IS DISTINCT FROM 'vendor_memo' THEN
        RAISE EXCEPTION 'a vendor payable cannot go below zero'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO negative_rent
    FROM (
        SELECT line.subledger_ref
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = 'booth_rent_receivable'
          AND line.subledger_type = 'assignment'
          AND line.subledger_ref IN (
              SELECT touched.subledger_ref
              FROM public.journal_lines AS touched
              JOIN public.chart_roles AS touched_role ON touched_role.account_id = touched.account_id
              WHERE touched.journal_id = NEW.id
                AND touched_role.role = 'booth_rent_receivable'
                AND touched.subledger_type = 'assignment'
          )
        GROUP BY line.subledger_ref
        HAVING sum(line.debit_minor - line.credit_minor) < 0
    ) AS below;

    IF negative_rent > 0 THEN
        RAISE EXCEPTION 'a vendor payable and a booth rent receivable cannot go below zero'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO negative_receivable
    FROM (
        SELECT line.subledger_ref
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = 'vendor_receivable'
          AND line.subledger_type = 'vendor'
          AND line.subledger_ref IN (
              SELECT touched.subledger_ref
              FROM public.journal_lines AS touched
              JOIN public.chart_roles AS touched_role ON touched_role.account_id = touched.account_id
              WHERE touched.journal_id = NEW.id
                AND touched_role.role = 'vendor_receivable'
          )
        GROUP BY line.subledger_ref
        HAVING sum(line.debit_minor - line.credit_minor) < 0
    ) AS below;

    IF negative_receivable > 0 THEN
        RAISE EXCEPTION 'a vendor receivable cannot go below zero'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS touched
        JOIN public.chart_roles AS touched_role ON touched_role.account_id = touched.account_id
        WHERE touched.journal_id = NEW.id
          AND touched_role.role = 'sales_tax_payable'
    ) THEN
        SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0) INTO tax_balance
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = 'sales_tax_payable';
        IF tax_balance < 0 THEN
            RAISE EXCEPTION 'sales tax payable cannot go below zero'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    SELECT role.role INTO stored_role
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE role.role IN ('gift_certificate', 'gift_card', 'store_credit')
      AND line.subledger_ref IN (
          SELECT touched.subledger_ref
          FROM public.journal_lines AS touched
          JOIN public.chart_roles AS touched_role ON touched_role.account_id = touched.account_id
          WHERE touched.journal_id = NEW.id
            AND touched_role.role = role.role
      )
    GROUP BY role.role, line.subledger_ref
    HAVING sum(line.credit_minor - line.debit_minor) < 0
    LIMIT 1;

    IF stored_role = 'gift_certificate' THEN
        RAISE EXCEPTION 'a gift certificate cannot go below zero'
            USING ERRCODE = '23514';
    ELSIF stored_role = 'gift_card' THEN
        RAISE EXCEPTION 'a gift card cannot go below zero'
            USING ERRCODE = '23514';
    ELSIF stored_role = 'store_credit' THEN
        RAISE EXCEPTION 'store credit cannot go below zero'
            USING ERRCODE = '23514';
    END IF;

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_tax_payment() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_count integer;
    tax_ok integer;
    cash_ok integer;
BEGIN
    IF NEW.source_type <> 'tax_payment' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF NEW.posting_key <> 'tax-payment:' || NEW.source_reference THEN
        RAISE EXCEPTION 'a tax payment posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO line_count
    FROM public.journal_lines
    WHERE journal_id = NEW.id;

    SELECT count(*) INTO tax_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'sales_tax_payable'
      AND line.debit_minor > 0
      AND line.subledger_type IS NULL;

    SELECT count(*) INTO cash_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND role.role = 'bank'
      AND line.credit_minor > 0
      AND line.subledger_type IS NULL;

    IF line_count <> 2 OR tax_ok <> 1 OR cash_ok <> 1 THEN
        RAISE EXCEPTION 'a tax payment debits sales tax payable and credits the bank'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assert_ticket() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    missing_lines integer;
    extra_lines integer;
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.status = 'posted' THEN
            RAISE EXCEPTION 'a posted ticket cannot be discarded'
                USING ERRCODE = '23514';
        END IF;
        DELETE FROM public.ticket_lines WHERE ticket_id = OLD.id;
        RETURN OLD;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = NEW.session_id
          AND session.closed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'a ticket belongs on an open register'
            USING ERRCODE = '23514';
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'open' OR NEW.posted_journal_id IS NOT NULL THEN
            RAISE EXCEPTION 'a ticket opens before it is paid'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id OR OLD.status = 'posted' THEN
        RAISE EXCEPTION 'a posted ticket cannot change'
            USING ERRCODE = '23514';
    END IF;

    IF OLD.status = 'open'
        AND NEW.status = 'open'
        AND NEW.session_id IS NOT DISTINCT FROM OLD.session_id
        AND NEW.posted_journal_id IS NULL THEN
        PERFORM public.stall_refuse_ticket_discount(NEW.id, NEW.discount_kind, NEW.discount_value);
        RETURN NEW;
    END IF;

    IF NEW.discount_kind IS DISTINCT FROM OLD.discount_kind
        OR NEW.discount_value IS DISTINCT FROM OLD.discount_value
        OR NEW.discount_reason IS DISTINCT FROM OLD.discount_reason
        OR NEW.tax_waiver_reason IS DISTINCT FROM OLD.tax_waiver_reason THEN
        RAISE EXCEPTION 'a posted ticket cannot change'
            USING ERRCODE = '23514';
    END IF;

    IF OLD.status = 'open' AND NEW.status = 'parked' AND NEW.posted_journal_id IS NULL
        AND NEW.session_id IS NOT DISTINCT FROM OLD.session_id THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'parked' AND NEW.status = 'open' AND NEW.posted_journal_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'open' AND NEW.status = 'layaway' AND NEW.posted_journal_id IS NULL
        AND NEW.session_id IS NOT DISTINCT FROM OLD.session_id THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'layaway' AND NEW.status = 'open' AND NEW.posted_journal_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF OLD.status <> 'open' OR NEW.status <> 'posted' OR NEW.session_id IS DISTINCT FROM OLD.session_id THEN
        RAISE EXCEPTION 'a posted ticket cannot change'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.ticket_lines WHERE ticket_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'a ticket needs an item'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.journals AS journal
        JOIN public.register_session_posts AS post ON post.journal_id = journal.id
        WHERE journal.id = NEW.posted_journal_id
          AND journal.source_type = 'sale'
          AND journal.is_reversal = false
          AND post.session_id = NEW.session_id
    ) THEN
        RAISE EXCEPTION 'a paid ticket must match its sale'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*) INTO missing_lines
    FROM (
        SELECT item_id, price_minor, quantity
        FROM public.ticket_lines
        WHERE ticket_id = NEW.id
        EXCEPT ALL
        SELECT item_id, price_minor, quantity
        FROM public.sale_lines
        WHERE journal_id = NEW.posted_journal_id
    ) AS missing;

    SELECT count(*) INTO extra_lines
    FROM (
        SELECT item_id, price_minor, quantity
        FROM public.sale_lines
        WHERE journal_id = NEW.posted_journal_id
        EXCEPT ALL
        SELECT item_id, price_minor, quantity
        FROM public.ticket_lines
        WHERE ticket_id = NEW.id
    ) AS extra;

    IF missing_lines > 0 OR extra_lines > 0 THEN
        RAISE EXCEPTION 'a paid ticket must match its sale'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_assert_ticket_line() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    ticket_status text;
    item uuid;
    line_item uuid;
    line_ticket uuid;
    on_hand integer;
    held integer;
    picked uuid;
    vendor_off bigint;
    store_off bigint;
    net bigint;
    seller uuid;
    locked_seller uuid;
    seller_name text;
BEGIN
    IF TG_OP = 'DELETE' THEN
        line_item := OLD.item_id;
        line_ticket := OLD.ticket_id;
    ELSE
        line_item := NEW.item_id;
        line_ticket := NEW.ticket_id;
    END IF;

    SELECT ticket.status INTO ticket_status
    FROM public.tickets AS ticket
    WHERE ticket.id = line_ticket
    FOR UPDATE;

    IF ticket_status IS NULL THEN
        RAISE EXCEPTION 'a ticket line needs a ticket'
            USING ERRCODE = '23514';
    END IF;

    IF ticket_status <> 'open' AND NOT (TG_OP = 'DELETE' AND ticket_status IN ('parked', 'layaway')) THEN
        RAISE EXCEPTION 'a posted ticket cannot change'
            USING ERRCODE = '23514';
    END IF;

    -- The vendor's lock comes before the item row, the same order as a count
    -- change by hand. Make inactive takes it exclusively, so a vendor never
    -- leaves with one of their pieces going onto a sale at the same moment.
    SELECT item_row.vendor_id INTO seller
    FROM public.items AS item_row
    WHERE item_row.id = line_item;
    IF seller IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock_shared(87401, hashtext(seller::text));
    END IF;

    SELECT item_row.id, item_row.quantity, item_row.vendor_id INTO item, on_hand, locked_seller
    FROM public.items AS item_row
    WHERE item_row.id = line_item
    FOR UPDATE OF item_row;

    IF item IS NULL THEN
        RAISE EXCEPTION 'a ticket line needs an item'
            USING ERRCODE = '23514';
    END IF;
    IF locked_seller IS DISTINCT FROM seller THEN
        RAISE EXCEPTION 'That item just changed. Try again.'
            USING ERRCODE = '40001';
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    IF seller IS NOT NULL THEN
        SELECT vendor.name INTO seller_name
        FROM public.vendors AS vendor
        WHERE vendor.id = seller
          AND NOT vendor.active;
        IF FOUND THEN
            RAISE EXCEPTION 'This piece belongs to %, who has left the store. Please set it aside and give it to the manager.', seller_name
                USING ERRCODE = '23514';
        END IF;
    END IF;

    SELECT deal.picked_offer, deal.vendor_discount, deal.store_discount
    INTO picked, vendor_off, store_off
    FROM public.stall_quantity_deal(NEW.item_id, NEW.quantity, NEW.price_minor) AS deal;

    IF NOT FOUND THEN
        picked := NULL;
        vendor_off := 0;
        store_off := 0;
    END IF;

    NEW.offer_id := picked;
    NEW.offer_discount_minor := COALESCE(vendor_off, 0);
    NEW.store_discount_minor := COALESCE(store_off, 0);
    net := NEW.price_minor * NEW.quantity - NEW.offer_discount_minor - NEW.store_discount_minor;

    IF NEW.line_discount_kind IS NULL THEN
        NEW.line_discount_minor := 0;
        NEW.line_discount_value := NULL;
        NEW.line_discount_reason := NULL;
    ELSE
        IF NEW.line_discount_kind = 'percent' THEN
            NEW.line_discount_minor := public.stall_half_up(net, NEW.line_discount_value);
        ELSE
            NEW.line_discount_minor := NEW.line_discount_value;
        END IF;
        IF NEW.line_discount_minor < 1 OR NEW.line_discount_minor > net THEN
            RAISE EXCEPTION 'the discount is more than the price'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    SELECT COALESCE(sum(line.quantity), 0)::integer INTO held
    FROM public.ticket_lines AS line
    JOIN public.tickets AS ticket ON ticket.id = line.ticket_id
    WHERE line.item_id = NEW.item_id
      AND ticket.status IN ('open', 'parked', 'layaway')
      AND line.ticket_id <> NEW.ticket_id;

    IF NEW.quantity + held > on_hand THEN
        IF held > 0 THEN
            RAISE EXCEPTION 'an item is already on a ticket'
                USING ERRCODE = '23514';
        END IF;
        RAISE EXCEPTION 'there are not enough on hand'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_assert_vendor_memo() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.source_type <> 'vendor_memo' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF NEW.posting_key <> 'vendor-memo:' || NEW.source_reference THEN
        RAISE EXCEPTION 'a vendor memo posting key is its source reference'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.vendor_memos WHERE journal_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'a vendor memo names the vendor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_assign_payout_run_no() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    assigned bigint;
BEGIN
    UPDATE public.book_payout_run_counters
    SET last_no = last_no + 1
    WHERE book_id = NEW.book_id
    RETURNING last_no INTO assigned;
    IF assigned IS NULL THEN
        RAISE EXCEPTION 'a payout run needs a book counter'
            USING ERRCODE = '23514';
    END IF;
    NEW.run_no := assigned;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_cash_round_delta(exact_cents bigint, step integer) RETURNS bigint
    LANGUAGE sql IMMUTABLE STRICT
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT CASE
        WHEN step < 1 OR exact_cents < 0 THEN 0::bigint
        WHEN exact_cents % step = 0 THEN 0::bigint
        WHEN (exact_cents % step) * 2 <= step THEN -(exact_cents % step)
        ELSE step - (exact_cents % step)
    END;
$$;

CREATE FUNCTION public.stall_close_quiet_period(closed_period uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    period_book uuid;
    period_start date;
    period_status text;
BEGIN
    SELECT book_id INTO period_book
    FROM public.accounting_periods
    WHERE id = closed_period;
    IF period_book IS NULL THEN
        RAISE EXCEPTION 'journal period does not exist'
            USING ERRCODE = '23503';
    END IF;

    PERFORM 1
    FROM public.ledger_books
    WHERE id = period_book
    FOR UPDATE;

    SELECT starts_on, status
    INTO period_start, period_status
    FROM public.accounting_periods
    WHERE id = closed_period
    FOR UPDATE;
    IF period_status IS NULL THEN
        RAISE EXCEPTION 'journal period does not exist'
            USING ERRCODE = '23503';
    END IF;
    IF period_status <> 'open' THEN
        RAISE EXCEPTION 'a closed period refuses a new journal'
            USING ERRCODE = '23514';
    END IF;

    PERFORM public.stall_reject_earlier_open_period(period_book, period_start);

    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.journals AS posted ON posted.id = line.journal_id
        JOIN public.accounts AS account ON account.id = line.account_id
        WHERE posted.period_id = closed_period
          AND account.account_type IN ('revenue', 'expense')
        GROUP BY account.id
        HAVING sum(line.credit_minor - line.debit_minor) <> 0
    ) THEN
        RAISE EXCEPTION 'a period with income or expense closes by a journal'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.journals AS posted
        WHERE posted.period_id = closed_period
          AND EXISTS (
              SELECT 1
              FROM public.journal_lines AS line
              JOIN public.accounts AS account ON account.id = line.account_id
              WHERE line.journal_id = posted.id
                AND account.account_type IN ('revenue', 'expense')
          )
          AND NOT (
              (
                  posted.is_reversal
                  AND EXISTS (
                      SELECT 1
                      FROM public.journals AS original
                      WHERE original.id = posted.reverses_journal_id
                        AND original.period_id = closed_period
                  )
              )
              OR (
                  NOT posted.is_reversal
                  AND EXISTS (
                      SELECT 1
                      FROM public.journals AS reversal
                      WHERE reversal.reverses_journal_id = posted.id
                        AND reversal.period_id = closed_period
                  )
              )
          )
    ) THEN
        RAISE EXCEPTION 'a period with income or expense closes by a journal'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_periods
    SET status = 'closed'
    WHERE id = closed_period
      AND status = 'open';
END;
$$;

CREATE FUNCTION public.stall_commission_for(item uuid, unit_price bigint, on_date date) RETURNS integer
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    rank integer;
    top integer;
    rates integer;
    chosen integer;
BEGIN
    IF item IS NULL OR unit_price IS NULL OR unit_price < 0 OR on_date IS NULL THEN
        RAISE EXCEPTION 'a commission price is required'
            USING ERRCODE = '23514';
    END IF;

    SELECT max(CASE
            WHEN rule.item_id = item THEN 3
            WHEN rule.vendor_id IS NOT NULL THEN 2
            ELSE 1
        END)
    INTO rank
    FROM public.commission_rules AS rule
    JOIN public.items AS piece ON piece.id = item
    WHERE unit_price >= rule.min_minor
      AND (rule.max_minor IS NULL OR unit_price <= rule.max_minor)
      AND rule.starts_on <= on_date
      AND (rule.ends_on IS NULL OR rule.ends_on >= on_date)
      AND (
          rule.item_id = item
          OR (rule.item_id IS NULL AND rule.vendor_id IS NOT DISTINCT FROM piece.vendor_id AND rule.vendor_id IS NOT NULL)
          OR (rule.item_id IS NULL AND rule.vendor_id IS NULL)
      );

    IF rank IS NULL THEN
        SELECT CASE
                WHEN piece.placement = 'store' THEN 0
                ELSE COALESCE(piece.commission_bps, vendor.commission_bps, mall.commission_bps)
            END
        INTO chosen
        FROM public.items AS piece
        LEFT JOIN public.vendors AS vendor ON vendor.id = piece.vendor_id
        CROSS JOIN public.mall AS mall
        WHERE piece.id = item;

        RETURN COALESCE(chosen, 0);
    END IF;

    SELECT max(rule.priority)
    INTO top
    FROM public.commission_rules AS rule
    JOIN public.items AS piece ON piece.id = item
    WHERE unit_price >= rule.min_minor
      AND (rule.max_minor IS NULL OR unit_price <= rule.max_minor)
      AND rule.starts_on <= on_date
      AND (rule.ends_on IS NULL OR rule.ends_on >= on_date)
      AND (
          (rank = 3 AND rule.item_id = item)
          OR (rank = 2 AND rule.item_id IS NULL AND rule.vendor_id IS NOT DISTINCT FROM piece.vendor_id)
          OR (rank = 1 AND rule.item_id IS NULL AND rule.vendor_id IS NULL)
      );

    SELECT count(DISTINCT rule.bps), min(rule.bps)
    INTO rates, chosen
    FROM public.commission_rules AS rule
    JOIN public.items AS piece ON piece.id = item
    WHERE rule.priority = top
      AND unit_price >= rule.min_minor
      AND (rule.max_minor IS NULL OR unit_price <= rule.max_minor)
      AND rule.starts_on <= on_date
      AND (rule.ends_on IS NULL OR rule.ends_on >= on_date)
      AND (
          (rank = 3 AND rule.item_id = item)
          OR (rank = 2 AND rule.item_id IS NULL AND rule.vendor_id IS NOT DISTINCT FROM piece.vendor_id)
          OR (rank = 1 AND rule.item_id IS NULL AND rule.vendor_id IS NULL)
      );

    IF rates IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'two commission rules are equally specific'
            USING ERRCODE = '23514';
    END IF;

    RETURN chosen;
END;
$$;

CREATE FUNCTION public.stall_confirm_markdown(proposal uuid, actor text, override_floor boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    piece uuid;
    step uuid;
    proposed bigint;
    current_price bigint;
    floor_minor bigint;
BEGIN
    SELECT row.item_id, row.step_id, row.proposed_minor
    INTO piece, step, proposed
    FROM public.markdown_proposals AS row
    WHERE row.id = proposal
      AND row.status = 'proposed'
    FOR UPDATE;

    IF piece IS NULL THEN
        RAISE EXCEPTION 'that markdown is not waiting'
            USING ERRCODE = '23514';
    END IF;

    SELECT item.price_minor INTO current_price
    FROM public.items AS item
    WHERE item.id = piece
    FOR UPDATE;

    SELECT floor.floor_minor INTO floor_minor
    FROM public.item_floors AS floor
    WHERE floor.item_id = piece;

    IF floor_minor IS NOT NULL AND proposed < floor_minor AND override_floor IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'a markdown stays at or above the floor'
            USING ERRCODE = '23514';
    END IF;

    IF floor_minor IS NOT NULL AND proposed < floor_minor THEN
        IF actor IS NULL OR btrim(actor) = '' THEN
            RAISE EXCEPTION 'a floor override names its actor'
                USING ERRCODE = '23514';
        END IF;
        INSERT INTO public.audit_events (actor, role, action, entity_type, entity_id, request_id)
        VALUES (btrim(actor), 'owner', 'markdown-floor', 'item', piece::text, proposal::text);
    END IF;

    INSERT INTO public.item_price_events (item_id, step_id, prior_minor, price_minor, applied_on)
    VALUES (piece, step, current_price, proposed, (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall AS mall));

    UPDATE public.markdown_proposals
    SET status = 'confirmed'
    WHERE id = proposal;
END;
$$;

CREATE FUNCTION public.stall_csv_field(value text) RETURNS text
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT CASE
        WHEN value IS NULL OR value = '' THEN ''
        WHEN value ~ '[",\n\r]' THEN '"' || replace(value, '"', '""') || '"'
        ELSE value
    END;
$$;

CREATE FUNCTION public.stall_export_file_hash(system text, from_date date, to_date date) RETURNS text
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    row text;
    body text := '';
BEGIN
    FOR row IN
        SELECT line
        FROM public.stall_export_journal_csv(system, from_date, to_date) AS line
    LOOP
        body := body || row || E'\n';
    END LOOP;

    RETURN md5(body);
END;
$$;

CREATE FUNCTION public.stall_export_journal_csv(system text, from_date date, to_date date, tax_rate text DEFAULT 'Tax Exempt'::text) RETURNS SETOF text
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF system IS NULL OR system NOT IN ('quickbooks', 'xero') THEN
        RAISE EXCEPTION 'the export system must be quickbooks or xero'
            USING ERRCODE = '23514';
    END IF;
    IF from_date IS NULL OR to_date IS NULL OR from_date > to_date THEN
        RAISE EXCEPTION 'the export range ends before it starts'
            USING ERRCODE = '23514';
    END IF;
    IF tax_rate IS NULL OR btrim(tax_rate) = '' THEN
        RAISE EXCEPTION 'a tax rate is required'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.export_lines AS line
        WHERE line.posting_date >= from_date
          AND line.posting_date <= to_date
    ) THEN
        RAISE EXCEPTION 'no posted lines in that range'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.export_lines AS line
        JOIN public.journals AS journal
            ON journal.journal_no = line.journal_no
           AND journal.posting_key = line.posting_key
        JOIN public.accounts AS account
            ON account.book_id = journal.book_id
           AND account.code = line.account_code
        LEFT JOIN public.chart_roles AS role
            ON role.account_id = account.id
        LEFT JOIN public.export_accounts AS mapped
            ON mapped.role = role.role
           AND mapped.system = stall_export_journal_csv.system
        WHERE line.posting_date >= from_date
          AND line.posting_date <= to_date
          AND mapped.external_code IS NULL
    ) THEN
        RAISE EXCEPTION 'a posted line has no export account'
            USING ERRCODE = '23514';
    END IF;

    IF system = 'quickbooks' THEN
        RETURN NEXT 'Journal No.,Journal Date,Account Name,Debits,Credits,Description,Name';
    ELSE
        RETURN NEXT '*Narration,*Date,Description,*AccountCode,*TaxRate,*Amount,TrackingName1,TrackingOption1,TrackingName2,TrackingOption2';
    END IF;

    RETURN QUERY
    SELECT
        CASE
            WHEN stall_export_journal_csv.system = 'quickbooks' THEN
                public.stall_csv_field(line.journal_no::text)
                || ',' || public.stall_csv_field(to_char(line.posting_date, 'MM/DD/YYYY'))
                || ',' || public.stall_csv_field(mapped.external_code)
                || ',' || public.stall_csv_field(
                    CASE
                        WHEN line.debit_minor > 0 THEN to_char(
                            line.debit_minor::numeric / (10::numeric ^ book.currency_scale),
                            'FM999999999999990' || CASE
                                WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                                ELSE ''
                            END
                        )
                        ELSE ''
                    END
                )
                || ',' || public.stall_csv_field(
                    CASE
                        WHEN line.credit_minor > 0 THEN to_char(
                            line.credit_minor::numeric / (10::numeric ^ book.currency_scale),
                            'FM999999999999990' || CASE
                                WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                                ELSE ''
                            END
                        )
                        ELSE ''
                    END
                )
                || ',' || public.stall_csv_field(line.posting_key || ' ' || line.description)
                || ',' || public.stall_csv_field(
                    CASE
                        WHEN line.subledger_type = 'vendor' THEN vendor.name
                        WHEN line.subledger_type = 'assignment' THEN stay_vendor.name || ' (' || booth.name || ')'
                        ELSE ''
                    END
                )
            ELSE
                public.stall_csv_field(line.posting_key)
                || ',' || public.stall_csv_field(to_char(line.posting_date, 'YYYY-MM-DD'))
                || ',' || public.stall_csv_field(line.description)
                || ',' || public.stall_csv_field(mapped.external_code)
                || ',' || public.stall_csv_field(tax_rate)
                || ',' || public.stall_csv_field(
                    to_char(
                        CASE
                            WHEN line.debit_minor > 0 THEN line.debit_minor::numeric
                            ELSE -line.credit_minor::numeric
                        END / (10::numeric ^ book.currency_scale),
                        'FM999999999999990' || CASE
                            WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                            ELSE ''
                        END
                    )
                )
                || ',,,,'
        END
    FROM public.export_lines AS line
    JOIN public.journals AS journal
        ON journal.journal_no = line.journal_no
       AND journal.posting_key = line.posting_key
    JOIN public.ledger_books AS book
        ON book.id = journal.book_id
    JOIN public.accounts AS account
        ON account.book_id = journal.book_id
       AND account.code = line.account_code
    JOIN public.chart_roles AS role
        ON role.account_id = account.id
    JOIN public.export_accounts AS mapped
        ON mapped.role = role.role
       AND mapped.system = stall_export_journal_csv.system
    LEFT JOIN public.vendors AS vendor
        ON line.subledger_type = 'vendor'
       AND vendor.id = line.subledger_ref::uuid
    LEFT JOIN public.booth_assignments AS stay
        ON line.subledger_type = 'assignment'
       AND stay.id = line.subledger_ref::uuid
    LEFT JOIN public.booths AS booth
        ON booth.id = stay.booth_id
    LEFT JOIN public.vendors AS stay_vendor
        ON stay_vendor.id = stay.vendor_id
    WHERE line.posting_date >= from_date
      AND line.posting_date <= to_date
    ORDER BY line.posting_date, line.journal_no, line.line_no;
END;
$$;

CREATE FUNCTION public.stall_export_tie_delta(system text, from_date date, to_date date) RETURNS bigint
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    ledger_debit bigint;
    ledger_credit bigint;
    file_debit bigint;
    file_credit bigint;
    inside_debit bigint;
    inside_credit bigint;
    balance_debit bigint;
    balance_credit bigint;
BEGIN
    IF system IS NULL OR system NOT IN ('quickbooks', 'xero') THEN
        RAISE EXCEPTION 'the export system must be quickbooks or xero'
            USING ERRCODE = '23514';
    END IF;
    IF from_date IS NULL OR to_date IS NULL OR from_date > to_date THEN
        RAISE EXCEPTION 'the export range ends before it starts'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM public.export_lines AS line
        WHERE line.posting_date >= from_date
          AND line.posting_date <= to_date
    ) THEN
        RETURN 0;
    END IF;

    PERFORM line
    FROM public.stall_export_journal_csv(system, from_date, to_date) AS line;

    SELECT COALESCE(sum(line.debit_minor), 0), COALESCE(sum(line.credit_minor), 0)
    INTO ledger_debit, ledger_credit
    FROM public.export_lines AS line
    WHERE line.posting_date >= from_date
      AND line.posting_date <= to_date;

    IF system = 'quickbooks' THEN
        SELECT
            COALESCE(sum(
                CASE
                    WHEN line.debit_minor > 0 THEN round(
                        to_char(
                            line.debit_minor::numeric / (10::numeric ^ book.currency_scale),
                            'FM999999999999990' || CASE
                                WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                                ELSE ''
                            END
                        )::numeric * (10::numeric ^ book.currency_scale)
                    )::bigint
                    ELSE 0
                END
            ), 0),
            COALESCE(sum(
                CASE
                    WHEN line.credit_minor > 0 THEN round(
                        to_char(
                            line.credit_minor::numeric / (10::numeric ^ book.currency_scale),
                            'FM999999999999990' || CASE
                                WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                                ELSE ''
                            END
                        )::numeric * (10::numeric ^ book.currency_scale)
                    )::bigint
                    ELSE 0
                END
            ), 0)
        INTO file_debit, file_credit
        FROM public.export_lines AS line
        JOIN public.journals AS journal
            ON journal.journal_no = line.journal_no
           AND journal.posting_key = line.posting_key
        JOIN public.ledger_books AS book
            ON book.id = journal.book_id
        WHERE line.posting_date >= from_date
          AND line.posting_date <= to_date;
    ELSE
        SELECT
            COALESCE(sum(
                CASE
                    WHEN signed > 0 THEN signed
                    ELSE 0
                END
            ), 0),
            COALESCE(sum(
                CASE
                    WHEN signed < 0 THEN -signed
                    ELSE 0
                END
            ), 0)
        INTO file_debit, file_credit
        FROM (
            SELECT round(
                to_char(
                    CASE
                        WHEN line.debit_minor > 0 THEN line.debit_minor::numeric
                        ELSE -line.credit_minor::numeric
                    END / (10::numeric ^ book.currency_scale),
                    'FM999999999999990' || CASE
                        WHEN book.currency_scale > 0 THEN '.' || repeat('0', book.currency_scale)
                        ELSE ''
                    END
                )::numeric * (10::numeric ^ book.currency_scale)
            )::bigint AS signed
            FROM public.export_lines AS line
            JOIN public.journals AS journal
                ON journal.journal_no = line.journal_no
               AND journal.posting_key = line.posting_key
            JOIN public.ledger_books AS book
                ON book.id = journal.book_id
            WHERE line.posting_date >= from_date
              AND line.posting_date <= to_date
        ) AS filed;
    END IF;

    SELECT
        COALESCE(sum(inside.debit_minor), 0),
        COALESCE(sum(inside.credit_minor), 0),
        COALESCE(sum(balance.debit_minor), 0),
        COALESCE(sum(balance.credit_minor), 0)
    INTO inside_debit, inside_credit, balance_debit, balance_credit
    FROM (
        SELECT
            account.id AS account_id,
            COALESCE(sum(line.debit_minor), 0) AS debit_minor,
            COALESCE(sum(line.credit_minor), 0) AS credit_minor
        FROM public.journal_lines AS line
        JOIN public.journals AS journal ON journal.id = line.journal_id
        JOIN public.accounts AS account ON account.id = line.account_id
        JOIN public.chart_roles AS role ON role.account_id = account.id
        JOIN public.export_accounts AS mapped
            ON mapped.role = role.role
           AND mapped.system = stall_export_tie_delta.system
        WHERE journal.posting_date >= from_date
          AND journal.posting_date <= to_date
          AND NOT EXISTS (
              SELECT 1
              FROM public.journal_lines AS other
              JOIN public.journals AS other_journal ON other_journal.id = other.journal_id
              WHERE other.account_id = account.id
                AND (
                    other_journal.posting_date < from_date
                    OR other_journal.posting_date > to_date
                )
          )
        GROUP BY account.id
    ) AS inside
    JOIN public.account_balances AS balance ON balance.account_id = inside.account_id;

    RETURN abs(ledger_debit - file_debit)
        + abs(ledger_credit - file_credit)
        + abs(inside_debit - balance_debit)
        + abs(inside_credit - balance_credit);
END;
$$;

CREATE FUNCTION public.stall_guard_capabilities_stock() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF OLD.consignment_enabled AND NOT NEW.consignment_enabled AND EXISTS (
        SELECT 1 FROM public.items WHERE placement = 'consigned' AND quantity > 0
    ) THEN
        RAISE EXCEPTION 'consignment still has items on hand'
            USING ERRCODE = '23514';
    END IF;
    IF OLD.store_stock_enabled AND NOT NEW.store_stock_enabled AND EXISTS (
        SELECT 1 FROM public.items WHERE placement = 'store' AND quantity > 0
    ) THEN
        RAISE EXCEPTION 'store stock still has items on hand'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_commission_rule() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.commission_rules AS other
        WHERE other.id IS DISTINCT FROM NEW.id
          AND other.priority = NEW.priority
          AND other.bps IS DISTINCT FROM NEW.bps
          AND other.item_id IS NOT DISTINCT FROM NEW.item_id
          AND other.vendor_id IS NOT DISTINCT FROM NEW.vendor_id
          AND daterange(other.starts_on, COALESCE(other.ends_on, 'infinity'::date), '[]')
              && daterange(NEW.starts_on, COALESCE(NEW.ends_on, 'infinity'::date), '[]')
          AND int8range(other.min_minor, COALESCE(other.max_minor + 1, 9223372036854775807), '[)')
              && int8range(NEW.min_minor, COALESCE(NEW.max_minor + 1, 9223372036854775807), '[)')
    ) THEN
        RAISE EXCEPTION 'two commission rules are equally specific'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_item_placement() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    seller text;
BEGIN
    IF NEW.vendor_id IS NOT NULL AND (TG_OP = 'INSERT' OR OLD.vendor_id IS DISTINCT FROM NEW.vendor_id) THEN
        SELECT vendor.name INTO seller
        FROM public.vendors AS vendor
        WHERE vendor.id = NEW.vendor_id
          AND NOT vendor.active;
        IF FOUND THEN
            RAISE EXCEPTION '% has left the store. Choose another vendor.', seller
                USING ERRCODE = '23514';
        END IF;
    END IF;
    IF NEW.placement = 'booth' AND NEW.expires_on IS NOT NULL THEN
        RAISE EXCEPTION 'a booth piece does not expire'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.placement = 'store' AND NOT (SELECT store_stock_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'store stock is off'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.placement = 'consigned' AND NOT (SELECT consignment_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'consignment is off'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.placement = 'booth' AND NOT (SELECT booth_rentals_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'booth rentals are off'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.placement = 'booth' AND (TG_OP = 'INSERT' OR OLD.placement IS DISTINCT FROM 'booth') THEN
        today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
        IF NOT EXISTS (
            SELECT 1
            FROM public.booth_assignments AS assignment
            WHERE assignment.vendor_id = NEW.vendor_id
              AND assignment.cancelled_on IS NULL
              AND assignment.starts_on <= today
              AND (assignment.ends_on IS NULL OR assignment.ends_on >= today)
        ) THEN
            RAISE EXCEPTION 'a booth piece needs an open assignment'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    IF TG_OP = 'UPDATE' AND OLD.cost_minor IS DISTINCT FROM NEW.cost_minor AND EXISTS (
        SELECT 1 FROM public.sale_lines WHERE item_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'a sold piece keeps its cost'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_markdown_step() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.markdown_steps AS earlier
        WHERE earlier.id IS DISTINCT FROM NEW.id
          AND (
              (earlier.days_on_floor < NEW.days_on_floor AND earlier.percent >= NEW.percent)
              OR (earlier.days_on_floor > NEW.days_on_floor AND earlier.percent <= NEW.percent)
          )
    ) THEN
        RAISE EXCEPTION 'markdown percents increase with days on the floor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_period_export() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.status IS DISTINCT FROM 'closed' OR OLD.status IS NOT DISTINCT FROM 'closed' THEN
        RETURN NEW;
    END IF;
    PERFORM public.stall_refuse_export_tie(NEW.starts_on, NEW.ends_on);

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_shop_capabilities() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.floor_days IS NOT NULL AND NEW.consignment_enabled IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'floor days need consignment'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_guard_vendor_letter_copy() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a letter copy cannot be removed'
            USING ERRCODE = '25006';
    END IF;
    IF OLD.sent_at IS NOT NULL THEN
        RAISE EXCEPTION 'a letter copy was already sent'
            USING ERRCODE = '25006';
    END IF;
    IF NEW.sent_at IS NULL
        OR NEW.letter_id IS DISTINCT FROM OLD.letter_id
        OR NEW.vendor_id IS DISTINCT FROM OLD.vendor_id
        OR NEW.email IS DISTINCT FROM OLD.email THEN
        RAISE EXCEPTION 'a letter copy cannot be rewritten'
            USING ERRCODE = '25006';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_half_up(amount bigint, bps bigint) RETURNS bigint
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT (amount * bps + 5000) / 10000;
$$;

CREATE FUNCTION public.stall_line_discount(ticket uuid, item uuid, kind text, value bigint) RETURNS bigint
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    total bigint;
    share bigint;
    running bigint := 0;
    counted integer := 0;
    index integer := 0;
    line_item uuid;
    line_price bigint;
BEGIN
    IF kind IS NULL OR value IS NULL THEN
        RETURN 0;
    END IF;
    IF kind = 'percent' THEN
        SELECT public.stall_half_up(
            line.price_minor * line.quantity
                - line.line_discount_minor
                - line.offer_discount_minor
                - line.store_discount_minor,
            value
        )
        INTO share
        FROM public.ticket_lines AS line
        WHERE line.ticket_id = ticket
          AND line.item_id = item;
        RETURN COALESCE(share, 0);
    END IF;
    IF kind IS DISTINCT FROM 'amount' THEN
        RETURN 0;
    END IF;
    SELECT COALESCE(sum(
            line.price_minor * line.quantity
                - line.line_discount_minor
                - line.offer_discount_minor
                - line.store_discount_minor
        ), 0), count(*)::integer
    INTO total, counted
    FROM public.ticket_lines AS line
    WHERE line.ticket_id = ticket;
    IF total = 0 OR counted = 0 THEN
        RETURN 0;
    END IF;
    FOR line_item, line_price IN
        SELECT line.item_id,
               line.price_minor * line.quantity
                   - line.line_discount_minor
                   - line.offer_discount_minor
                   - line.store_discount_minor
        FROM public.ticket_lines AS line
        WHERE line.ticket_id = ticket
        ORDER BY line.line_no
    LOOP
        index := index + 1;
        IF index = counted THEN
            share := value - running;
        ELSE
            share := (line_price * value + total / 2) / total;
            running := running + share;
        END IF;
        IF line_item = item THEN
            RETURN share;
        END IF;
    END LOOP;
    RETURN 0;
END;
$$;

CREATE FUNCTION public.stall_override_attempts(who text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $_$
BEGIN
    IF who IS NULL OR who !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN 0;
    END IF;
    RETURN (
        SELECT count(*)::integer
        FROM public.override_sign_in_failures
        WHERE username = who
          AND failed_at > clock_timestamp() - interval '15 minutes'
    );
END;
$_$;

CREATE FUNCTION public.stall_override_clear(who text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $_$
BEGIN
    IF who IS NULL OR who !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN;
    END IF;
    DELETE FROM public.override_sign_in_failures WHERE username = who;
END;
$_$;

CREATE FUNCTION public.stall_override_record(who text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $_$
BEGIN
    IF who IS NULL OR who !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN;
    END IF;
    DELETE FROM public.override_sign_in_failures
    WHERE failed_at <= clock_timestamp() - interval '15 minutes';
    INSERT INTO public.override_sign_in_failures (username) VALUES (who);
END;
$_$;

CREATE FUNCTION public.stall_pack_checksum(run uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT md5(
        COALESCE((
            SELECT string_agg(
                vendor_id::text || ':' || brought_forward_minor::text || ':' || discount_minor::text || ':' ||
                return_minor::text || ':' || void_minor::text || ':' || draw_minor::text || ':' ||
                check_paid_minor::text || ':' || settlement_applied_minor::text || ':' ||
                rent_brought_forward_minor::text || ':' || rent_charged_minor::text || ':' ||
                rent_minor::text || ':' || rent_paid_since_minor::text || ':' || adjustment_minor::text || ':' ||
                carried_payable_minor::text || ':' || carried_rent_minor::text || ':' || net_minor::text,
                E'\n' ORDER BY vendor_id
            )
            FROM public.payout_pack
            WHERE run_id = run
        ), '')
        || COALESCE((
            SELECT string_agg(
                vendor_id::text || '#' || line_no::text || ':' || item_id::text || ':' || quantity::text || ':' ||
                price_minor::text || ':' || commission_minor::text || ':' || tax_minor::text || ':' || discount_minor::text,
                E'\n' ORDER BY vendor_id, journal_id, line_no
            )
            FROM public.payout_pack_sales
            WHERE run_id = run
        ), '')
    );
$$;

CREATE FUNCTION public.stall_pack_checksum_frozen(run uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT md5(
        COALESCE((
            SELECT string_agg(
                vendor_id::text || ':' || brought_forward_minor::text || ':' || discount_minor::text || ':' ||
                return_minor::text || ':' || void_minor::text || ':' || draw_minor::text || ':' ||
                check_paid_minor::text || ':' || settlement_applied_minor::text || ':' ||
                rent_brought_forward_minor::text || ':' || rent_charged_minor::text || ':' ||
                rent_minor::text || ':' || rent_paid_since_minor::text || ':' || adjustment_minor::text || ':' ||
                carried_payable_minor::text || ':' || carried_rent_minor::text || ':' || net_minor::text,
                E'\n' ORDER BY vendor_id
            )
            FROM public.payout_run_lines
            WHERE run_id = run
        ), '')
        || COALESCE((
            SELECT string_agg(
                vendor_id::text || '#' || line_no::text || ':' || item_id::text || ':' || quantity::text || ':' ||
                price_minor::text || ':' || commission_minor::text || ':' || tax_minor::text || ':' || discount_minor::text,
                E'\n' ORDER BY vendor_id, journal_id, line_no
            )
            FROM public.payout_run_sales
            WHERE run_id = run
        ), '')
    );
$$;

CREATE FUNCTION public.stall_pack_run_id() RETURNS uuid
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $_$
    SELECT CASE
        WHEN current_setting('stall.pack_run', true) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        THEN current_setting('stall.pack_run', true)::uuid
        ELSE NULL
    END
$_$;

CREATE FUNCTION public.stall_pack_runs() RETURNS TABLE(id uuid, sales_from date, sales_to date, rent_month date, posting_date date)
    LANGUAGE sql
    AS $_$
    SELECT run.id, run.sales_from, run.sales_to, run.rent_month, run.posting_date
    FROM public.payout_runs AS run
    WHERE public.stall_pack_run_id() IS NULL
       OR run.id = public.stall_pack_run_id()
    UNION ALL
    SELECT
        '00000000-0000-0000-0000-000000000000'::uuid,
        CASE
            WHEN current_setting('stall.pack_from', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            THEN current_setting('stall.pack_from', true)::date
        END,
        CASE
            WHEN current_setting('stall.pack_to', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            THEN current_setting('stall.pack_to', true)::date
        END,
        CASE
            WHEN current_setting('stall.pack_rent', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            THEN current_setting('stall.pack_rent', true)::date
        END,
        CASE
            WHEN current_setting('stall.pack_posting', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            THEN current_setting('stall.pack_posting', true)::date
        END
    WHERE current_setting('stall.pack_from', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      AND current_setting('stall.pack_to', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      AND current_setting('stall.pack_posting', true) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      AND public.stall_pack_run_id() IS NULL;
$_$;

CREATE FUNCTION public.stall_pack_vendor_id() RETURNS uuid
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $_$
    SELECT CASE
        WHEN current_setting('stall.pack_vendor', true) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        THEN current_setting('stall.pack_vendor', true)::uuid
        ELSE NULL
    END
$_$;

CREATE FUNCTION public.stall_rent_charge_suffix(period_start date) RETURNS text
    LANGUAGE sql STABLE
    AS $$
    SELECT CASE
        WHEN public.stall_rent_cycle_day() = 1 THEN to_char(period_start, 'YYYY-MM')
        ELSE to_char(period_start, 'YYYY-MM-DD')
    END
$$;

CREATE FUNCTION public.stall_rent_period_end(period_start date) RETURNS date
    LANGUAGE sql STABLE
    AS $$
    SELECT (period_start + interval '1 month' - interval '1 day')::date
$$;

CREATE FUNCTION public.stall_rent_period_start(on_date date) RETURNS date
    LANGUAGE plpgsql STABLE
    AS $$
DECLARE
    cycle_day integer;
    month_start date;
    anchor date;
BEGIN
    cycle_day := public.stall_rent_cycle_day();
    IF cycle_day = 1 THEN
        RETURN date_trunc('month', on_date)::date;
    END IF;
    month_start := date_trunc('month', on_date)::date;
    anchor := month_start + (cycle_day - 1);
    IF on_date >= anchor THEN
        RETURN anchor;
    END IF;
    RETURN ((month_start - interval '1 month')::date + (cycle_day - 1));
END;
$$;

CREATE TABLE public.assignment_rent (
    assignment_id uuid NOT NULL,
    amount_minor bigint NOT NULL,
    CONSTRAINT assignment_rent_amount_chk CHECK ((amount_minor > 0))
);

CREATE TABLE public.booth_assignments (
    id uuid DEFAULT uuidv7() NOT NULL,
    booth_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    starts_on date NOT NULL,
    ends_on date,
    cancelled_on date,
    assignment_range daterange GENERATED ALWAYS AS (CASE WHEN cancelled_on IS NULL THEN daterange(starts_on, COALESCE(ends_on, 'infinity'::date), '[]'::text) ELSE 'empty'::daterange END) STORED,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT booth_assignments_dates_chk CHECK (((ends_on IS NULL) OR (starts_on <= ends_on)))
);

CREATE TABLE public.booths (
    id uuid DEFAULT uuidv7() NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    width_ft integer,
    depth_ft integer,
    x_ft integer,
    z_ft integer,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    floor_id uuid,
    CONSTRAINT booths_code_chk CHECK (((code = btrim(code)) AND (code <> ''::text))),
    CONSTRAINT booths_floor_chk CHECK (((floor_id IS NULL) = (x_ft IS NULL))),
    CONSTRAINT booths_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text))),
    CONSTRAINT booths_place_chk CHECK ((((x_ft IS NULL) = (z_ft IS NULL)) AND ((x_ft IS NULL) OR ((x_ft >= 0) AND (z_ft >= 0))))),
    CONSTRAINT booths_size_chk CHECK ((((width_ft IS NULL) = (depth_ft IS NULL)) AND ((width_ft IS NULL) OR ((width_ft > 0) AND (depth_ft > 0)))))
);

CREATE TABLE public.chart_roles (
    role text NOT NULL,
    account_id uuid NOT NULL,
    CONSTRAINT chart_roles_role_chk CHECK (((role = btrim(role)) AND (role <> ''::text)))
);

CREATE TABLE public.items (
    id uuid DEFAULT uuidv7() NOT NULL,
    code text NOT NULL,
    vendor_id uuid,
    brand_id uuid,
    description text NOT NULL,
    price_minor bigint NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    barcode text NOT NULL,
    commission_bps integer,
    intake_on date NOT NULL,
    expires_on date,
    quantity integer DEFAULT 1 NOT NULL,
    color_id uuid,
    category_id uuid,
    size_id uuid,
    condition_id uuid,
    department_id uuid,
    has_photo boolean DEFAULT false NOT NULL,
    placement text DEFAULT 'consigned'::text NOT NULL,
    cost_minor bigint,
    held boolean DEFAULT false NOT NULL,
    sticker_printed_at timestamp with time zone,
    CONSTRAINT items_barcode_chk CHECK (((barcode = btrim(barcode)) AND (barcode <> ''::text) AND (char_length(barcode) <= 100))),
    CONSTRAINT items_code_chk CHECK (((code = btrim(code)) AND (code <> ''::text) AND (char_length(code) <= 40))),
    CONSTRAINT items_commission_chk CHECK (((commission_bps IS NULL) OR ((commission_bps >= 0) AND (commission_bps <= 10000)))),
    CONSTRAINT items_cost_chk CHECK (((cost_minor IS NULL) OR (cost_minor >= 0))),
    CONSTRAINT items_dates_chk CHECK (((expires_on IS NULL) OR (intake_on <= expires_on))),
    CONSTRAINT items_description_chk CHECK (((description = btrim(description, E' \t\n\r\x0B'::text)) AND (description <> ''::text) AND (char_length(description) <= 200))),
    CONSTRAINT items_placement_chk CHECK ((placement = ANY (ARRAY['booth'::text, 'consigned'::text, 'store'::text]))),
    CONSTRAINT items_price_chk CHECK ((price_minor > 0)),
    CONSTRAINT items_quantity_chk CHECK ((quantity >= 0)),
    CONSTRAINT items_store_owner_chk CHECK ((((placement = 'store'::text) AND (vendor_id IS NULL) AND (commission_bps IS NULL) AND (expires_on IS NULL)) OR ((placement = ANY (ARRAY['booth'::text, 'consigned'::text])) AND (vendor_id IS NOT NULL) AND (cost_minor IS NULL))))
);

CREATE TABLE public.journal_lines (
    id uuid DEFAULT uuidv7() NOT NULL,
    journal_id uuid NOT NULL,
    book_id uuid NOT NULL,
    line_no integer NOT NULL,
    account_id uuid NOT NULL,
    debit_minor bigint NOT NULL,
    credit_minor bigint NOT NULL,
    subledger_type text,
    subledger_ref text,
    memo text DEFAULT ''::text NOT NULL,
    CONSTRAINT journal_lines_amounts_chk CHECK (((debit_minor >= 0) AND (credit_minor >= 0))),
    CONSTRAINT journal_lines_no_chk CHECK ((line_no > 0)),
    CONSTRAINT journal_lines_one_side_chk CHECK ((((debit_minor > 0) AND (credit_minor = 0)) OR ((credit_minor > 0) AND (debit_minor = 0)))),
    CONSTRAINT journal_lines_subledger_chk CHECK ((((subledger_type IS NULL) AND (subledger_ref IS NULL)) OR ((subledger_type IS NOT NULL) AND (subledger_type = btrim(subledger_type)) AND (subledger_type <> ''::text) AND (subledger_ref IS NOT NULL) AND (subledger_ref = btrim(subledger_ref)) AND (subledger_ref <> ''::text))))
);

CREATE TABLE public.journals (
    id uuid DEFAULT uuidv7() NOT NULL,
    book_id uuid NOT NULL,
    journal_no bigint NOT NULL,
    posting_key text NOT NULL,
    posting_date date NOT NULL,
    occurred_at timestamp with time zone NOT NULL,
    posted_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    posting_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    period_id uuid NOT NULL,
    currency character(3) NOT NULL,
    source_type text NOT NULL,
    source_reference text NOT NULL,
    description text NOT NULL,
    is_reversal boolean DEFAULT false NOT NULL,
    reverses_journal_id uuid,
    debit_total_minor bigint NOT NULL,
    credit_total_minor bigint NOT NULL,
    CONSTRAINT journals_currency_chk CHECK ((((currency)::text = upper((currency)::text)) AND (currency ~ '^[A-Z]{3}$'::text))),
    CONSTRAINT journals_description_chk CHECK (((description = btrim(description)) AND (description <> ''::text))),
    CONSTRAINT journals_key_chk CHECK (((posting_key = btrim(posting_key)) AND (posting_key <> ''::text))),
    CONSTRAINT journals_reversal_chk CHECK (((is_reversal AND (reverses_journal_id IS NOT NULL) AND (reverses_journal_id <> id)) OR ((NOT is_reversal) AND (reverses_journal_id IS NULL)))),
    CONSTRAINT journals_source_chk CHECK (((source_type = btrim(source_type)) AND (source_type <> ''::text) AND (source_reference = btrim(source_reference)) AND (source_reference <> ''::text))),
    CONSTRAINT journals_totals_chk CHECK (((debit_total_minor > 0) AND (credit_total_minor > 0) AND (debit_total_minor = credit_total_minor)))
);

CREATE TABLE public.mall (
    id boolean DEFAULT true NOT NULL,
    time_zone text NOT NULL,
    booth_width_ft integer NOT NULL,
    booth_depth_ft integer NOT NULL,
    floor_width_ft integer NOT NULL,
    floor_depth_ft integer NOT NULL,
    commission_bps integer DEFAULT 0 NOT NULL,
    floor_days integer,
    tax_bps integer DEFAULT 0 NOT NULL,
    operating_mode text DEFAULT 'both'::text NOT NULL,
    payout_cadence text DEFAULT 'monthly'::text NOT NULL,
    rent_prepaid_from_prior_sales boolean DEFAULT false NOT NULL,
    use_color boolean DEFAULT true NOT NULL,
    use_category boolean DEFAULT true NOT NULL,
    use_size boolean DEFAULT true NOT NULL,
    use_condition boolean DEFAULT true NOT NULL,
    use_department boolean DEFAULT true NOT NULL,
    label_stock text DEFAULT 'avery_8160'::text NOT NULL,
    use_brand boolean DEFAULT true NOT NULL,
    booth_rentals_enabled boolean DEFAULT true NOT NULL,
    rent_cycle_day smallint DEFAULT 1 NOT NULL,
    street text,
    street2 text,
    city text,
    state text,
    postal text,
    phone text,
    email text,
    late_fees_enabled boolean DEFAULT false NOT NULL,
    late_fee_grace_days smallint DEFAULT 0 NOT NULL,
    late_fee_first_minor bigint DEFAULT 0 NOT NULL,
    late_fee_next_minor bigint DEFAULT 0 NOT NULL,
    receipt_footer text DEFAULT 'Thank you'::text NOT NULL,
    consignment_enabled boolean DEFAULT true NOT NULL,
    store_stock_enabled boolean DEFAULT false NOT NULL,
    receipt_mail_via text DEFAULT 'server'::text NOT NULL,
    gmail_address text,
    gmail_app_password text,
    late_fee_effective_on date,
    cash_round_minor integer DEFAULT 0 NOT NULL,
    booth_deposits_enabled boolean DEFAULT false NOT NULL,
    CONSTRAINT mall_booth_size_chk CHECK (((booth_width_ft > 0) AND (booth_depth_ft > 0))),
    CONSTRAINT mall_cash_round_minor_chk CHECK ((cash_round_minor = ANY (ARRAY[0, 1, 5, 10, 25]))),
    CONSTRAINT mall_city_chk CHECK (((city IS NULL) OR ((city = btrim(city)) AND (city <> ''::text) AND (char_length(city) <= 80)))),
    CONSTRAINT mall_commission_chk CHECK (((commission_bps >= 0) AND (commission_bps <= 10000))),
    CONSTRAINT mall_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))),
    CONSTRAINT mall_floor_chk CHECK (((floor_width_ft > 0) AND (floor_depth_ft > 0))),
    CONSTRAINT mall_floor_days_chk CHECK (((floor_days IS NULL) OR ((floor_days >= 1) AND (floor_days <= 365)))),
    CONSTRAINT mall_label_stock_chk CHECK ((label_stock = ANY (ARRAY['avery_8160'::text, 'avery_94073'::text, 'bcw_consignment'::text, 'bcw_consignment_2up'::text, 'bcw_jewelry'::text]))),
    CONSTRAINT mall_late_fee_amounts_chk CHECK (((NOT late_fees_enabled) OR ((late_fee_first_minor > 0) AND (late_fee_next_minor > 0)))),
    CONSTRAINT mall_late_fee_first_chk CHECK ((late_fee_first_minor >= 0)),
    CONSTRAINT mall_late_fee_grace_chk CHECK (((late_fee_grace_days >= 0) AND (late_fee_grace_days <= 28))),
    CONSTRAINT mall_late_fee_next_chk CHECK ((late_fee_next_minor >= 0)),
    CONSTRAINT mall_one_row CHECK (id),
    CONSTRAINT mall_one_way_to_sell_chk CHECK ((booth_rentals_enabled OR consignment_enabled OR store_stock_enabled)),
    CONSTRAINT mall_operating_mode_chk CHECK ((operating_mode = ANY (ARRAY['consignor'::text, 'booth_mall'::text, 'both'::text]))),
    CONSTRAINT mall_payout_cadence_chk CHECK ((payout_cadence = ANY (ARRAY['weekly'::text, 'biweekly'::text, 'monthly'::text, 'ad_hoc'::text]))),
    CONSTRAINT mall_phone_chk CHECK (((phone IS NULL) OR ((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40)))),
    CONSTRAINT mall_postal_chk CHECK (((postal IS NULL) OR ((postal = btrim(postal)) AND (postal <> ''::text) AND (char_length(postal) <= 20)))),
    CONSTRAINT mall_receipt_footer_chk CHECK (((receipt_footer = btrim(receipt_footer, E' \t\n\r')) AND (char_length(receipt_footer) <= 400))),
    CONSTRAINT mall_receipt_mail_chk CHECK (((receipt_mail_via = ANY (ARRAY['server'::text, 'gmail'::text])) AND ((gmail_address IS NULL) OR ((gmail_address = btrim(gmail_address)) AND (char_length(gmail_address) <= 200) AND (gmail_address ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text))) AND ((gmail_app_password IS NULL) OR ((gmail_app_password = btrim(gmail_app_password)) AND (char_length(gmail_app_password) >= 20) AND (char_length(gmail_app_password) <= 200) AND (gmail_app_password ~ '^v1:[A-Za-z0-9+/]+=*$'::text))) AND ((receipt_mail_via = 'server'::text) OR ((gmail_address IS NOT NULL) AND (gmail_app_password IS NOT NULL))))),
    CONSTRAINT mall_rent_cycle_day_chk CHECK (((rent_cycle_day >= 1) AND (rent_cycle_day <= 28))),
    CONSTRAINT mall_state_chk CHECK (((state IS NULL) OR ((state = btrim(state)) AND (state <> ''::text) AND (char_length(state) <= 40)))),
    CONSTRAINT mall_street2_chk CHECK (((street2 IS NULL) OR ((street2 = btrim(street2)) AND (street2 <> ''::text) AND (char_length(street2) <= 200)))),
    CONSTRAINT mall_street_chk CHECK (((street IS NULL) OR ((street = btrim(street)) AND (street <> ''::text) AND (char_length(street) <= 200)))),
    CONSTRAINT mall_tax_millis_chk CHECK (((tax_bps >= 0) AND (tax_bps <= 100000))),
    CONSTRAINT mall_zone_chk CHECK (((time_zone = btrim(time_zone)) AND (time_zone <> ''::text)))
);

CREATE TABLE public.vendors (
    id uuid DEFAULT uuidv7() NOT NULL,
    code text NOT NULL,
    first_name text NOT NULL,
    last_name text NOT NULL,
    active boolean DEFAULT true NOT NULL,
    phone text,
    email text,
    address text,
    commission_bps integer,
    agreement_starts_on date,
    agreement_ends_on date,
    tax_id text,
    tax_exempt boolean DEFAULT false NOT NULL,
    tax_exempt_number text,
    notes text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    payout_mode text DEFAULT 'pay'::text NOT NULL,
    business_name text,
    name text GENERATED ALWAYS AS (
CASE
    WHEN (business_name IS NOT NULL) THEN business_name
    WHEN (first_name = last_name) THEN first_name
    ELSE btrim(((first_name || ' '::text) || last_name))
END) STORED,
    discount_by text DEFAULT 'staff'::text NOT NULL,
    keep_days integer,
    expiry_action text DEFAULT 'return'::text NOT NULL,
    email_bounced boolean DEFAULT false NOT NULL,
    CONSTRAINT vendors_address_chk CHECK (((address IS NULL) OR ((address = btrim(address)) AND (address <> ''::text) AND (char_length(address) <= 400)))),
    CONSTRAINT vendors_agreement_chk CHECK (((agreement_ends_on IS NULL) OR (agreement_starts_on IS NULL) OR (agreement_starts_on <= agreement_ends_on))),
    CONSTRAINT vendors_business_name_chk CHECK (((business_name IS NULL) OR ((business_name = btrim(business_name)) AND (business_name <> ''::text) AND (char_length(business_name) <= 120)))),
    CONSTRAINT vendors_code_chk CHECK (((code = btrim(code)) AND (code <> ''::text))),
    CONSTRAINT vendors_commission_chk CHECK (((commission_bps >= 0) AND (commission_bps <= 10000))),
    CONSTRAINT vendors_discount_by_chk CHECK ((discount_by = ANY (ARRAY['staff'::text, 'owner'::text]))),
    CONSTRAINT vendors_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200)))),
    CONSTRAINT vendors_expiry_action_chk CHECK ((expiry_action = ANY (ARRAY['return'::text, 'donate'::text, 'buy'::text]))),
    CONSTRAINT vendors_first_name_chk CHECK (((first_name = btrim(first_name)) AND (first_name <> ''::text))),
    CONSTRAINT vendors_keep_days_chk CHECK (((keep_days IS NULL) OR ((keep_days >= 1) AND (keep_days <= 3650)))),
    CONSTRAINT vendors_last_name_chk CHECK (((last_name = btrim(last_name)) AND (last_name <> ''::text))),
    CONSTRAINT vendors_notes_chk CHECK (((notes IS NULL) OR ((notes = btrim(notes)) AND (notes <> ''::text) AND (char_length(notes) <= 2000)))),
    CONSTRAINT vendors_payout_mode_chk CHECK ((payout_mode = ANY (ARRAY['pay'::text, 'credit_only'::text, 'hold'::text]))),
    CONSTRAINT vendors_phone_chk CHECK (((phone IS NULL) OR ((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40)))),
    CONSTRAINT vendors_tax_exempt_number_chk CHECK (((tax_exempt_number IS NULL) OR ((tax_exempt_number = btrim(tax_exempt_number)) AND (tax_exempt_number <> ''::text) AND (char_length(tax_exempt_number) <= 100)))),
    CONSTRAINT vendors_tax_exempt_requires_number_chk CHECK (((tax_exempt = false) OR (tax_exempt_number IS NOT NULL))),
    CONSTRAINT vendors_tax_id_chk CHECK (((tax_id IS NULL) OR ((tax_id = btrim(tax_id)) AND (tax_id <> ''::text) AND (char_length(tax_id) <= 40))))
);

-- >>> vendor balances, phase 1
-- Rent and booth deposits are kept by booth assignment (one vendor, one booth,
-- one date range), so every charge, payment, fee, extra and deposit names
-- exactly who it belongs to. The database answers what a vendor owes or is
-- owed, decides every rent amount, and refuses Inactive while anything is
-- open. A shared per-vendor lock (namespace 87401) is taken by every posting
-- on a vendor or assignment line; Make inactive takes it exclusively.

CREATE FUNCTION public.stall_money_text(amount_minor bigint) RETURNS text
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT CASE WHEN amount_minor < 0 THEN '-' ELSE '' END
        || '$' || to_char(abs(amount_minor) / 100, 'FM999,999,999,990')
        || '.' || lpad((abs(amount_minor) % 100)::text, 2, '0')
$$;

-- One period's rent at a rate for a stay starting on start_on: the full rate
-- from the period's first day, otherwise the days from the start through the
-- period's end, rounded down toward zero in the vendor's favor.
CREATE FUNCTION public.stall_rent_prorated(rate_minor bigint, period_start date, start_on date) RETURNS bigint
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    period_end date := public.stall_rent_period_end(period_start);
BEGIN
    IF start_on > period_start THEN
        RETURN (((period_end - start_on) + 1) * rate_minor) / ((period_end - period_start) + 1);
    END IF;
    RETURN rate_minor;
END;
$$;

-- The rent for one assignment in one rent period, from the stored rate.
-- A period the assignment starts in after its first day is prorated from the
-- start date, rounded down toward zero in the vendor's favor. A period it
-- ends in is charged in full.
CREATE FUNCTION public.stall_rent_quote(target_assignment uuid, period_start date) RETURNS bigint
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stay record;
    period_end date;
    rate_minor bigint;
BEGIN
    IF target_assignment IS NULL OR period_start IS NULL THEN
        RAISE EXCEPTION 'a rent quote names an assignment and a rent period'
            USING ERRCODE = '22023';
    END IF;
    IF public.stall_rent_period_start(period_start) <> period_start THEN
        RAISE EXCEPTION 'a rent period starts on the rent cycle day'
            USING ERRCODE = '22023';
    END IF;
    SELECT assignment.id, assignment.starts_on, assignment.ends_on, assignment.cancelled_on
    INTO stay
    FROM public.booth_assignments AS assignment
    WHERE assignment.id = target_assignment;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'a rent charge requires an assignment'
            USING ERRCODE = '23514';
    END IF;
    period_end := public.stall_rent_period_end(period_start);
    IF stay.cancelled_on IS NOT NULL THEN
        RAISE EXCEPTION 'a cancelled reservation is not charged'
            USING ERRCODE = '23514';
    END IF;
    IF stay.starts_on > period_end OR (stay.ends_on IS NOT NULL AND stay.ends_on < period_start) THEN
        RAISE EXCEPTION 'a rent charge is for a period the assignment covers'
            USING ERRCODE = '23514';
    END IF;
    SELECT rate.amount_minor
    INTO rate_minor
    FROM public.assignment_rent_rates AS rate
    WHERE rate.assignment_id = stay.id
      AND rate.starts_on <= GREATEST(period_start, stay.starts_on)
    ORDER BY rate.starts_on DESC
    LIMIT 1;
    IF rate_minor IS NULL THEN
        RAISE EXCEPTION 'a rent charge requires the booth rate from the assignment'
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_rent_prorated(rate_minor, period_start, stay.starts_on);
END;
$$;

-- The rent period a rent charge or late fee key names, from its suffix.
CREATE FUNCTION public.stall_rent_period_of(suffix text) RETURNS date
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    named date;
BEGIN
    IF suffix ~ '^\d{4}-(0[1-9]|1[0-2])$' THEN
        named := to_date(suffix || '-01', 'YYYY-MM-DD');
    ELSIF suffix ~ '^\d{4}-(0[1-9]|1[0-2])-\d{2}$' THEN
        named := to_date(suffix, 'YYYY-MM-DD');
    ELSE
        RETURN NULL;
    END IF;
    IF public.stall_rent_charge_suffix(named) <> suffix
       OR public.stall_rent_period_start(named) <> named THEN
        RETURN NULL;
    END IF;
    RETURN named;
END;
$$;

-- Whether a stay has a rent rate for a period. A stay with no rate is not billed.
CREATE FUNCTION public.stall_assignment_rated(target_assignment uuid, period_start date) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.assignment_rent_rates AS rate
        JOIN public.booth_assignments AS assignment ON assignment.id = rate.assignment_id
        WHERE rate.assignment_id = target_assignment
          AND rate.starts_on <= GREATEST(period_start, assignment.starts_on)
    )
$$;

-- One answer for each balance. Every screen, trigger, report and payout reads these.
CREATE FUNCTION public.stall_vendor_open_rent(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE line.subledger_type = 'assignment'
      AND line.subledger_ref IN (
          SELECT assignment.id::text FROM public.booth_assignments AS assignment WHERE assignment.vendor_id = target
      )
$$;

CREATE FUNCTION public.stall_vendor_open_clawback(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_receivable'
    WHERE line.subledger_type = 'vendor'
      AND line.subledger_ref = target::text
$$;

CREATE FUNCTION public.stall_vendor_open_payable(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
    WHERE line.subledger_type = 'vendor'
      AND line.subledger_ref = target::text
$$;

CREATE FUNCTION public.stall_vendor_deposit_held(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_deposit_held'
    WHERE line.subledger_type = 'assignment'
      AND line.subledger_ref IN (
          SELECT assignment.id::text FROM public.booth_assignments AS assignment WHERE assignment.vendor_id = target
      )
$$;

CREATE FUNCTION public.stall_vendor_balances(target uuid)
RETURNS TABLE(rent_minor bigint, clawback_minor bigint, payable_minor bigint, deposit_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT public.stall_vendor_open_rent(target),
           public.stall_vendor_open_clawback(target),
           public.stall_vendor_open_payable(target),
           public.stall_vendor_deposit_held(target)
$$;

-- Open rent per assignment, for the rent roll, payments and statements.
CREATE FUNCTION public.stall_assignment_open_rent(target_assignment uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE line.subledger_type = 'assignment'
      AND line.subledger_ref = target_assignment::text
$$;

-- A vendor is Active-eligible for removal only with nothing open: no balance
-- in either direction and no current or scheduled booth.
CREATE FUNCTION public.stall_vendor_open_reasons(target uuid)
RETURNS TABLE(reason text, sentence text)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    open record;
    today date;
    units bigint;
BEGIN
    SELECT * INTO open FROM public.stall_vendor_balances(target);
    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date INTO today FROM public.mall;
    IF open.rent_minor > 0 THEN
        reason := 'rent';
        sentence := 'They owe ' || public.stall_money_text(open.rent_minor) || ' in rent.';
        RETURN NEXT;
    END IF;
    IF open.clawback_minor > 0 THEN
        reason := 'clawback';
        sentence := 'They owe ' || public.stall_money_text(open.clawback_minor) || ' from returns.';
        RETURN NEXT;
    END IF;
    IF open.payable_minor > 0 THEN
        reason := 'payable';
        sentence := 'The store owes them ' || public.stall_money_text(open.payable_minor) || '.';
        RETURN NEXT;
    ELSIF open.payable_minor < 0 THEN
        reason := 'payable';
        sentence := 'They owe ' || public.stall_money_text(-open.payable_minor) || ' on their payout balance.';
        RETURN NEXT;
    END IF;
    IF public.stall_vendor_rent_paid_ahead(target) > 0 THEN
        reason := 'paid_ahead';
        sentence := 'They have paid ' || public.stall_money_text(public.stall_vendor_rent_paid_ahead(target)) || ' ahead for a booth.';
        RETURN NEXT;
    END IF;
    IF open.deposit_minor > 0 THEN
        reason := 'deposit';
        sentence := 'The store still holds a ' || public.stall_money_text(open.deposit_minor) || ' booth deposit for them.';
        RETURN NEXT;
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.booth_assignments AS assignment
        WHERE assignment.vendor_id = target
          AND assignment.cancelled_on IS NULL
          AND (assignment.ends_on IS NULL OR assignment.ends_on >= today)
    ) THEN
        reason := 'booth';
        sentence := 'They still have a booth. End it first.';
        RETURN NEXT;
    END IF;
    SELECT COALESCE(sum(item.quantity), 0) INTO units
    FROM public.items AS item
    WHERE item.vendor_id = target;
    IF units > 0 THEN
        reason := 'items';
        sentence := 'They still have ' || units || CASE WHEN units = 1 THEN ' item' ELSE ' items' END || ' in the store. Close them out first.';
        RETURN NEXT;
    END IF;
    SELECT COALESCE(sum(line.quantity), 0) INTO units
    FROM public.ticket_lines AS line
    JOIN public.tickets AS ticket ON ticket.id = line.ticket_id
    JOIN public.items AS item ON item.id = line.item_id
    WHERE item.vendor_id = target
      AND ticket.status IN ('open', 'parked', 'layaway');
    IF units > 0 THEN
        reason := 'tickets';
        sentence := units || CASE WHEN units = 1 THEN ' of their items is' ELSE ' of their items are' END || ' on an open, parked or layaway sale.';
        RETURN NEXT;
    END IF;
END;
$$;

-- Every line on a vendor or a booth assignment takes the vendor's shared lock,
-- so Make inactive (exclusive) waits for postings in flight and a posting that
-- starts during it waits for it to finish. Shared locks never block each other.

-- Posting functions. Each takes only what a person chose (an assignment, a
-- period, a tender, an amount typed for an extra) and computes every other
-- amount from database facts. The assert triggers stay as a second defense.

-- Writes one balanced journal on the mall book. Lines are
-- [{role, debit, credit, subledger_type, subledger_ref}].
CREATE FUNCTION public.stall_post_lines(
    key text, on_date date, source text, reference text, said text, lines jsonb
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    book uuid;
    book_currency character(3);
    period uuid;
    posted uuid := uuidv7();
    total_debit bigint;
    total_credit bigint;
    entry jsonb;
    numbered integer := 0;
    account uuid;
BEGIN
    SELECT ledger.id, ledger.currency INTO book, book_currency
    FROM public.ledger_books AS ledger
    WHERE ledger.is_default;
    IF book IS NULL THEN
        RAISE EXCEPTION 'the mall book is missing'
            USING ERRCODE = '23514';
    END IF;
    SELECT accounting.id INTO period
    FROM public.accounting_periods AS accounting
    WHERE accounting.book_id = book
      AND accounting.status = 'open'
      AND accounting.period_range @> on_date;
    IF period IS NULL THEN
        RAISE EXCEPTION 'journal posting date must fall inside its period'
            USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(sum((listed->>'debit')::bigint), 0), COALESCE(sum((listed->>'credit')::bigint), 0)
    INTO total_debit, total_credit
    FROM jsonb_array_elements(lines) AS listed;

    -- The journal and its lines are checked together, at commit or at the
    -- caller's SET CONSTRAINTS ALL IMMEDIATE, after the caller links a drawer.
    SET CONSTRAINTS ALL DEFERRED;

    INSERT INTO public.journals (
        id, book_id, posting_key, posting_date, occurred_at, period_id,
        currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
    ) VALUES (
        posted, book, key, on_date, clock_timestamp(), period,
        book_currency, source, reference, said, total_debit, total_credit
    );
    FOR entry IN SELECT listed FROM jsonb_array_elements(lines) AS listed
    LOOP
        numbered := numbered + 1;
        SELECT role.account_id INTO account
        FROM public.chart_roles AS role
        WHERE role.role = entry->>'role';
        IF account IS NULL THEN
            RAISE EXCEPTION 'the chart has no % account', entry->>'role'
                USING ERRCODE = '23514';
        END IF;
        INSERT INTO public.journal_lines (
            journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
        ) VALUES (
            posted, book, numbered, account, (entry->>'debit')::bigint, (entry->>'credit')::bigint,
            entry->>'subledger_type', entry->>'subledger_ref'
        );
    END LOOP;
    RETURN posted;
END;
$$;

CREATE FUNCTION public.stall_line(role text, debit bigint, credit bigint, kind text DEFAULT NULL, ref text DEFAULT NULL) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT jsonb_build_object('role', role, 'debit', debit, 'credit', credit, 'subledger_type', kind, 'subledger_ref', ref)
$$;

-- The live journal that holds a posting key, if any.
CREATE FUNCTION public.stall_live_journal(key text) RETURNS uuid
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT posted.id
    FROM public.journals AS posted
    WHERE posted.posting_key = key
      AND NOT posted.is_reversal
      AND NOT EXISTS (SELECT 1 FROM public.journals AS reversal WHERE reversal.reverses_journal_id = posted.id)
    ORDER BY posted.posted_at DESC
    LIMIT 1
$$;

-- Charges one rent period on one assignment. Posting it twice returns the first.
CREATE FUNCTION public.stall_post_rent_charge(target_assignment uuid, period_start date, on_date date) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    suffix text;
    existing uuid;
    amount bigint;
BEGIN
    IF on_date IS NULL THEN
        RAISE EXCEPTION 'Enter the date of the rent charge.'
            USING ERRCODE = '22023';
    END IF;
    amount := public.stall_rent_quote(target_assignment, period_start);
    suffix := public.stall_rent_charge_suffix(period_start);
    existing := public.stall_live_journal('rent-charge:' || target_assignment::text || ':' || suffix);
    IF existing IS NOT NULL THEN
        RETURN existing;
    END IF;
    IF amount < 1 THEN
        RAISE EXCEPTION 'there is no rent to charge for that period'
            USING ERRCODE = '23514';
    END IF;
    existing := public.stall_post_lines(
        'rent-charge:' || target_assignment::text || ':' || suffix,
        on_date,
        'rent_charge',
        target_assignment::text || ':' || suffix,
        'Rent charge',
        jsonb_build_array(
            public.stall_line('booth_rent_receivable', amount, 0, 'assignment', target_assignment::text),
            public.stall_line('rent_revenue', 0, amount)
        )
    );
    PERFORM public.stall_apply_rent_paid_ahead(target_assignment, on_date);
    RETURN existing;
END;
$$;

-- The rent period a rent receivable debit belongs to: a rent charge and a late
-- fee name it in their key; anything else falls in the period of its date.
CREATE FUNCTION public.stall_rent_move_period(source text, key text, on_date date) RETURNS date
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(
        CASE
            WHEN source = 'rent_charge' AND key LIKE 'rent-charge:%' THEN public.stall_rent_period_of(split_part(key, ':', 3))
            WHEN source = 'late_fee' AND key LIKE 'late-fee:%' THEN public.stall_rent_period_of(split_part(key, ':', 3))
        END,
        public.stall_rent_period_start(on_date)
    )
$$;

-- Every journal that moved rent receivable on one of a vendor's stays, netted
-- per journal and stay. A journal that was reversed, and its reversal, are
-- marked undone: together they move nothing, so they never pay or owe.
CREATE FUNCTION public.stall_vendor_rent_moves(target_vendor uuid)
RETURNS TABLE(
    assignment_id uuid, journal_id uuid, posting_date date, journal_no bigint,
    source_type text, posting_key text, is_reversal boolean, undone boolean,
    debit_minor bigint, credit_minor bigint
)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT stay.id,
           posted.id,
           posted.posting_date,
           posted.journal_no,
           posted.source_type,
           posted.posting_key,
           posted.is_reversal,
           posted.is_reversal OR EXISTS (
               SELECT 1 FROM public.journals AS reversal WHERE reversal.reverses_journal_id = posted.id
           ),
           GREATEST(sum(line.debit_minor - line.credit_minor), 0)::bigint,
           GREATEST(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.booth_assignments AS stay
    JOIN public.journal_lines AS line ON line.subledger_type = 'assignment' AND line.subledger_ref = stay.id::text
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    JOIN public.journals AS posted ON posted.id = line.journal_id
    WHERE stay.vendor_id = target_vendor
    GROUP BY stay.id, posted.id
    HAVING sum(line.debit_minor - line.credit_minor) <> 0
$$;

-- Which payment paid which charge. On each stay, credits pay charges oldest
-- first, by date and journal number, so rent is paid before the late fee that
-- follows it. Undone journals take no part. This is the one answer the rent
-- payment split, the rent history and the rent payments report all use.
CREATE FUNCTION public.stall_rent_allocation(target_vendor uuid)
RETURNS TABLE(assignment_id uuid, charge_journal uuid, payment_journal uuid, amount_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH live AS (
        SELECT * FROM public.stall_vendor_rent_moves(target_vendor) WHERE NOT undone
    ), charges AS (
        SELECT assignment_id, journal_id, debit_minor AS amount,
               sum(debit_minor) OVER (PARTITION BY assignment_id ORDER BY posting_date, journal_no, journal_id) AS upto
        FROM live
        WHERE debit_minor > 0
    ), payments AS (
        SELECT assignment_id, journal_id, credit_minor AS amount,
               sum(credit_minor) OVER (PARTITION BY assignment_id ORDER BY posting_date, journal_no, journal_id) AS upto
        FROM live
        WHERE credit_minor > 0
    )
    SELECT charge.assignment_id,
           charge.journal_id,
           payment.journal_id,
           (LEAST(charge.upto, payment.upto) - GREATEST(charge.upto - charge.amount, payment.upto - payment.amount))::bigint
    FROM charges AS charge
    JOIN payments AS payment ON payment.assignment_id = charge.assignment_id
    WHERE LEAST(charge.upto, payment.upto) > GREATEST(charge.upto - charge.amount, payment.upto - payment.amount)
$$;

-- How a rent payment spreads over a vendor's stays: the stay with the oldest
-- unpaid charge first, each up to what it still owes.
CREATE FUNCTION public.stall_rent_payment_split(target_vendor uuid, amount bigint)
RETURNS TABLE(assignment_id uuid, amount_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH moves AS (
        SELECT * FROM public.stall_vendor_rent_moves(target_vendor)
    ), paid AS (
        SELECT charge_journal, assignment_id, sum(amount_minor) AS paid
        FROM public.stall_rent_allocation(target_vendor)
        GROUP BY charge_journal, assignment_id
    ), stays AS (
        SELECT moves.assignment_id AS stay,
               sum(moves.debit_minor - moves.credit_minor) AS open,
               min(moves.posting_date) FILTER (
                   WHERE moves.debit_minor > 0 AND NOT moves.undone
                     AND moves.debit_minor > COALESCE(paid.paid, 0)
               ) AS since
        FROM moves
        LEFT JOIN paid ON paid.charge_journal = moves.journal_id AND paid.assignment_id = moves.assignment_id
        GROUP BY moves.assignment_id
    ), oldest AS (
        SELECT stays.stay, stays.open, stays.since,
               (
                   SELECT min(moves.journal_no)
                   FROM moves
                   LEFT JOIN paid ON paid.charge_journal = moves.journal_id AND paid.assignment_id = moves.assignment_id
                   WHERE moves.assignment_id = stays.stay AND moves.posting_date = stays.since
                     AND moves.debit_minor > 0 AND NOT moves.undone
                     AND moves.debit_minor > COALESCE(paid.paid, 0)
               ) AS since_no
        FROM stays
        WHERE stays.open > 0
    ), ordered AS (
        SELECT stay, open,
               COALESCE(sum(open) OVER (ORDER BY since, since_no, stay ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS before
        FROM oldest
    )
    SELECT stay, LEAST(open, amount - before)::bigint
    FROM ordered
    WHERE before < amount
    ORDER BY before
$$;

-- How a credit to a stay's rent was paid, in the words staff use, with the
-- register and cashier of a desk payment and the payout of rent taken from sales.
CREATE FUNCTION public.stall_rent_credit_source(target_journal uuid)
RETURNS TABLE(paid_by text, how text, register_name text, cashier text, run_id uuid, run_date date)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH posted AS (
        SELECT journal.id, journal.source_type, journal.is_reversal
        FROM public.journals AS journal
        WHERE journal.id = target_journal
    ), tenders AS (
        SELECT array_agg(DISTINCT role.role ORDER BY role.role) AS roles
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = target_journal
          AND role.role IN ('cash', 'card', 'checks')
          AND line.debit_minor > 0
    ), shift AS (
        SELECT register.name, session.cashier
        FROM public.register_session_posts AS link
        JOIN public.register_sessions AS session ON session.id = link.session_id
        JOIN public.registers AS register ON register.id = session.register_id
        WHERE link.journal_id = target_journal
        LIMIT 1
    ), run AS (
        SELECT payout.id, payout.posting_date
        FROM public.payout_run_journals AS link
        JOIN public.payout_runs AS payout ON payout.id = link.run_id
        WHERE link.journal_id = target_journal
        ORDER BY payout.posting_date
        LIMIT 1
    ), kind AS (
        SELECT CASE
                   WHEN posted.source_type = 'late_fee' AND posted.is_reversal THEN 'waived'
                   WHEN posted.source_type IN ('settlement', 'sale') THEN 'sales'
                   WHEN posted.source_type = 'rent_advance' THEN 'paid_ahead'
                   WHEN posted.source_type = 'rent_write_off' THEN 'written_off'
                   WHEN posted.source_type = 'rent_payment' AND COALESCE(cardinality(tenders.roles), 0) > 1 THEN 'split'
                   WHEN posted.source_type = 'rent_payment' AND tenders.roles = ARRAY['card'] THEN 'card'
                   WHEN posted.source_type = 'rent_payment' AND tenders.roles = ARRAY['checks'] THEN 'check'
                   WHEN posted.source_type = 'rent_payment' THEN 'cash'
                   ELSE 'other'
               END AS paid_by,
               tenders.roles
        FROM posted
        CROSS JOIN tenders
    )
    SELECT kind.paid_by,
           CASE kind.paid_by
               WHEN 'waived' THEN 'Waived'
               WHEN 'sales' THEN 'From sales'
               WHEN 'paid_ahead' THEN 'Paid ahead'
               WHEN 'written_off' THEN 'Written off'
               WHEN 'split' THEN array_to_string(ARRAY(
                   SELECT CASE tender WHEN 'checks' THEN 'Check' ELSE initcap(tender) END
                   FROM unnest(kind.roles) AS tender
                   ORDER BY array_position(ARRAY['cash', 'card', 'checks'], tender)
               ), ' and ')
               WHEN 'card' THEN 'Card'
               WHEN 'check' THEN 'Check'
               WHEN 'cash' THEN 'Cash'
               ELSE 'Other'
           END,
           (SELECT name FROM shift),
           (SELECT cashier FROM shift),
           (SELECT id FROM run),
           (SELECT posting_date FROM run)
    FROM kind
$$;

-- The rent history card: one row per charge on each of a vendor's stays,
-- newest month first, with how it was paid and what is still owed. A waived
-- late fee stays under its month, marked waived, owing nothing.
CREATE FUNCTION public.stall_vendor_rent_history(target_vendor uuid)
RETURNS TABLE(
    assignment_id uuid, booth_code text, period_start date, kind text,
    journal_id uuid, journal_no bigint, posted_on date, what text,
    charged_minor bigint, waived boolean, paid_minor bigint, owed_minor bigint, payments jsonb
)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH moves AS (
        SELECT * FROM public.stall_vendor_rent_moves(target_vendor)
    ), allocation AS (
        SELECT * FROM public.stall_rent_allocation(target_vendor)
    ), charges AS (
        SELECT moves.*,
               moves.undone AS waived,
               public.stall_rent_move_period(moves.source_type, moves.posting_key, moves.posting_date) AS period,
               CASE moves.source_type
                   WHEN 'rent_charge' THEN 'rent'
                   WHEN 'late_fee' THEN 'late_fee'
                   WHEN 'booth_charge' THEN 'extra'
                   ELSE 'other'
               END AS kind
        FROM moves
        WHERE moves.debit_minor > 0
          AND NOT moves.is_reversal
          AND (NOT moves.undone OR moves.source_type = 'late_fee')
    )
    SELECT charge.assignment_id,
           booth.code,
           charge.period,
           charge.kind,
           charge.journal_id,
           charge.journal_no,
           charge.posting_date,
           CASE charge.kind
               WHEN 'rent' THEN 'Rent'
               WHEN 'late_fee' THEN 'Late fee'
               ELSE posted.description
           END,
           charge.debit_minor,
           charge.waived,
           COALESCE(paid.amount, 0)::bigint,
           CASE WHEN charge.waived THEN 0 ELSE charge.debit_minor - COALESCE(paid.amount, 0) END::bigint,
           COALESCE(paid.payments, '[]'::jsonb)
    FROM charges AS charge
    JOIN public.booth_assignments AS stay ON stay.id = charge.assignment_id
    JOIN public.booths AS booth ON booth.id = stay.booth_id
    JOIN public.journals AS posted ON posted.id = charge.journal_id
    LEFT JOIN LATERAL (
        SELECT sum(share.amount_minor) AS amount,
               jsonb_agg(jsonb_build_object(
                   'journal_id', payment.id,
                   'journal_no', payment.journal_no,
                   'posted_on', payment.posting_date,
                   'amount_minor', share.amount_minor,
                   'paid_by', source.paid_by,
                   'how', source.how,
                   'register', source.register_name,
                   'cashier', source.cashier,
                   'run_id', source.run_id,
                   'run_date', source.run_date
               ) ORDER BY payment.posting_date, payment.journal_no) AS payments
        FROM allocation AS share
        JOIN public.journals AS payment ON payment.id = share.payment_journal
        CROSS JOIN LATERAL public.stall_rent_credit_source(payment.id) AS source
        WHERE share.charge_journal = charge.journal_id AND share.assignment_id = charge.assignment_id
    ) AS paid ON true
    ORDER BY charge.period DESC, booth.code, stay.starts_on,
             array_position(ARRAY['rent', 'late_fee', 'extra', 'other'], charge.kind),
             charge.posting_date, charge.journal_no
$$;

-- Rent payments: every credit to a stay's rent in a date range, store wide,
-- with how it was paid, the register and cashier, and the months it paid.
-- A voided receipt stays listed, marked voided. The search matches the
-- vendor's name or code, the booth, or the receipt number, as typed.
CREATE FUNCTION public.stall_rent_payments(
    from_date date, to_date date,
    target_vendor uuid DEFAULT NULL, target_booth uuid DEFAULT NULL, target_paid_by text DEFAULT NULL,
    search text DEFAULT NULL
)
RETURNS TABLE(
    posted_on date, journal_id uuid, journal_no bigint, vendor_id uuid, vendor_code text, vendor_name text,
    assignment_id uuid, booth_code text, months text, paid_by text, how text,
    register_name text, cashier text, run_id uuid, run_date date, voided boolean, amount_minor bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF from_date IS NULL OR to_date IS NULL OR from_date > to_date THEN
        RAISE EXCEPTION 'Choose a start date on or before the end date.'
            USING ERRCODE = '22023';
    END IF;
    IF target_paid_by IS NOT NULL AND target_paid_by NOT IN ('cash', 'card', 'check', 'split', 'sales', 'paid_ahead', 'waived', 'written_off') THEN
        RAISE EXCEPTION 'Choose how it was paid.'
            USING ERRCODE = '22023';
    END IF;
    RETURN QUERY
    WITH credits AS (
        SELECT stay.id AS stay, stay.vendor_id, stay.booth_id, posted.id AS journal, posted.journal_no AS number,
               posted.posting_date AS day, posted.source_type AS source, posted.is_reversal AS reversal,
               sum(line.credit_minor - line.debit_minor)::bigint AS amount
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
        JOIN public.booth_assignments AS stay ON line.subledger_type = 'assignment' AND stay.id::text = line.subledger_ref
        JOIN public.journals AS posted ON posted.id = line.journal_id
        WHERE posted.posting_date BETWEEN from_date AND to_date
          AND (target_vendor IS NULL OR stay.vendor_id = target_vendor)
          AND (target_booth IS NULL OR stay.booth_id = target_booth)
          AND (
              (posted.source_type IN ('rent_payment', 'settlement', 'sale', 'rent_advance', 'rent_write_off') AND NOT posted.is_reversal)
              OR (posted.source_type = 'late_fee' AND posted.is_reversal)
          )
        GROUP BY stay.id, posted.id
        HAVING sum(line.credit_minor - line.debit_minor) > 0
    )
    SELECT credit.day,
           credit.journal,
           credit.number,
           credit.vendor_id,
           vendor.code,
           vendor.name,
           credit.stay,
           booth.code,
           (
               -- The months a payment paid, from the allocation; a waive names
               -- the month of the fee it waived.
               SELECT string_agg(to_char(covered.period, 'Mon YYYY'), ', ' ORDER BY covered.period)
               FROM (
                   SELECT DISTINCT public.stall_rent_move_period(charge.source_type, charge.posting_key, charge.posting_date) AS period
                   FROM public.stall_rent_allocation(credit.vendor_id) AS share
                   JOIN public.journals AS charge ON charge.id = share.charge_journal
                   WHERE share.payment_journal = credit.journal AND share.assignment_id = credit.stay
                   UNION
                   SELECT public.stall_rent_move_period(fee.source_type, fee.posting_key, fee.posting_date)
                   FROM public.journals AS waive
                   JOIN public.journals AS fee ON fee.id = waive.reverses_journal_id
                   WHERE waive.id = credit.journal AND credit.reversal
               ) AS covered
           ),
           source.paid_by,
           source.how,
           source.register_name,
           source.cashier,
           source.run_id,
           source.run_date,
           EXISTS (SELECT 1 FROM public.journals AS undo WHERE undo.reverses_journal_id = credit.journal),
           credit.amount
    FROM credits AS credit
    JOIN public.vendors AS vendor ON vendor.id = credit.vendor_id
    JOIN public.booths AS booth ON booth.id = credit.booth_id
    CROSS JOIN LATERAL public.stall_rent_credit_source(credit.journal) AS source
    WHERE (target_paid_by IS NULL OR source.paid_by = target_paid_by)
      AND (
          NULLIF(btrim(search), '') IS NULL
          OR strpos(lower(vendor.name), lower(btrim(search))) > 0
          OR strpos(lower(vendor.code), lower(btrim(search))) > 0
          OR strpos(lower(booth.code), lower(btrim(search))) > 0
          OR credit.number::text = btrim(search)
      )
    ORDER BY credit.day, credit.number, booth.code;
END;
$$;

-- The totals under the rent payments list, for the same filters: the count
-- and total, then by how it was paid, then by register for desk payments.
-- Voided receipts are counted on their own and left out of every total.
CREATE FUNCTION public.stall_rent_payment_totals(
    from_date date, to_date date,
    target_vendor uuid DEFAULT NULL, target_booth uuid DEFAULT NULL, target_paid_by text DEFAULT NULL,
    search text DEFAULT NULL
)
RETURNS TABLE(total_kind text, label text, payments bigint, amount_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH listed AS (
        SELECT * FROM public.stall_rent_payments(from_date, to_date, target_vendor, target_booth, target_paid_by, search)
    ), counted AS (
        SELECT * FROM listed WHERE NOT voided
    ), totals AS (
        SELECT 1 AS section, 0 AS place, 'all' AS total_kind, 'Total' AS label,
               count(*)::bigint AS payments, COALESCE(sum(amount_minor), 0)::bigint AS amount_minor
        FROM counted
        UNION ALL
        SELECT 2, array_position(ARRAY['cash', 'card', 'check', 'split', 'sales', 'paid_ahead', 'waived', 'written_off', 'other'], paid_by), 'paid_by',
               CASE paid_by
                   WHEN 'cash' THEN 'Cash'
                   WHEN 'card' THEN 'Card'
                   WHEN 'check' THEN 'Check'
                   WHEN 'split' THEN 'More than one way'
                   WHEN 'sales' THEN 'From sales'
                   WHEN 'paid_ahead' THEN 'Paid ahead'
                   WHEN 'waived' THEN 'Waived'
                   WHEN 'written_off' THEN 'Written off'
                   ELSE 'Other'
               END,
               count(*)::bigint, sum(amount_minor)::bigint
        FROM counted
        GROUP BY paid_by
        UNION ALL
        SELECT 3, 0, 'register', register_name, count(*)::bigint, sum(amount_minor)::bigint
        FROM counted
        WHERE register_name IS NOT NULL
        GROUP BY register_name
        UNION ALL
        SELECT 4, 0, 'voided', 'Voided, not counted', count(*)::bigint, COALESCE(sum(amount_minor), 0)::bigint
        FROM listed
        WHERE voided
        HAVING count(*) > 0
    )
    SELECT totals.total_kind, totals.label, totals.payments, totals.amount_minor
    FROM totals
    ORDER BY totals.section, totals.place, totals.label
$$;

-- The vendor register: a bank book of every money event for one vendor in a
-- date range, oldest first, with one net running balance. Positive means the
-- store owes the vendor; negative means the vendor owes the store. The first
-- row is the opening balance; after the lines come the totals and the split.
-- With a booth, only that booth's rent and deposit lines are shown.
CREATE FUNCTION public.stall_vendor_register(
    target_vendor uuid, from_date date, to_date date, target_booth uuid DEFAULT NULL
)
RETURNS TABLE(
    row_kind text, posted_on date, journal_id uuid, journal_no bigint, what text, booth_code text,
    debit_minor bigint, credit_minor bigint, balance_minor bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.vendors WHERE id = target_vendor) THEN
        RAISE EXCEPTION 'Choose a vendor.'
            USING ERRCODE = '22023';
    END IF;
    IF from_date IS NULL OR to_date IS NULL OR from_date > to_date THEN
        RAISE EXCEPTION 'Choose a start date on or before the end date.'
            USING ERRCODE = '22023';
    END IF;
    IF target_booth IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.booths WHERE id = target_booth) THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '22023';
    END IF;
    RETURN QUERY
    WITH lines AS (
        SELECT posted.id AS journal, posted.journal_no AS number, posted.posting_date AS day,
               posted.source_type AS source, posted.is_reversal AS reversal, posted.description,
               posted.posting_key, role.role, stay.id AS stay, booth.code AS booth,
               sum(line.credit_minor - line.debit_minor)::bigint AS net
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        JOIN public.journals AS posted ON posted.id = line.journal_id
        LEFT JOIN public.booth_assignments AS stay
            ON role.role IN ('booth_rent_receivable', 'booth_deposit_held', 'rent_paid_in_advance')
           AND line.subledger_type = 'assignment' AND stay.id::text = line.subledger_ref
        LEFT JOIN public.booths AS booth ON booth.id = stay.booth_id
        WHERE (
                role.role IN ('vendor_payable', 'vendor_receivable')
                AND line.subledger_type = 'vendor' AND line.subledger_ref = target_vendor::text
                AND target_booth IS NULL
            ) OR (
                role.role IN ('booth_rent_receivable', 'booth_deposit_held', 'rent_paid_in_advance')
                AND stay.vendor_id = target_vendor
                AND (target_booth IS NULL OR stay.booth_id = target_booth)
            )
        GROUP BY posted.id, role.role, stay.id, booth.code
        HAVING sum(line.credit_minor - line.debit_minor) <> 0
    ), shown AS (
        SELECT lines.*,
               CASE
                   WHEN lines.reversal THEN 'Undone: ' || lines.description
                   WHEN lines.source = 'sale' AND lines.role = 'vendor_payable' THEN
                       'Sale #' || lines.number || COALESCE((
                           SELECT ', store kept ' || public.stall_money_text(sum(sale.commission_minor)::bigint)
                           FROM public.sale_lines AS sale
                           JOIN public.items AS item ON item.id = sale.item_id
                           WHERE sale.journal_id = lines.journal AND item.vendor_id = target_vendor
                           HAVING sum(sale.commission_minor) > 0
                       ), '')
                   WHEN lines.source = 'rent_charge' THEN
                       'Rent for ' || to_char(public.stall_rent_move_period(lines.source, lines.posting_key, lines.day), 'FMMonth YYYY')
                   WHEN lines.source = 'late_fee' THEN
                       'Late fee for ' || to_char(public.stall_rent_move_period(lines.source, lines.posting_key, lines.day), 'FMMonth YYYY')
                   WHEN lines.source = 'rent_payment' THEN 'Rent payment, receipt #' || lines.number
                   WHEN lines.source = 'settlement' AND lines.role = 'vendor_payable' THEN 'Rent taken from sales at payout'
                   WHEN lines.source = 'settlement' THEN 'Rent paid from sales at payout'
                   WHEN lines.source = 'booth_deposit' AND lines.net > 0 THEN 'Booth deposit taken'
                   WHEN lines.source = 'booth_deposit' THEN 'Booth deposit given back'
                   WHEN lines.source = 'rent_advance' AND lines.role = 'rent_paid_in_advance' AND lines.net > 0 THEN 'Paid ahead for Booth ' || lines.booth
                   WHEN lines.source = 'rent_advance' AND lines.role = 'booth_rent_receivable' THEN 'First rent paid from money paid ahead'
                   WHEN lines.source = 'rent_advance' AND lines.role = 'rent_paid_in_advance'
                        AND lines.posting_key LIKE 'rent-advance-applied:%' THEN 'Money paid ahead applied to rent'
                   WHEN lines.source = 'rent_advance' THEN lines.description
                   ELSE lines.description
               END AS words,
               array_position(ARRAY['vendor_payable', 'vendor_receivable', 'booth_rent_receivable', 'booth_deposit_held', 'rent_paid_in_advance'], lines.role) AS role_order
        FROM lines
    ), opening AS (
        SELECT COALESCE(sum(net), 0)::bigint AS amount FROM shown WHERE day < from_date
    ), period AS (
        SELECT shown.*,
               (SELECT amount FROM opening) + sum(shown.net) OVER (
                   ORDER BY shown.day, shown.number, shown.role_order, shown.booth, shown.stay
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
               ) AS running
        FROM shown
        WHERE shown.day BETWEEN from_date AND to_date
    ), closing AS (
        SELECT role, COALESCE(sum(net), 0)::bigint AS amount FROM shown WHERE day <= to_date GROUP BY role
    )
    SELECT register_rows.kind, register_rows.day, register_rows.journal, register_rows.number, register_rows.words,
           register_rows.booth, register_rows.debit, register_rows.credit, register_rows.balance
    FROM (
        SELECT 1 AS section, 0 AS place, 'opening' AS kind, from_date AS day, NULL::uuid AS journal,
               NULL::bigint AS number, 'Opening balance' AS words, NULL::text AS booth,
               NULL::bigint AS debit, NULL::bigint AS credit, (SELECT amount FROM opening) AS balance,
               NULL::integer AS role_order, NULL::text AS stay
        UNION ALL
        SELECT 2, 0, 'line', period.day, period.journal, period.number, period.words, period.booth,
               GREATEST(-period.net, 0), GREATEST(period.net, 0), period.running::bigint,
               period.role_order, period.stay::text
        FROM period
        UNION ALL
        SELECT 3, 0, 'closing', to_date, NULL, NULL, 'Closing balance', NULL,
               COALESCE((SELECT sum(GREATEST(-net, 0)) FROM period), 0)::bigint,
               COALESCE((SELECT sum(GREATEST(net, 0)) FROM period), 0)::bigint,
               COALESCE((SELECT sum(amount) FROM closing), 0)::bigint,
               NULL, NULL
        UNION ALL
        SELECT 4, split.place, split.kind, to_date, NULL, NULL, split.words, NULL, NULL, NULL, split.amount, NULL, NULL
        FROM (
            SELECT 'payable' AS kind, 1 AS place, 'The store owes them' AS words,
                   COALESCE((SELECT amount FROM closing WHERE role = 'vendor_payable'), 0) AS amount
            UNION ALL
            SELECT 'clawback', 2, 'They owe from returns',
                   -COALESCE((SELECT amount FROM closing WHERE role = 'vendor_receivable'), 0)
            UNION ALL
            SELECT 'rent', 3, 'They owe in rent',
                   -COALESCE((SELECT amount FROM closing WHERE role = 'booth_rent_receivable'), 0)
            UNION ALL
            SELECT 'deposit', 4, 'Booth deposit the store holds',
                   COALESCE((SELECT amount FROM closing WHERE role = 'booth_deposit_held'), 0)
            UNION ALL
            SELECT 'paid_ahead', 5, 'Paid ahead for a booth',
                   COALESCE((SELECT amount FROM closing WHERE role = 'rent_paid_in_advance'), 0)
        ) AS split
        WHERE split.amount <> 0 OR split.kind IN ('payable', 'rent')
    ) AS register_rows
    ORDER BY register_rows.section, register_rows.day, register_rows.number, register_rows.role_order,
             register_rows.booth, register_rows.stay, register_rows.place;
END;
$$;

-- A rent receipt. The tender amounts are what was handed over; the database
-- decides which stays they pay.
CREATE FUNCTION public.stall_post_rent_payment(
    target_vendor uuid, cash_minor bigint, card_minor bigint, checks_minor bigint, on_date date
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    total bigint;
    owed bigint;
    lines jsonb := '[]'::jsonb;
    share record;
    receipt text := uuidv7()::text;
BEGIN
    IF cash_minor IS NULL OR card_minor IS NULL OR checks_minor IS NULL
       OR cash_minor < 0 OR card_minor < 0 OR checks_minor < 0 THEN
        RAISE EXCEPTION 'a rent receipt needs a tender'
            USING ERRCODE = '22023';
    END IF;
    total := cash_minor + card_minor + checks_minor;
    IF total < 1 THEN
        RAISE EXCEPTION 'a rent receipt needs a tender'
            USING ERRCODE = '22023';
    END IF;
    PERFORM pg_advisory_xact_lock_shared(87401, hashtext(target_vendor::text));
    owed := public.stall_vendor_open_rent(target_vendor);
    IF total > owed THEN
        RAISE EXCEPTION 'a rent receipt cannot exceed the open rent'
            USING ERRCODE = '23514';
    END IF;
    IF cash_minor > 0 THEN
        lines := lines || public.stall_line('cash', cash_minor, 0);
    END IF;
    IF card_minor > 0 THEN
        lines := lines || public.stall_line('card', card_minor, 0);
    END IF;
    IF checks_minor > 0 THEN
        lines := lines || public.stall_line('checks', checks_minor, 0);
    END IF;
    FOR share IN SELECT * FROM public.stall_rent_payment_split(target_vendor, total)
    LOOP
        lines := lines || public.stall_line('booth_rent_receivable', 0, share.amount_minor, 'assignment', share.assignment_id::text);
    END LOOP;
    RETURN public.stall_post_lines('rent-payment:' || receipt, on_date, 'rent_payment', receipt, 'Rent receipt', lines);
END;
$$;

-- What a vendor paid ahead for a stay that has not started, still held.
CREATE FUNCTION public.stall_rent_paid_ahead(target_assignment uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'rent_paid_in_advance'
    WHERE line.subledger_type = 'assignment'
      AND line.subledger_ref = target_assignment::text
$$;

CREATE FUNCTION public.stall_vendor_rent_paid_ahead(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(public.stall_rent_paid_ahead(stay.id)), 0)::bigint
    FROM public.booth_assignments AS stay
    WHERE stay.vendor_id = target
$$;

-- The tender lines of money handed over at the desk.
CREATE FUNCTION public.stall_tender_lines(cash_minor bigint, card_minor bigint, checks_minor bigint, giving_back boolean)
RETURNS jsonb
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    lines jsonb := '[]'::jsonb;
BEGIN
    IF COALESCE(cash_minor, 0) < 0 OR COALESCE(card_minor, 0) < 0 OR COALESCE(checks_minor, 0) < 0 THEN
        RAISE EXCEPTION 'Enter amounts of zero or more.'
            USING ERRCODE = '22023';
    END IF;
    IF COALESCE(cash_minor, 0) > 0 THEN
        lines := lines || CASE WHEN giving_back THEN public.stall_line('cash', 0, cash_minor) ELSE public.stall_line('cash', cash_minor, 0) END;
    END IF;
    IF COALESCE(card_minor, 0) > 0 THEN
        lines := lines || CASE WHEN giving_back THEN public.stall_line('card', 0, card_minor) ELSE public.stall_line('card', card_minor, 0) END;
    END IF;
    IF COALESCE(checks_minor, 0) > 0 THEN
        lines := lines || CASE WHEN giving_back THEN public.stall_line('checks', 0, checks_minor) ELSE public.stall_line('checks', checks_minor, 0) END;
    END IF;
    RETURN lines;
END;
$$;

-- Every journal of money paid ahead for a booth has one of four shapes, and
-- the amount is the database's: taken at assignment (the stay's first rent,
-- before its period), applied (onto that first rent once it is charged),
-- refunded or kept (when the reservation is cancelled). Money handed over or
-- back names the open shift, and a check its number.
CREATE FUNCTION public.stall_assert_rent_advance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    kind text;
    stay_text text;
    stay record;
    advance_debit bigint;
    advance_credit bigint;
    rent_credit bigint;
    kept bigint;
    tender_in bigint;
    tender_out bigint;
    checks_moved bigint;
    lines_seen integer;
    lines_known integer;
BEGIN
    IF NEW.source_type <> 'rent_advance' THEN
        RETURN NULL;
    END IF;
    IF NEW.is_reversal THEN
        RAISE EXCEPTION 'rent paid ahead is not voided; cancel the reservation instead'
            USING ERRCODE = '23514';
    END IF;
    kind := substring(NEW.posting_key FROM '^(rent-advance(?:-applied|-refund|-keep)?):[0-9a-f-]{36}$');
    stay_text := substring(NEW.posting_key FROM ':([0-9a-f-]{36})$');
    SELECT assignment.id, assignment.starts_on, assignment.cancelled_on INTO stay
    FROM public.booth_assignments AS assignment
    WHERE assignment.id::text = stay_text;
    IF kind IS NULL OR NOT FOUND OR NEW.source_reference <> stay_text THEN
        RAISE EXCEPTION 'rent paid ahead names one booth assignment'
            USING ERRCODE = '23514';
    END IF;
    SELECT
        COALESCE(sum(line.debit_minor) FILTER (WHERE role.role = 'rent_paid_in_advance' AND line.subledger_ref = stay_text), 0),
        COALESCE(sum(line.credit_minor) FILTER (WHERE role.role = 'rent_paid_in_advance' AND line.subledger_ref = stay_text), 0),
        COALESCE(sum(line.credit_minor) FILTER (WHERE role.role = 'booth_rent_receivable' AND line.subledger_ref = stay_text), 0),
        COALESCE(sum(line.credit_minor) FILTER (WHERE role.role = 'forfeited_reservation_income'), 0),
        COALESCE(sum(line.debit_minor) FILTER (WHERE role.role IN ('cash', 'card', 'checks')), 0),
        COALESCE(sum(line.credit_minor) FILTER (WHERE role.role IN ('cash', 'card', 'checks')), 0),
        COALESCE(sum(line.debit_minor + line.credit_minor) FILTER (WHERE role.role = 'checks'), 0),
        count(*),
        count(*) FILTER (WHERE (role.role = 'rent_paid_in_advance' AND line.subledger_ref = stay_text)
                            OR (role.role = 'booth_rent_receivable' AND line.subledger_ref = stay_text)
                            OR role.role IN ('forfeited_reservation_income', 'cash', 'card', 'checks'))
    INTO advance_debit, advance_credit, rent_credit, kept, tender_in, tender_out, checks_moved, lines_seen, lines_known
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id;
    IF lines_seen <> lines_known THEN
        RAISE EXCEPTION 'rent paid ahead moves only between the tender, the stay and its rent'
            USING ERRCODE = '23514';
    END IF;
    IF kind = 'rent-advance' THEN
        IF advance_credit < 1 OR advance_debit <> 0 OR rent_credit <> 0 OR kept <> 0 OR tender_out <> 0
           OR tender_in <> advance_credit
           OR advance_credit <> public.stall_rent_quote(stay.id, public.stall_rent_period_start(stay.starts_on))
           OR public.stall_rent_period_start(NEW.posting_date) >= public.stall_rent_period_start(stay.starts_on) THEN
            RAISE EXCEPTION 'rent paid ahead is the stay''s first rent, taken before its period'
                USING ERRCODE = '23514';
        END IF;
    ELSIF kind = 'rent-advance-applied' THEN
        IF advance_debit < 1 OR advance_credit <> 0 OR rent_credit <> advance_debit OR kept <> 0
           OR tender_in <> 0 OR tender_out <> 0
           OR public.stall_live_journal('rent-charge:' || stay_text || ':'
                || public.stall_rent_charge_suffix(public.stall_rent_period_start(stay.starts_on))) IS NULL THEN
            RAISE EXCEPTION 'rent paid ahead is applied only to the stay''s charged first rent'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        IF advance_debit < 1 OR advance_credit <> 0 OR rent_credit <> 0 OR tender_in <> 0
           OR stay.cancelled_on IS NULL
           OR (kind = 'rent-advance-refund' AND (tender_out <> advance_debit OR kept <> 0))
           OR (kind = 'rent-advance-keep' AND (kept <> advance_debit OR tender_out <> 0)) THEN
            RAISE EXCEPTION 'a cancelled reservation gives back or keeps what was paid ahead'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    IF public.stall_rent_paid_ahead(stay.id) < 0 THEN
        RAISE EXCEPTION 'more was taken from money paid ahead than was paid'
            USING ERRCODE = '23514';
    END IF;
    IF (tender_in > 0 OR tender_out > 0)
       AND NOT EXISTS (SELECT 1 FROM public.register_session_posts WHERE journal_id = NEW.id) THEN
        RAISE EXCEPTION 'a drawer journal needs an open register'
            USING ERRCODE = '23514';
    END IF;
    IF (checks_moved > 0) <> EXISTS (SELECT 1 FROM public.register_checks WHERE journal_id = NEW.id) THEN
        RAISE EXCEPTION 'a check names its number, and only a check does'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

-- What assigning a booth would take now, before anything is written: the
-- first rent at the stay's rate (the given rent, or the booth's asking rent),
-- the first period, and whether it is paid ahead of that period.
CREATE FUNCTION public.stall_booth_due(target_booth uuid, start_on date, end_on date, rent_minor bigint, today date)
RETURNS TABLE(due_minor bigint, first_period date, period_end date, paid_ahead boolean)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    rate bigint := rent_minor;
    earliest date;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.booths WHERE id = target_booth) THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '22023';
    END IF;
    IF start_on IS NULL OR today IS NULL THEN
        RAISE EXCEPTION 'Choose the day the booth starts.'
            USING ERRCODE = '22023';
    END IF;
    earliest := public.stall_rent_period_start(today);
    IF start_on < earliest THEN
        RAISE EXCEPTION 'The start date can''t be before %.', to_char(earliest, 'MM-DD-YYYY')
            USING ERRCODE = '23514';
    END IF;
    IF end_on IS NOT NULL AND end_on < start_on THEN
        RAISE EXCEPTION 'The end date can''t be before the start date.'
            USING ERRCODE = '23514';
    END IF;
    IF rate IS NULL THEN
        SELECT asking.amount_minor INTO rate FROM public.booth_rent_rates AS asking WHERE asking.booth_id = target_booth;
    END IF;
    IF rate IS NULL OR rate < 1 THEN
        RAISE EXCEPTION 'Set the rent for this booth first.'
            USING ERRCODE = '23514';
    END IF;
    first_period := public.stall_rent_period_start(start_on);
    period_end := public.stall_rent_period_end(first_period);
    due_minor := public.stall_rent_prorated(rate, first_period, start_on);
    paid_ahead := first_period > earliest;
    RETURN NEXT;
END;
$$;

-- The reserved stays whose first period has arrived by today, and the day
-- their first rent is charged.
CREATE FUNCTION public.stall_rent_paid_ahead_due(today date)
RETURNS TABLE(assignment_id uuid, first_period date, on_date date)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT assignment.id,
           public.stall_rent_period_start(assignment.starts_on),
           public.stall_rent_charge_date(assignment.id, public.stall_rent_period_start(assignment.starts_on))
    FROM public.booth_assignments AS assignment
    WHERE assignment.cancelled_on IS NULL
      AND public.stall_rent_period_start(assignment.starts_on) <= today
      AND public.stall_rent_paid_ahead(assignment.id) > 0
    ORDER BY assignment.starts_on, assignment.id
$$;

-- Assigning a booth takes its first rent at the desk, whatever the start date:
-- a full period when it starts on the cycle day, prorated otherwise. A stay
-- that starts in the current period is charged and paid now; one that starts
-- later is paid ahead and held for the vendor until its period arrives. The
-- start can be no earlier than the first day of the current rent period.
-- Returns the journal that took the money.
CREATE FUNCTION public.stall_assign_booth(
    target_booth uuid, target_vendor uuid, start_on date, end_on date, rent_minor bigint,
    cash_minor bigint, card_minor bigint, checks_minor bigint, today date
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    earliest date;
    rate bigint := rent_minor;
    stay uuid;
    due bigint;
    total bigint;
    first_period date;
    code text;
    receipt text := uuidv7()::text;
BEGIN
    IF today IS NULL THEN
        RAISE EXCEPTION 'Enter today''s date.'
            USING ERRCODE = '22023';
    END IF;
    SELECT booth.code INTO code FROM public.booths AS booth WHERE booth.id = target_booth;
    IF code IS NULL THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.vendors WHERE id = target_vendor) THEN
        RAISE EXCEPTION 'Choose a vendor.'
            USING ERRCODE = '22023';
    END IF;
    IF start_on IS NULL THEN
        RAISE EXCEPTION 'Choose the day the booth starts.'
            USING ERRCODE = '22023';
    END IF;
    earliest := public.stall_rent_period_start(today);
    IF start_on < earliest THEN
        RAISE EXCEPTION 'The start date can''t be before %.', to_char(earliest, 'MM-DD-YYYY')
            USING ERRCODE = '23514';
    END IF;
    IF end_on IS NOT NULL AND end_on < start_on THEN
        RAISE EXCEPTION 'The end date can''t be before the start date.'
            USING ERRCODE = '23514';
    END IF;
    IF rate IS NULL THEN
        SELECT asking.amount_minor INTO rate FROM public.booth_rent_rates AS asking WHERE asking.booth_id = target_booth;
    END IF;
    IF rate IS NULL OR rate < 1 THEN
        RAISE EXCEPTION 'Set the rent for this booth first.'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.booth_assignments (booth_id, vendor_id, starts_on, ends_on)
    VALUES (target_booth, target_vendor, start_on, end_on)
    RETURNING id INTO stay;
    INSERT INTO public.assignment_rent (assignment_id, amount_minor) VALUES (stay, rate);
    first_period := public.stall_rent_period_start(start_on);
    due := public.stall_rent_quote(stay, first_period);
    total := COALESCE(cash_minor, 0) + COALESCE(card_minor, 0) + COALESCE(checks_minor, 0);
    IF total <> due THEN
        RAISE EXCEPTION 'Take % to assign this booth.', public.stall_money_text(due)
            USING ERRCODE = '23514';
    END IF;
    IF first_period <= earliest THEN
        PERFORM public.stall_post_rent_charge(stay, first_period, today);
        RETURN public.stall_post_lines(
            'rent-payment:' || receipt, today, 'rent_payment', receipt, 'Rent receipt',
            public.stall_tender_lines(cash_minor, card_minor, checks_minor, false)
                || public.stall_line('booth_rent_receivable', 0, due, 'assignment', stay::text)
        );
    END IF;
    RETURN public.stall_post_lines(
        'rent-advance:' || stay::text, today, 'rent_advance', stay::text,
        'Rent paid ahead for Booth ' || code,
        public.stall_tender_lines(cash_minor, card_minor, checks_minor, false)
            || public.stall_line('rent_paid_in_advance', 0, due, 'assignment', stay::text)
    );
END;
$$;

-- Moving money paid ahead onto the stay's first rent once that rent is charged.
CREATE FUNCTION public.stall_apply_rent_paid_ahead(target_assignment uuid, on_date date) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    held bigint := public.stall_rent_paid_ahead(target_assignment);
BEGIN
    IF held < 1 THEN
        RETURN NULL;
    END IF;
    RETURN public.stall_post_lines(
        'rent-advance-applied:' || target_assignment::text, on_date, 'rent_advance', target_assignment::text,
        'Rent paid ahead applied',
        jsonb_build_array(
            public.stall_line('rent_paid_in_advance', held, 0, 'assignment', target_assignment::text),
            public.stall_line('booth_rent_receivable', 0, held, 'assignment', target_assignment::text)
        )
    );
END;
$$;

-- The nightly run: each reserved stay whose first period has arrived is charged
-- its first rent, which the money paid ahead then pays. Returns how many.
CREATE FUNCTION public.stall_recognize_rent_paid_in_advance(today date) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stay record;
    applied integer := 0;
BEGIN
    FOR stay IN SELECT * FROM public.stall_rent_paid_ahead_due(today)
    LOOP
        PERFORM public.stall_post_rent_charge(stay.assignment_id, stay.first_period, stay.on_date);
        IF public.stall_rent_paid_ahead(stay.assignment_id) > 0 THEN
            PERFORM public.stall_apply_rent_paid_ahead(stay.assignment_id, stay.on_date);
        END IF;
        applied := applied + 1;
    END LOOP;
    RETURN applied;
END;
$$;

-- Ending a booth sets its last day. The month it ends in stays full rent; no
-- journal is posted.
CREATE FUNCTION public.stall_end_booth(target_assignment uuid, end_on date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stay record;
BEGIN
    SELECT assignment.starts_on, assignment.ends_on, assignment.cancelled_on INTO stay
    FROM public.booth_assignments AS assignment
    WHERE assignment.id = target_assignment
    FOR UPDATE;
    IF NOT FOUND OR stay.cancelled_on IS NOT NULL THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '22023';
    END IF;
    IF end_on IS NULL THEN
        RAISE EXCEPTION 'Choose the day the booth ends.'
            USING ERRCODE = '22023';
    END IF;
    IF stay.ends_on IS NOT NULL THEN
        RAISE EXCEPTION 'That booth has already ended.'
            USING ERRCODE = '23514';
    END IF;
    IF end_on < stay.starts_on THEN
        RAISE EXCEPTION 'The end date can''t be before the start date.'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.booth_assignments SET ends_on = end_on WHERE id = target_assignment;
END;
$$;

-- Cancelling a reservation before it starts: the money paid ahead is given
-- back (refund) or kept by the store (keep), with a reason. The stay never
-- begins. Returns the journal.
CREATE FUNCTION public.stall_cancel_reservation(
    target_assignment uuid, outcome text, cash_minor bigint, card_minor bigint, checks_minor bigint,
    today date, reason text
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stay record;
    held bigint;
    lines jsonb;
BEGIN
    SELECT assignment.starts_on, assignment.cancelled_on INTO stay
    FROM public.booth_assignments AS assignment
    WHERE assignment.id = target_assignment
    FOR UPDATE;
    IF NOT FOUND OR stay.cancelled_on IS NOT NULL THEN
        RAISE EXCEPTION 'There is no reservation to cancel.'
            USING ERRCODE = '23514';
    END IF;
    IF stay.starts_on <= today THEN
        RAISE EXCEPTION 'That booth has already started. End it instead.'
            USING ERRCODE = '23514';
    END IF;
    held := public.stall_rent_paid_ahead(target_assignment);
    IF held < 1 THEN
        RAISE EXCEPTION 'There is no reservation to cancel.'
            USING ERRCODE = '23514';
    END IF;
    IF btrim(COALESCE(reason, '')) = '' THEN
        RAISE EXCEPTION 'Say why the reservation is cancelled.'
            USING ERRCODE = '22023';
    END IF;
    IF outcome = 'refund' THEN
        IF COALESCE(cash_minor, 0) + COALESCE(card_minor, 0) + COALESCE(checks_minor, 0) <> held THEN
            RAISE EXCEPTION 'Give back %.', public.stall_money_text(held)
                USING ERRCODE = '23514';
        END IF;
        lines := jsonb_build_array(public.stall_line('rent_paid_in_advance', held, 0, 'assignment', target_assignment::text))
            || public.stall_tender_lines(cash_minor, card_minor, checks_minor, true);
    ELSIF outcome = 'keep' THEN
        IF COALESCE(cash_minor, 0) + COALESCE(card_minor, 0) + COALESCE(checks_minor, 0) <> 0 THEN
            RAISE EXCEPTION 'Nothing is handed back when the store keeps the reservation.'
                USING ERRCODE = '23514';
        END IF;
        lines := jsonb_build_array(
            public.stall_line('rent_paid_in_advance', held, 0, 'assignment', target_assignment::text),
            public.stall_line('forfeited_reservation_income', 0, held)
        );
    ELSE
        RAISE EXCEPTION 'Choose to refund or keep the reservation.'
            USING ERRCODE = '22023';
    END IF;
    UPDATE public.booth_assignments SET cancelled_on = today WHERE id = target_assignment;
    RETURN public.stall_post_lines(
        'rent-advance-' || outcome || ':' || target_assignment::text, today, 'rent_advance', target_assignment::text,
        CASE WHEN outcome = 'refund' THEN 'Reservation refunded. ' ELSE 'Reservation kept. ' END || btrim(reason),
        lines
    );
END;
$$;

-- Late fees due on a day: each rent period still unpaid takes a fee each time
-- grace passes, through the end of the period. The first fee in a period uses
-- the first amount, each later one the next amount. Grace 0 is one fee a day.
CREATE FUNCTION public.stall_late_fees_due(today date)
RETURNS TABLE(assignment_id uuid, period_start date, ordinal integer, fee_date date, amount_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH policy AS (
        SELECT mall.late_fee_grace_days AS grace,
               mall.late_fee_first_minor AS first_minor,
               mall.late_fee_next_minor AS next_minor,
               COALESCE(mall.late_fee_effective_on, today) AS effective
        FROM public.mall
        WHERE mall.booth_rentals_enabled
          AND mall.late_fees_enabled
          AND mall.late_fee_first_minor > 0
          AND mall.late_fee_next_minor > 0
    ), moves AS (
        SELECT line.subledger_ref::uuid AS stay,
               posted.source_type,
               posted.posting_key,
               posted.posting_date,
               posted.journal_no,
               line.debit_minor,
               line.credit_minor
        FROM public.journal_lines AS line
        JOIN public.journals AS posted ON posted.id = line.journal_id
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
        WHERE line.subledger_type = 'assignment'
          AND NOT posted.is_reversal
          AND NOT EXISTS (SELECT 1 FROM public.journals AS reversal WHERE reversal.reverses_journal_id = posted.id)
    ), paid AS (
        SELECT stay, sum(credit_minor) AS credit FROM moves GROUP BY stay
    ), charges AS (
        SELECT moves.stay,
               public.stall_rent_period_of(substring(moves.posting_key FROM '^rent-charge:[0-9a-f-]{36}:(.+)$')) AS period,
               sum(moves.debit_minor) OVER (PARTITION BY moves.stay ORDER BY moves.posting_date, moves.journal_no) AS running,
               moves.debit_minor
        FROM moves
        WHERE moves.source_type = 'rent_charge'
          AND moves.debit_minor > 0
    ), unpaid AS (
        SELECT charges.stay, charges.period
        FROM charges
        LEFT JOIN paid ON paid.stay = charges.stay
        WHERE charges.period IS NOT NULL
          AND charges.running > COALESCE(paid.credit, 0)
    ), slots AS (
        SELECT unpaid.stay,
               unpaid.period,
               slot.ordinal::integer AS ordinal,
               slot.on_day::date AS fee_date,
               CASE WHEN slot.ordinal = 1 THEN policy.first_minor ELSE policy.next_minor END AS amount
        FROM unpaid
        CROSS JOIN policy
        CROSS JOIN LATERAL generate_series(
            unpaid.period + policy.grace,
            LEAST(today, public.stall_rent_period_end(unpaid.period)),
            make_interval(days => GREATEST(policy.grace, 1))
        ) WITH ORDINALITY AS slot(on_day, ordinal)
        WHERE unpaid.period >= policy.effective
    )
    -- A fee posted once is never due again, even after it is waived: the waive
    -- is a person's decision, and the nightly run must not undo it.
    SELECT slots.stay, slots.period, slots.ordinal, slots.fee_date, slots.amount
    FROM slots
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.journals AS posted
        WHERE posted.posting_key = 'late-fee:' || slots.stay::text || ':'
                  || public.stall_rent_charge_suffix(slots.period) || ':' || slots.ordinal::text
          AND NOT posted.is_reversal
    )
    ORDER BY slots.stay, slots.period, slots.ordinal
$$;

CREATE FUNCTION public.stall_post_late_fees(today date) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    fee record;
    posted integer := 0;
    suffix text;
BEGIN
    FOR fee IN SELECT * FROM public.stall_late_fees_due(today)
    LOOP
        suffix := public.stall_rent_charge_suffix(fee.period_start) || ':' || fee.ordinal::text;
        PERFORM public.stall_post_lines(
            'late-fee:' || fee.assignment_id::text || ':' || suffix,
            fee.fee_date,
            'late_fee',
            fee.assignment_id::text || ':' || suffix,
            'Late fee',
            jsonb_build_array(
                public.stall_line('booth_rent_receivable', fee.amount_minor, 0, 'assignment', fee.assignment_id::text),
                public.stall_line('late_fee_income', 0, fee.amount_minor)
            )
        );
        posted := posted + 1;
    END LOOP;
    RETURN posted;
END;
$$;

-- Waives one late fee by reversing it, while it is still unpaid on that stay.
CREATE FUNCTION public.stall_waive_late_fee(fee_journal uuid, on_date date, note text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    fee record;
    trimmed text := btrim(COALESCE(note, ''));
    reversal uuid := uuidv7();
    entry_day date;
BEGIN
    IF char_length(trimmed) > 500 THEN
        RAISE EXCEPTION 'Enter a shorter waive note.'
            USING ERRCODE = '22023';
    END IF;
    SELECT posted.* INTO fee
    FROM public.journals AS posted
    WHERE posted.id = fee_journal
    FOR UPDATE;
    IF NOT FOUND OR fee.source_type <> 'late_fee' OR fee.is_reversal THEN
        RAISE EXCEPTION 'Choose a late fee.'
            USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM public.journals AS prior WHERE prior.reverses_journal_id = fee.id) THEN
        RAISE EXCEPTION 'That late fee is already waived.'
            USING ERRCODE = '23514';
    END IF;
    entry_day := GREATEST(on_date, fee.posting_date);
    -- The reversal and its lines are checked together, at commit or at the
    -- caller's SET CONSTRAINTS ALL IMMEDIATE, as stall_post_lines does.
    SET CONSTRAINTS ALL DEFERRED;
    INSERT INTO public.journals (
        id, book_id, posting_key, posting_date, occurred_at, period_id,
        currency, source_type, source_reference, description, is_reversal, reverses_journal_id,
        debit_total_minor, credit_total_minor
    )
    SELECT reversal, fee.book_id, 'reversal:' || fee.id::text, entry_day, clock_timestamp(), accounting.id,
           fee.currency, 'late_fee', fee.source_reference || ':waive',
           CASE WHEN trimmed = '' THEN 'Late fee waived' ELSE 'Late fee waived. ' || trimmed END,
           true, fee.id, fee.credit_total_minor, fee.debit_total_minor
    FROM public.accounting_periods AS accounting
    WHERE accounting.book_id = fee.book_id
      AND accounting.status = 'open'
      AND accounting.period_range @> entry_day;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'journal posting date must fall inside its period'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.journal_lines (
        journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
    )
    SELECT reversal, line.book_id, line.line_no, line.account_id, line.credit_minor, line.debit_minor,
           line.subledger_type, line.subledger_ref
    FROM public.journal_lines AS line
    WHERE line.journal_id = fee.id;
    RETURN reversal;
END;
$$;

-- A charge for an extra (electricity, a sign) on one stay. The amount is typed.
CREATE FUNCTION public.stall_post_booth_charge(target_assignment uuid, amount bigint, reference text, on_date date) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF amount IS NULL OR amount < 1 THEN
        RAISE EXCEPTION 'Enter the amount.'
            USING ERRCODE = '22023';
    END IF;
    IF btrim(COALESCE(reference, '')) = '' THEN
        RAISE EXCEPTION 'a booth and a reference are required'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.booth_assignments WHERE id = target_assignment) THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '23514';
    END IF;
    -- One stay, one day, one reference: the same words can be used again on
    -- another booth or another day, and a double click posts once.
    IF public.stall_live_journal('booth-charge:' || target_assignment::text || ':' || on_date::text || ':' || lower(btrim(reference))) IS NOT NULL THEN
        RAISE EXCEPTION 'That charge is already posted today.'
            USING ERRCODE = '23505';
    END IF;
    RETURN public.stall_post_lines(
        'booth-charge:' || target_assignment::text || ':' || on_date::text || ':' || lower(btrim(reference)),
        on_date, 'booth_charge', btrim(reference), 'Booth charge: ' || btrim(reference),
        jsonb_build_array(
            public.stall_line('booth_rent_receivable', amount, 0, 'assignment', target_assignment::text),
            public.stall_line('booth_other_revenue', 0, amount)
        )
    );
END;
$$;

-- A booth deposit taken in cash, or returned in cash, on one stay.
CREATE FUNCTION public.stall_post_booth_deposit(target_assignment uuid, amount bigint, reference text, on_date date, releasing boolean) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF amount IS NULL OR amount < 1 THEN
        RAISE EXCEPTION 'Enter the amount.'
            USING ERRCODE = '22023';
    END IF;
    IF btrim(COALESCE(reference, '')) = '' THEN
        RAISE EXCEPTION 'a booth and a reference are required'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.booth_assignments WHERE id = target_assignment) THEN
        RAISE EXCEPTION 'Choose a booth.'
            USING ERRCODE = '23514';
    END IF;
    IF public.stall_live_journal(
        CASE WHEN releasing THEN 'booth-deposit-release:' ELSE 'booth-deposit:' END
            || target_assignment::text || ':' || on_date::text || ':' || lower(btrim(reference))
    ) IS NOT NULL THEN
        RAISE EXCEPTION 'That deposit is already posted today.'
            USING ERRCODE = '23505';
    END IF;
    IF releasing THEN
        RETURN public.stall_post_lines(
            'booth-deposit-release:' || target_assignment::text || ':' || on_date::text || ':' || lower(btrim(reference)),
            on_date, 'booth_deposit', btrim(reference), 'Booth deposit returned: ' || btrim(reference),
            jsonb_build_array(
                public.stall_line('booth_deposit_held', amount, 0, 'assignment', target_assignment::text),
                public.stall_line('cash', 0, amount)
            )
        );
    END IF;
    RETURN public.stall_post_lines(
        'booth-deposit:' || target_assignment::text || ':' || on_date::text || ':' || lower(btrim(reference)),
        on_date, 'booth_deposit', btrim(reference), 'Booth deposit: ' || btrim(reference),
        jsonb_build_array(
            public.stall_line('cash', amount, 0),
            public.stall_line('booth_deposit_held', 0, amount, 'assignment', target_assignment::text)
        )
    );
END;
$$;

-- The days a stay pays for in the period it moves in during: from its start
-- through the period's last day. 0 when it was already there on the first day.
CREATE FUNCTION public.stall_rent_move_in_days(target_assignment uuid, period_start date) RETURNS integer
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT CASE
        WHEN stay.starts_on > period_start AND stay.starts_on <= public.stall_rent_period_end(period_start)
            THEN (public.stall_rent_period_end(period_start) - stay.starts_on) + 1
        ELSE 0
    END
    FROM public.booth_assignments AS stay
    WHERE stay.id = target_assignment
$$;

-- The day a rent charge is dated: today inside its period, otherwise the first
-- day of the period the stay covers.
CREATE FUNCTION public.stall_rent_charge_date(target_assignment uuid, period_start date) RETURNS date
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT CASE
        WHEN today.day BETWEEN period_start AND public.stall_rent_period_end(period_start) THEN today.day
        ELSE GREATEST(period_start, stay.starts_on)
    END
    FROM public.booth_assignments AS stay
    CROSS JOIN (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date AS day FROM public.mall) AS today
    WHERE stay.id = target_assignment
$$;

-- Rent charged at the desk: a person chooses the stay and the period; the
-- database dates it and computes it. A period that has not started is refused.
CREATE FUNCTION public.stall_charge_rent(target_assignment uuid, period_start date) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    on_date date;
BEGIN
    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date INTO today FROM public.mall;
    IF period_start IS NULL OR period_start > today THEN
        RAISE EXCEPTION 'That month has not started yet.'
            USING ERRCODE = '23514';
    END IF;
    on_date := public.stall_rent_charge_date(target_assignment, period_start);
    IF on_date IS NULL THEN
        RAISE EXCEPTION 'a rent charge requires an assignment'
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_post_rent_charge(target_assignment, period_start, on_date);
END;
$$;

-- The rent book: one row for each stay in each rent period that touches the
-- days asked for, and one row for each empty booth with an asking rate.
CREATE FUNCTION public.stall_rent_book(from_date date, to_date date)
RETURNS TABLE(
    assignment_id uuid, booth_id uuid, booth_code text, booth_name text,
    vendor_id uuid, vendor_name text, starts_on date, ends_on date,
    period_start date, period_suffix text, quote_minor bigint,
    charge_journal uuid, charge_minor bigint, chargeable boolean, charge_date date, open_minor bigint
)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH today AS (
        SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date AS day, mall.booth_rentals_enabled AS renting
        FROM public.mall
    ), stays AS (
        SELECT stay.*, period.start::date AS period_start
        FROM public.booth_assignments AS stay
        CROSS JOIN LATERAL generate_series(
            public.stall_rent_period_start(GREATEST(from_date, stay.starts_on))::timestamp,
            public.stall_rent_period_start(LEAST(to_date, COALESCE(stay.ends_on, to_date)))::timestamp,
            interval '1 month'
        ) AS period(start)
        WHERE stay.starts_on <= to_date
          AND stay.cancelled_on IS NULL
          AND (stay.ends_on IS NULL OR stay.ends_on >= from_date)
    ), priced AS (
        SELECT stays.*,
               public.stall_rent_charge_suffix(stays.period_start) AS suffix,
               CASE WHEN public.stall_assignment_rated(stays.id, stays.period_start)
                    THEN public.stall_rent_quote(stays.id, stays.period_start) END AS quote,
               public.stall_live_journal(
                   'rent-charge:' || stays.id::text || ':' || public.stall_rent_charge_suffix(stays.period_start)
               ) AS charged
        FROM stays
    )
    SELECT priced.id, booth.id, booth.code, booth.name, vendor.id, vendor.name, priced.starts_on, priced.ends_on,
           priced.period_start, priced.suffix, priced.quote,
           priced.charged, posted.debit_total_minor,
           (today.renting AND priced.quote IS NOT NULL AND priced.quote > 0 AND priced.charged IS NULL
               AND priced.period_start <= today.day),
           public.stall_rent_charge_date(priced.id, priced.period_start),
           public.stall_assignment_open_rent(priced.id)
    FROM priced
    CROSS JOIN today
    JOIN public.booths AS booth ON booth.id = priced.booth_id
    JOIN public.vendors AS vendor ON vendor.id = priced.vendor_id
    LEFT JOIN public.journals AS posted ON posted.id = priced.charged
    UNION ALL
    SELECT NULL, booth.id, booth.code, booth.name, NULL, NULL, NULL, NULL,
           public.stall_rent_period_start(from_date), public.stall_rent_charge_suffix(public.stall_rent_period_start(from_date)),
           rate.amount_minor, NULL, NULL, false, NULL, 0
    FROM public.booths AS booth
    JOIN public.booth_rent_rates AS rate ON rate.booth_id = booth.id
    WHERE NOT EXISTS (
        SELECT 1 FROM public.booth_assignments AS stay
        WHERE stay.booth_id = booth.id
          AND stay.cancelled_on IS NULL
          AND stay.starts_on <= to_date
          AND (stay.ends_on IS NULL OR stay.ends_on >= from_date)
    )
$$;

CREATE VIEW public.payout_missing_rent AS
 SELECT run.id AS run_id,
    assignment.vendor_id,
    assignment.booth_id,
    assignment.id AS assignment_id,
    (series.period_start)::date AS month_start,
    GREATEST((series.period_start)::date, assignment.starts_on) AS posting_date,
    public.stall_rent_quote(assignment.id, (series.period_start)::date) AS amount
   FROM ((public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
     JOIN public.booth_assignments assignment ON (((public.stall_pack_vendor_id() IS NULL) OR (assignment.vendor_id = public.stall_pack_vendor_id()))))
     JOIN LATERAL generate_series((public.stall_rent_period_start(assignment.starts_on))::timestamp without time zone, (public.stall_rent_period_start(LEAST(COALESCE(assignment.ends_on, run.posting_date), run.posting_date)))::timestamp without time zone, '1 mon'::interval) series(period_start) ON ((assignment.starts_on <= LEAST(COALESCE(assignment.ends_on, run.posting_date), run.posting_date))))
  WHERE (( SELECT mall.booth_rentals_enabled
           FROM public.mall) AND (assignment.cancelled_on IS NULL) AND public.stall_assignment_rated(assignment.id, (series.period_start)::date) AND (public.stall_live_journal(((('rent-charge:'::text || (assignment.id)::text) || ':'::text) || public.stall_rent_charge_suffix((series.period_start)::date))) IS NULL));

CREATE TABLE public.payout_run_journals (
    run_id uuid NOT NULL,
    journal_id uuid NOT NULL,
    role text NOT NULL,
    CONSTRAINT payout_run_journals_role_chk CHECK ((role = ANY (ARRAY['settlement'::text, 'disbursement'::text, 'rent_charge'::text, 'reversal'::text, 'clawback_apply'::text])))
);

CREATE TABLE public.sale_lines (
    journal_id uuid NOT NULL,
    line_no integer NOT NULL,
    item_id uuid NOT NULL,
    price_minor bigint NOT NULL,
    commission_minor bigint NOT NULL,
    tax_minor bigint NOT NULL,
    discount_minor bigint DEFAULT 0 NOT NULL,
    quantity integer DEFAULT 1 NOT NULL,
    offer_id uuid,
    store_discount_minor bigint DEFAULT 0 NOT NULL,
    CONSTRAINT sale_lines_commission_chk CHECK (((commission_minor >= 0) AND (commission_minor <= (price_minor * quantity)))),
    CONSTRAINT sale_lines_discount_chk CHECK (((discount_minor >= 0) AND (discount_minor <= (price_minor * quantity)))),
    CONSTRAINT sale_lines_no_chk CHECK ((line_no > 0)),
    CONSTRAINT sale_lines_price_chk CHECK ((price_minor > 0)),
    CONSTRAINT sale_lines_quantity_chk CHECK ((quantity > 0)),
    CONSTRAINT sale_lines_store_chk CHECK (((store_discount_minor >= 0) AND ((discount_minor + store_discount_minor) <= (price_minor * quantity)))),
    CONSTRAINT sale_lines_tax_chk CHECK ((tax_minor >= 0))
);

CREATE VIEW public.payout_pack_sales AS
 SELECT run.id AS run_id,
    item.vendor_id,
    journal.id AS journal_id,
    sale.line_no,
    sale.item_id,
    journal.posting_date AS sold_on,
    item.code AS item_code,
    item.description,
    sale.price_minor,
    sale.commission_minor,
    sale.tax_minor,
    sale.discount_minor,
    sale.quantity
   FROM (((public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
     JOIN public.journals journal ON (((journal.posting_date >= run.sales_from) AND (journal.posting_date <= run.sales_to) AND (journal.source_type = 'sale'::text) AND (NOT journal.is_reversal))))
     JOIN public.sale_lines sale ON ((sale.journal_id = journal.id)))
     JOIN public.items item ON ((item.id = sale.item_id)))
  WHERE ((NOT (EXISTS ( SELECT 1
           FROM public.payout_run_journals link
          WHERE ((link.run_id = run.id) AND (link.journal_id = journal.id))))) AND (journal.posting_key !~~ (('settlement:'::text || (run.id)::text) || ':%'::text)) AND (journal.posting_key !~~ (('disbursement:'::text || (run.id)::text) || ':%'::text)) AND ((public.stall_pack_vendor_id() IS NULL) OR (item.vendor_id = public.stall_pack_vendor_id())));

CREATE VIEW public.payout_pack AS
 WITH params AS (
         SELECT run.id AS run_id,
            run.sales_from,
            run.sales_to,
            run.rent_month,
            run.posting_date,
            vendor.id AS vendor_id,
            vendor.code,
            btrim(((vendor.first_name || ' '::text) || vendor.last_name)) AS name,
            vendor.payout_mode AS mode
           FROM (public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
             JOIN public.vendors vendor ON ((vendor.active AND ((public.stall_pack_vendor_id() IS NULL) OR (vendor.id = public.stall_pack_vendor_id())))))
        ), own AS (
         SELECT run.id AS run_id,
            journal.id AS journal_id
           FROM (public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
             JOIN public.journals journal ON (((journal.posting_key ~~ (('settlement:'::text || (run.id)::text) || ':%'::text)) OR (journal.posting_key ~~ (('disbursement:'::text || (run.id)::text) || ':%'::text)))))
        UNION
         SELECT link.run_id,
            link.journal_id
           FROM public.payout_run_journals link
        ), pay AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS brought_forward_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE (journal.posting_date >= params.sales_from)), (0)::numeric) AS movement_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'item_return'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS return_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'sale'::text) AND journal.is_reversal AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS void_minor,
            COALESCE(sum(line.debit_minor) FILTER (WHERE ((journal.source_type = 'sale'::text) AND (NOT journal.is_reversal) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS draw_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = ANY (ARRAY['check_disbursement'::text, 'cash_disbursement'::text, 'safe_disbursement'::text])) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS check_paid_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'settlement'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS settlement_applied_minor
           FROM (((params
             JOIN public.journal_lines line ON (((line.subledger_type = 'vendor'::text) AND (line.subledger_ref = (params.vendor_id)::text))))
             JOIN public.journals journal ON ((journal.id = line.journal_id)))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'vendor_payable'::text))))
          WHERE (NOT (EXISTS ( SELECT 1
                   FROM own
                  WHERE ((own.run_id = params.run_id) AND (own.journal_id = journal.id)))))
          GROUP BY params.run_id, params.vendor_id
        ), sale AS (
         SELECT payout_pack_sales.run_id,
            payout_pack_sales.vendor_id,
            COALESCE(sum((payout_pack_sales.price_minor * payout_pack_sales.quantity)), (0)::numeric) AS sales_minor,
            COALESCE(sum(payout_pack_sales.discount_minor), (0)::numeric) AS discount_minor,
            COALESCE(sum(payout_pack_sales.commission_minor), (0)::numeric) AS commission_minor,
            COALESCE(sum(payout_pack_sales.tax_minor), (0)::numeric) AS tax_minor
           FROM public.payout_pack_sales
          GROUP BY payout_pack_sales.run_id, payout_pack_sales.vendor_id
        ), rent_posted AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.debit_minor - line.credit_minor)), (0)::numeric) AS total_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'rent_charge'::text) AND (public.stall_rent_period_start(journal.posting_date) = params.rent_month))), (0)::numeric) AS month_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE ((journal.source_type = 'rent_payment'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS paid_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE ((journal.source_type = 'settlement'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS settlement_minor
           FROM (((params
             JOIN public.journal_lines line ON ((line.subledger_type = 'booth'::text)))
             JOIN public.journals journal ON ((journal.id = line.journal_id)))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'booth_rent_receivable'::text))))
          WHERE ((EXISTS ( SELECT 1
                   FROM public.booth_assignments assignment
                  WHERE ((assignment.vendor_id = params.vendor_id) AND (assignment.booth_id = (line.subledger_ref)::uuid) AND (assignment.assignment_range @> journal.posting_date)))) AND (NOT (EXISTS ( SELECT 1
                   FROM own
                  WHERE ((own.run_id = params.run_id) AND (own.journal_id = journal.id))))))
          GROUP BY params.run_id, params.vendor_id
        ), missing_month AS (
         SELECT payout_missing_rent.run_id,
            payout_missing_rent.vendor_id,
            payout_missing_rent.month_start,
            payout_missing_rent.posting_date,
            payout_missing_rent.amount
           FROM public.payout_missing_rent
        ), missing AS (
         SELECT missing_month.run_id,
            missing_month.vendor_id,
            COALESCE(sum(missing_month.amount), (0)::numeric) AS total_minor,
            COALESCE(sum(missing_month.amount) FILTER (WHERE (missing_month.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum(missing_month.amount) FILTER (WHERE (missing_month.month_start = params.rent_month)), (0)::numeric) AS month_minor
           FROM (missing_month
             JOIN params ON (((params.run_id = missing_month.run_id) AND (params.vendor_id = missing_month.vendor_id))))
          GROUP BY missing_month.run_id, missing_month.vendor_id
        ), own_rent AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.debit_minor - line.credit_minor)), (0)::numeric) AS total_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'rent_charge'::text) AND (public.stall_rent_period_start(journal.posting_date) = params.rent_month))), (0)::numeric) AS month_minor
           FROM ((((params
             JOIN public.payout_run_journals link ON (((link.run_id = params.run_id) AND (link.role = 'rent_charge'::text))))
             JOIN public.journals journal ON ((journal.id = link.journal_id)))
             JOIN public.journal_lines line ON (((line.journal_id = journal.id) AND (line.subledger_type = 'booth'::text))))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'booth_rent_receivable'::text))))
          WHERE (EXISTS ( SELECT 1
                   FROM public.booth_assignments assignment
                  WHERE ((assignment.vendor_id = params.vendor_id) AND (assignment.booth_id = (line.subledger_ref)::uuid) AND (assignment.assignment_range @> journal.posting_date))))
          GROUP BY params.run_id, params.vendor_id
        ), figures AS (
         SELECT params.run_id,
            params.vendor_id,
            params.code,
            params.name,
            params.mode,
            params.posting_date,
            COALESCE(sale.sales_minor, (0)::numeric) AS sales_minor,
            COALESCE(sale.commission_minor, (0)::numeric) AS commission_minor,
            COALESCE(sale.tax_minor, (0)::numeric) AS tax_minor,
            COALESCE(sale.discount_minor, (0)::numeric) AS discount_minor,
            COALESCE(pay.return_minor, (0)::numeric) AS return_minor,
            COALESCE(pay.void_minor, (0)::numeric) AS void_minor,
            COALESCE(pay.draw_minor, (0)::numeric) AS draw_minor,
            COALESCE(pay.check_paid_minor, (0)::numeric) AS check_paid_minor,
            COALESCE(pay.settlement_applied_minor, (0)::numeric) AS settlement_applied_minor,
            COALESCE(pay.brought_forward_minor, (0)::numeric) AS brought_forward_minor,
            (COALESCE(pay.brought_forward_minor, (0)::numeric) + COALESCE(pay.movement_minor, (0)::numeric)) AS carried_payable_minor,
            ((COALESCE(rent_posted.before_minor, (0)::numeric) + COALESCE(missing.before_minor, (0)::numeric)) + COALESCE(own_rent.before_minor, (0)::numeric)) AS rent_brought_forward_minor,
            ((COALESCE(rent_posted.month_minor, (0)::numeric) + COALESCE(missing.month_minor, (0)::numeric)) + COALESCE(own_rent.month_minor, (0)::numeric)) AS rent_minor,
            COALESCE(rent_posted.paid_minor, (0)::numeric) AS rent_paid_since_minor,
            COALESCE(rent_posted.settlement_minor, (0)::numeric) AS rent_settlement_minor,
            ((COALESCE(rent_posted.total_minor, (0)::numeric) + COALESCE(missing.total_minor, (0)::numeric)) + COALESCE(own_rent.total_minor, (0)::numeric)) AS rent_total_minor
           FROM (((((params
             LEFT JOIN pay ON (((pay.run_id = params.run_id) AND (pay.vendor_id = params.vendor_id))))
             LEFT JOIN sale ON (((sale.run_id = params.run_id) AND (sale.vendor_id = params.vendor_id))))
             LEFT JOIN rent_posted ON (((rent_posted.run_id = params.run_id) AND (rent_posted.vendor_id = params.vendor_id))))
             LEFT JOIN missing ON (((missing.run_id = params.run_id) AND (missing.vendor_id = params.vendor_id))))
             LEFT JOIN own_rent ON (((own_rent.run_id = params.run_id) AND (own_rent.vendor_id = params.vendor_id))))
        )
 SELECT figures.run_id,
    figures.vendor_id,
    figures.code,
    figures.name,
    COALESCE(spot.booth_code, ''::text) AS booth,
    figures.mode,
    figures.sales_minor,
    figures.commission_minor,
    figures.tax_minor,
    figures.discount_minor,
    figures.return_minor,
    figures.void_minor,
    figures.draw_minor,
    figures.check_paid_minor,
    figures.settlement_applied_minor,
    figures.rent_minor,
    ((((figures.rent_total_minor - figures.rent_brought_forward_minor) - figures.rent_minor) + figures.rent_paid_since_minor) + figures.rent_settlement_minor) AS rent_charged_minor,
    figures.rent_brought_forward_minor,
    figures.rent_paid_since_minor,
    ((figures.carried_payable_minor - figures.brought_forward_minor) - (((((((figures.sales_minor - figures.discount_minor) - figures.commission_minor) - figures.return_minor) - figures.void_minor) - figures.draw_minor) - figures.check_paid_minor) - figures.settlement_applied_minor)) AS adjustment_minor,
    figures.brought_forward_minor,
    figures.carried_payable_minor,
    figures.rent_total_minor AS carried_rent_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN LEAST(GREATEST(figures.carried_payable_minor, (0)::numeric), GREATEST(figures.rent_total_minor, (0)::numeric))
            ELSE (0)::numeric
        END AS settled_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.carried_payable_minor - figures.rent_total_minor), (0)::numeric)
            ELSE GREATEST(figures.carried_payable_minor, (0)::numeric)
        END AS check_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.rent_total_minor - figures.carried_payable_minor), (0)::numeric)
            ELSE GREATEST(figures.rent_total_minor, (0)::numeric)
        END AS owes_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN (figures.carried_payable_minor - figures.rent_total_minor)
            ELSE figures.carried_payable_minor
        END AS net_minor,
    figures.rent_brought_forward_minor AS prior,
    (((figures.rent_total_minor - figures.rent_brought_forward_minor) + figures.rent_paid_since_minor) + figures.rent_settlement_minor) AS charged,
    (figures.rent_paid_since_minor + figures.rent_settlement_minor) AS paid,
    figures.carried_payable_minor AS payable,
    figures.rent_total_minor AS rent,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.carried_payable_minor - figures.rent_total_minor), (0)::numeric)
            ELSE GREATEST(figures.carried_payable_minor, (0)::numeric)
        END AS "check",
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.rent_total_minor - figures.carried_payable_minor), (0)::numeric)
            ELSE GREATEST(figures.rent_total_minor, (0)::numeric)
        END AS owes,
    (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) AS rent_from_sales,
    spot.booth_id
   FROM ((figures
     CROSS JOIN public.mall mall_settings)
     LEFT JOIN LATERAL ( SELECT booth.id AS booth_id,
            booth.code AS booth_code
           FROM (public.booth_assignments assignment
             JOIN public.booths booth ON ((booth.id = assignment.booth_id)))
          WHERE ((assignment.vendor_id = figures.vendor_id) AND (assignment.assignment_range @> figures.posting_date))
          ORDER BY booth.code
         LIMIT 1) spot ON (true));

CREATE FUNCTION public.stall_payout_pack(target_run uuid, window_from date, window_to date, window_rent date, window_posting date) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
DECLARE
    preview_id uuid := '00000000-0000-0000-0000-000000000000';
BEGIN
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_from', window_from::text, true);
    PERFORM set_config('stall.pack_to', window_to::text, true);
    PERFORM set_config('stall.pack_rent', COALESCE(window_rent::text, ''), true);
    PERFORM set_config('stall.pack_posting', window_posting::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = COALESCE(target_run, preview_id);
    PERFORM set_config('stall.pack_from', '', true);
    PERFORM set_config('stall.pack_to', '', true);
    PERFORM set_config('stall.pack_rent', '', true);
    PERFORM set_config('stall.pack_posting', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_run', '', true);
END;
$$;

CREATE FUNCTION public.stall_payout_quote(target_vendor uuid, window_from date, window_to date, window_rent date, window_posting date) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
DECLARE
    preview_id uuid := '00000000-0000-0000-0000-000000000000';
BEGIN
    IF target_vendor IS NULL THEN
        RAISE EXCEPTION 'a payout quote needs a vendor'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', target_vendor::text, true);
    PERFORM set_config('stall.pack_from', window_from::text, true);
    PERFORM set_config('stall.pack_to', window_to::text, true);
    PERFORM set_config('stall.pack_rent', COALESCE(window_rent::text, ''), true);
    PERFORM set_config('stall.pack_posting', window_posting::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = preview_id
          AND vendor_id = target_vendor;
    PERFORM set_config('stall.pack_from', '', true);
    PERFORM set_config('stall.pack_to', '', true);
    PERFORM set_config('stall.pack_rent', '', true);
    PERFORM set_config('stall.pack_posting', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_run', '', true);
END;
$$;

CREATE FUNCTION public.stall_payout_run_quote(target_run uuid, target_vendor uuid) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF target_run IS NULL OR target_vendor IS NULL THEN
        RAISE EXCEPTION 'a payout run quote needs a run and a vendor'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.pack_run', target_run::text, true);
    PERFORM set_config('stall.pack_vendor', target_vendor::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = target_run
          AND vendor_id = target_vendor;
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
END;
$$;

CREATE FUNCTION public.stall_propose_markdowns(on_date date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    filed integer := 0;
    piece record;
    next_step uuid;
    original bigint;
    proposed bigint;
BEGIN
    IF on_date IS NULL THEN
        RAISE EXCEPTION 'a markdown needs a day'
            USING ERRCODE = '23514';
    END IF;

    FOR piece IN
        SELECT item.id
        FROM public.items AS item
        WHERE item.placement = 'consigned'
          AND item.quantity > 0
          AND item.held IS DISTINCT FROM true
    LOOP
        SELECT step.id
        INTO next_step
        FROM public.markdown_steps AS step
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.item_price_events AS prior
            WHERE prior.item_id = piece.id
              AND prior.step_id = step.id
        )
        AND NOT EXISTS (
            SELECT 1
            FROM public.markdown_proposals AS open_row
            WHERE open_row.item_id = piece.id
              AND open_row.step_id = step.id
              AND open_row.status = 'proposed'
        )
        ORDER BY step.days_on_floor
        LIMIT 1;

        IF next_step IS NULL THEN
            CONTINUE;
        END IF;

        IF EXISTS (
            SELECT 1
            FROM public.items AS aged
            JOIN public.markdown_steps AS step ON step.id = next_step
            WHERE aged.id = piece.id
              AND aged.intake_on + step.days_on_floor > on_date
        ) THEN
            CONTINUE;
        END IF;

        SELECT event.prior_minor INTO original
        FROM public.item_price_events AS event
        WHERE event.item_id = piece.id
        ORDER BY event.applied_on, event.id
        LIMIT 1;
        IF original IS NULL THEN
            SELECT price_minor INTO original FROM public.items WHERE id = piece.id;
        END IF;

        SELECT public.stall_half_up(original, 10000 - step.percent * 100)
        INTO proposed
        FROM public.markdown_steps AS step
        WHERE step.id = next_step;

        INSERT INTO public.markdown_proposals (item_id, step_id, proposed_minor, proposed_on)
        VALUES (piece.id, next_step, proposed, on_date);
        filed := filed + 1;
    END LOOP;

    RETURN filed;
END;
$$;

CREATE FUNCTION public.stall_quantity_deal(item uuid, units integer, tag bigint) RETURNS TABLE(picked_offer uuid, vendor_discount bigint, store_discount bigint)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_day date;
    vendor uuid;
    best_savings bigint := 0;
    best_rank integer := 4;
    best_offer uuid;
    best_funded text;
    row_offer uuid;
    row_funded text;
    row_kind text;
    row_threshold integer;
    row_deal bigint;
    row_rank integer;
    savings bigint;
    groups integer;
BEGIN
    IF units < 1 OR tag < 1 THEN
        RETURN;
    END IF;

    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO mall_day
    FROM public.mall;

    SELECT items.vendor_id INTO vendor
    FROM public.items AS items
    WHERE items.id = item;

    FOR row_offer, row_funded, row_kind, row_threshold, row_deal, row_rank IN
        SELECT offer.id, offer.funded_by, offer.kind, offer.threshold_qty, offer.deal_minor,
               CASE offer.scope WHEN 'item' THEN 1 WHEN 'vendor' THEN 2 ELSE 3 END
        FROM public.offers AS offer
        WHERE offer.starts_on <= mall_day
          AND (offer.ends_on IS NULL OR offer.ends_on >= mall_day)
          AND (
              (offer.scope = 'item' AND offer.scope_id = item)
              OR (offer.scope = 'vendor' AND offer.scope_id = vendor)
              OR offer.scope = 'store'
          )
    LOOP
        savings := 0;
        IF row_kind = 'bundle' THEN
            groups := units / row_threshold;
            IF groups >= 1 THEN
                savings := tag * units - (groups * row_deal + (units % row_threshold) * tag);
            END IF;
        ELSIF units >= row_threshold AND row_deal < tag THEN
            savings := units * (tag - row_deal);
        END IF;
        IF savings > best_savings
            OR (
                savings = best_savings
                AND savings > 0
                AND (row_rank < best_rank OR (row_rank = best_rank AND row_offer < best_offer))
            ) THEN
            best_savings := savings;
            best_rank := row_rank;
            best_offer := row_offer;
            best_funded := row_funded;
        END IF;
    END LOOP;

    IF best_savings < 1 OR best_offer IS NULL THEN
        RETURN;
    END IF;

    picked_offer := best_offer;
    vendor_discount := CASE WHEN best_funded = 'store' THEN 0 ELSE best_savings END;
    store_discount := CASE WHEN best_funded = 'store' THEN best_savings ELSE 0 END;
    RETURN NEXT;
END;
$$;

CREATE FUNCTION public.stall_refuse_booth_deposit_overdraw() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    held bigint;
    deposit_account uuid;
BEGIN
    SELECT role.account_id INTO deposit_account
    FROM public.chart_roles AS role
    WHERE role.role = 'booth_deposit_held';
    IF NEW.account_id IS DISTINCT FROM deposit_account THEN
        RETURN NEW;
    END IF;
    IF NOT (SELECT mall.booth_deposits_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'Booth deposits are turned off for this store.'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.subledger_type IS DISTINCT FROM 'assignment' OR NEW.subledger_ref IS NULL THEN
        RAISE EXCEPTION 'a booth deposit line names its booth assignment'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.booth_assignments WHERE id = NEW.subledger_ref::uuid) THEN
        RAISE EXCEPTION 'that booth assignment does not exist'
            USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0) INTO held
    FROM public.journal_lines AS line
    WHERE line.account_id = deposit_account
      AND line.subledger_type = 'assignment'
      AND line.subledger_ref = NEW.subledger_ref;
    IF held < 0 THEN
        RAISE EXCEPTION 'a release is larger than the deposit held'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_refuse_export_tie(from_date date, to_date date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    export_system text;
    delta bigint;
BEGIN
    FOREACH export_system IN ARRAY ARRAY['quickbooks', 'xero'] LOOP
        delta := public.stall_export_tie_delta(export_system, from_date, to_date);
        IF delta <> 0 THEN
            RAISE EXCEPTION 'the export does not tie to the books'
                USING ERRCODE = '23514';
        END IF;
    END LOOP;
END;
$$;

CREATE FUNCTION public.stall_refuse_report_drift(report_minor bigint, books_minor bigint) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF report_minor IS DISTINCT FROM books_minor THEN
        RAISE EXCEPTION 'a report disagrees with the books'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_refuse_role_drift(role_name text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    from_lines bigint;
    from_view bigint;
    normal text;
BEGIN
    SELECT account.normal_balance INTO normal
    FROM public.chart_roles AS role
    JOIN public.accounts AS account ON account.id = role.account_id
    WHERE role.role = role_name;
    SELECT COALESCE(sum(
        CASE normal
            WHEN 'debit' THEN line.debit_minor - line.credit_minor
            ELSE line.credit_minor - line.debit_minor
        END
    ), 0) INTO from_lines
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE role.role = role_name;
    SELECT COALESCE(sum(balance.balance_minor), 0) INTO from_view
    FROM public.account_balances AS balance
    JOIN public.chart_roles AS role ON role.account_id = balance.account_id
    WHERE role.role = role_name;
    PERFORM public.stall_refuse_report_drift(from_lines, from_view);
END;
$$;

CREATE FUNCTION public.stall_refuse_tax_drift(starts_on date, ends_on date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    sheet_minor bigint;
    books_minor bigint;
BEGIN
    SELECT COALESCE(sum(row.tax_minor), 0) INTO sheet_minor
    FROM public.stall_sales_tax_sheet(starts_on, ends_on) AS row
    WHERE row.section IN ('taxable', 'exempt', 'return', 'void');
    books_minor := public.stall_sales_tax_collected(starts_on, ends_on);
    PERFORM public.stall_refuse_tax_pair(sheet_minor, books_minor);
END;
$$;

CREATE FUNCTION public.stall_refuse_tax_pair(sheet_minor bigint, books_minor bigint) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF sheet_minor IS DISTINCT FROM books_minor THEN
        RAISE EXCEPTION 'sales tax disagrees with the books'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_refuse_ticket_discount(ticket uuid, kind text, value bigint) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_price bigint;
    line_item uuid;
    line_off bigint;
    offer_off bigint;
    store_off bigint;
    share bigint;
    items integer;
BEGIN
    IF kind IS NULL THEN
        RETURN;
    END IF;
    SELECT count(*)::integer INTO items FROM public.ticket_lines WHERE ticket_id = ticket;
    IF items = 0 THEN
        RAISE EXCEPTION 'a ticket needs an item'
            USING ERRCODE = '23514';
    END IF;
    FOR line_item, line_price, line_off, offer_off, store_off IN
        SELECT line.item_id,
               line.price_minor * line.quantity,
               line.line_discount_minor,
               line.offer_discount_minor,
               line.store_discount_minor
        FROM public.ticket_lines AS line
        WHERE line.ticket_id = ticket
        ORDER BY line.line_no
    LOOP
        share := public.stall_line_discount(ticket, line_item, kind, value);
        IF share < 0 OR line_off + offer_off + store_off + share > line_price THEN
            RAISE EXCEPTION 'the discount is more than the price'
                USING ERRCODE = '23514';
        END IF;
    END LOOP;
END;
$$;

CREATE FUNCTION public.stall_register_expected_cash(target_session uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT session.opening_cash_minor + COALESCE((
        SELECT sum(line.debit_minor - line.credit_minor)
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        JOIN public.register_session_posts AS post ON post.journal_id = line.journal_id
        JOIN public.journals AS journal ON journal.id = line.journal_id
        WHERE post.session_id = session.id
          AND role.role = 'cash'
          AND journal.source_type <> 'register_variance'
    ), 0)
    FROM public.register_sessions AS session
    WHERE session.id = target_session;
$$;

CREATE FUNCTION public.stall_reject_assignment_rent_rate_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'an assignment rent rate cannot change'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_assignment_rent_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = 'booth_rent_receivable'
          AND line.subledger_type = 'assignment'
          AND line.subledger_ref = OLD.assignment_id::text
    ) THEN
        RAISE EXCEPTION 'an assignment rent cannot change after rent is posted'
            USING ERRCODE = '23514';
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_assignment_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF EXISTS (
            SELECT 1
            FROM public.journal_lines AS line
            WHERE line.subledger_type = 'assignment'
              AND line.subledger_ref = OLD.id::text
        ) THEN
            RAISE EXCEPTION 'an assignment delete cannot uncover rent already posted'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;

    IF NEW.booth_id IS DISTINCT FROM OLD.booth_id
        OR NEW.vendor_id IS DISTINCT FROM OLD.vendor_id
        OR NEW.starts_on IS DISTINCT FROM OLD.starts_on THEN
        RAISE EXCEPTION 'a booth assignment identity cannot be rewritten'
            USING ERRCODE = '23514';
    END IF;

    -- An end date never leaves a charged rent period outside the stay.
    IF NEW.ends_on IS DISTINCT FROM OLD.ends_on AND EXISTS (
        SELECT 1
        FROM public.journals AS posted
        WHERE posted.source_type = 'rent_charge'
          AND NOT posted.is_reversal
          AND posted.posting_key LIKE 'rent-charge:' || OLD.id::text || ':%'
          AND NOT EXISTS (SELECT 1 FROM public.journals AS reversal WHERE reversal.reverses_journal_id = posted.id)
          AND public.stall_rent_period_of(substring(posted.posting_key FROM '^rent-charge:[0-9a-f-]{36}:(.+)$'))
              > COALESCE(NEW.ends_on, 'infinity'::date)
    ) THEN
        RAISE EXCEPTION 'an assignment end cannot uncover rent already posted'
            USING ERRCODE = '23514';
    END IF;

    IF OLD.ends_on IS NOT NULL AND NEW.ends_on IS DISTINCT FROM OLD.ends_on THEN
        RAISE EXCEPTION 'a booth assignment end date is frozen once set'
            USING ERRCODE = '23514';
    END IF;

    -- A reservation is cancelled once, before it starts, with nothing charged.
    IF NEW.cancelled_on IS DISTINCT FROM OLD.cancelled_on THEN
        IF OLD.cancelled_on IS NOT NULL OR NEW.cancelled_on IS NULL OR NEW.cancelled_on >= OLD.starts_on
           OR EXISTS (
               SELECT 1 FROM public.journal_lines AS line
               JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
               WHERE line.subledger_type = 'assignment' AND line.subledger_ref = OLD.id::text
           ) THEN
            RAISE EXCEPTION 'only a reservation that has not started can be cancelled, once'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_audit_write() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'an audit row cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.stall_reject_booth_place() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    default_width integer;
    default_depth integer;
    floor_width integer;
    floor_depth integer;
BEGIN
    IF NEW.x_ft IS NULL THEN
        NEW.floor_id := NULL;
    ELSIF NEW.floor_id IS NULL THEN
        SELECT id INTO NEW.floor_id
        FROM public.map_floors
        ORDER BY sort_order, lower(name)
        LIMIT 1;
        IF NEW.floor_id IS NULL THEN
            RAISE EXCEPTION 'the mall has no floor'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    SELECT booth_width_ft, booth_depth_ft, floor_width_ft, floor_depth_ft
    INTO default_width, default_depth, floor_width, floor_depth
    FROM public.mall
    FOR UPDATE;
    PERFORM public.stall_assert_booth_on_floor(
        NEW.id, NEW.floor_id, NEW.x_ft, NEW.z_ft, NEW.width_ft, NEW.depth_ft,
        default_width, default_depth, floor_width, floor_depth
    );
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_buy_of_store_use() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.store_uses
        WHERE journal_id = NEW.journal_id OR item_id = NEW.item_id
    ) THEN
        RAISE EXCEPTION 'a use is not inventory'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_chart_account_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.chart_roles WHERE account_id = OLD.id) THEN
        IF NEW.code IS DISTINCT FROM OLD.code
            OR NEW.account_type IS DISTINCT FROM OLD.account_type
            OR NEW.normal_balance IS DISTINCT FROM OLD.normal_balance
            OR NEW.is_postable IS DISTINCT FROM OLD.is_postable
            OR NEW.is_control IS DISTINCT FROM OLD.is_control
            OR NEW.subledger_type IS DISTINCT FROM OLD.subledger_type
            OR NEW.book_id IS DISTINCT FROM OLD.book_id THEN
            RAISE EXCEPTION 'a chart account cannot change its posting identity'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_chart_account_delete() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.chart_roles WHERE account_id = OLD.id) THEN
        RAISE EXCEPTION 'a chart account cannot be deleted'
            USING ERRCODE = '23514';
    END IF;
    RETURN OLD;
END;
$$;

CREATE FUNCTION public.stall_reject_chart_role_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a chart role cannot be changed or removed'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_close_with_open_ticket() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP <> 'UPDATE' OR OLD.closed_at IS NOT NULL OR NEW.closed_at IS NULL THEN
        RETURN NEW;
    END IF;

    DELETE FROM public.tickets AS ticket
    WHERE ticket.session_id = NEW.id
      AND ticket.status = 'open'
      AND NOT EXISTS (
          SELECT 1
          FROM public.ticket_lines AS line
          WHERE line.ticket_id = ticket.id
      );

    IF EXISTS (
        SELECT 1
        FROM public.tickets AS ticket
        WHERE ticket.session_id = NEW.id
          AND ticket.status = 'open'
    ) THEN
        RAISE EXCEPTION 'close is refused while a ticket is open'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_closed_payout_window() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.is_reversal THEN
        RETURN NULL;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.payout_runs AS run
        WHERE run.kind = 'batch'
          AND run.reverses_run_id IS NULL
          AND run.status IN ('settled', 'paid')
          AND NEW.posting_date BETWEEN run.sales_from AND run.sales_to
    ) AND NOT EXISTS (
        SELECT 1
        FROM public.payout_runs AS open_run
        WHERE open_run.kind = 'batch'
          AND open_run.reverses_run_id IS NULL
          AND open_run.status = 'draft'
          AND NEW.posting_date BETWEEN open_run.sales_from AND open_run.sales_to
    ) THEN
        RAISE EXCEPTION 'a settled payout window refuses a journal'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_reject_control_source() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    chart_role text;
    journal_source text;
BEGIN
    SELECT role.role INTO chart_role
    FROM public.chart_roles AS role
    WHERE role.account_id = NEW.account_id;

    IF chart_role IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT source_type INTO journal_source
    FROM public.journals
    WHERE id = NEW.journal_id;

    IF journal_source = 'opening' THEN
        RETURN NEW;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.chart_source_rules AS rule
        WHERE rule.role = chart_role
          AND rule.source_type = journal_source
    ) THEN
        RETURN NEW;
    END IF;

    IF chart_role IN ('vendor_payable', 'booth_rent_receivable', 'vendor_receivable') THEN
        RAISE EXCEPTION 'a control account line must come from a listed source type'
            USING ERRCODE = '23514';
    END IF;

    RAISE EXCEPTION 'a chart account line must come from a listed source type'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_duplicate_disbursement_check() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    source text;
BEGIN
    SELECT journal.source_type INTO source
    FROM public.journals AS journal
    WHERE journal.id = NEW.journal_id;

    IF source = 'check_disbursement' THEN
        IF EXISTS (
            SELECT 1
            FROM public.register_checks AS existing
            JOIN public.journals AS journal ON journal.id = existing.journal_id
            WHERE existing.check_number = NEW.check_number
              AND existing.journal_id <> NEW.journal_id
              AND journal.source_type = 'check_disbursement'
              AND NOT EXISTS (
                  SELECT 1 FROM public.journals AS reversal
                  WHERE reversal.reverses_journal_id = journal.id
              )
        ) THEN
            RAISE EXCEPTION 'a disbursement check number is unique'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;

    IF source IS DISTINCT FROM 'rent_payment' THEN
        RETURN NEW;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.register_checks AS existing
        JOIN public.journals AS journal ON journal.id = existing.journal_id
        JOIN public.journal_lines AS line
          ON line.journal_id = journal.id
         AND line.subledger_type = 'assignment'
        JOIN public.chart_roles AS role
          ON role.account_id = line.account_id
         AND role.role = 'booth_rent_receivable'
        JOIN public.booth_assignments AS assignment
          ON assignment.id::text = line.subledger_ref
        WHERE existing.check_number = NEW.check_number
          AND existing.journal_id <> NEW.journal_id
          AND journal.source_type = 'rent_payment'
          AND NOT EXISTS (
              SELECT 1 FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = journal.id
          )
          AND assignment.vendor_id = (
              SELECT covering.vendor_id
              FROM public.journals AS receipt
              JOIN public.journal_lines AS credit
                ON credit.journal_id = receipt.id
               AND credit.subledger_type = 'assignment'
              JOIN public.chart_roles AS credit_role
                ON credit_role.account_id = credit.account_id
               AND credit_role.role = 'booth_rent_receivable'
              JOIN public.booth_assignments AS covering
                ON covering.id::text = credit.subledger_ref
              WHERE receipt.id = NEW.journal_id
              LIMIT 1
          )
    ) THEN
        RAISE EXCEPTION 'a received check number is unique for that vendor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_duplicate_opening() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    live_opening integer;
    other_journal integer;
BEGIN
    IF NEW.posting_key <> 'opening' THEN
        RETURN NEW;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.book_id::text || chr(31) || NEW.posting_key, 0));

    SELECT count(*) INTO live_opening
    FROM public.journals AS prior
    WHERE prior.book_id = NEW.book_id
      AND prior.posting_key = 'opening'
      AND NOT EXISTS (
          SELECT 1
          FROM public.journals AS reversal
          WHERE reversal.reverses_journal_id = prior.id
      );

    IF live_opening > 0 THEN
        RAISE EXCEPTION 'duplicate key value violates unique constraint "journals_book_key"'
            USING ERRCODE = '23505';
    END IF;

    SELECT count(*) INTO other_journal
    FROM public.journals AS other
    WHERE other.book_id = NEW.book_id
      AND other.posting_key <> 'opening'
      AND NOT EXISTS (
          SELECT 1
          FROM public.journals AS opened
          WHERE opened.id = other.reverses_journal_id
            AND opened.book_id = NEW.book_id
            AND opened.posting_key = 'opening'
      );

    IF other_journal > 0 THEN
        RAISE EXCEPTION 'duplicate key value violates unique constraint "journals_book_key"'
            USING ERRCODE = '23505';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_earlier_open_period(book uuid, period_start date) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    PERFORM 1
    FROM public.accounting_periods
    WHERE book_id = book
      AND starts_on < period_start
      AND status = 'open'
    ORDER BY starts_on
    FOR UPDATE;

    IF FOUND THEN
        RAISE EXCEPTION 'an earlier period is still open'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_reject_floor_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    placed record;
BEGIN
    PERFORM 1
    FROM public.mall
    FOR UPDATE;
    FOR placed IN
        SELECT id, floor_id, x_ft, z_ft, width_ft, depth_ft
        FROM public.booths
        WHERE x_ft IS NOT NULL
    LOOP
        PERFORM public.stall_assert_booth_on_floor(
            placed.id, placed.floor_id, placed.x_ft, placed.z_ft, placed.width_ft, placed.depth_ft,
            NEW.booth_width_ft, NEW.booth_depth_ft, NEW.floor_width_ft, NEW.floor_depth_ft
        );
    END LOOP;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_last_register() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF (SELECT count(*) FROM public.registers) <= 1 THEN
        RAISE EXCEPTION 'the last register cannot be deleted'
            USING ERRCODE = '23514';
    END IF;
    RETURN OLD;
END;
$$;

CREATE FUNCTION public.stall_reject_live_posting_key() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.posting_key = 'opening' THEN
        RETURN NEW;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.book_id::text || chr(31) || NEW.posting_key, 0));

    IF EXISTS (
        SELECT 1
        FROM public.journals AS prior
        WHERE prior.book_id = NEW.book_id
          AND prior.posting_key = NEW.posting_key
          AND NOT EXISTS (
              SELECT 1 FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = prior.id
          )
    ) THEN
        RAISE EXCEPTION 'duplicate key value violates unique constraint "journals_book_key"'
            USING ERRCODE = '23505';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_map_floor_delete() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF (SELECT count(*) FROM public.map_floors) <= 1 THEN
        RAISE EXCEPTION 'the mall keeps at least one floor'
            USING ERRCODE = '25006';
    END IF;
    IF EXISTS (SELECT 1 FROM public.booths WHERE floor_id = OLD.id) THEN
        RAISE EXCEPTION 'take booths off this floor before removing it'
            USING ERRCODE = '23503';
    END IF;
    RETURN OLD;
END;
$$;

CREATE FUNCTION public.stall_reject_map_floor_insert() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF (SELECT count(*) FROM public.map_floors) >= 20 THEN
        RAISE EXCEPTION 'a mall keeps at most 20 floors'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_missed_sale_write() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a missed sale cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.stall_reject_payout_rent_month() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.rent_month IS NOT DISTINCT FROM OLD.rent_month THEN
        RETURN NEW;
    END IF;
    IF NEW.rent_month IS NOT NULL AND NEW.rent_month IS DISTINCT FROM public.stall_rent_period_start(NEW.rent_month) THEN
        RAISE EXCEPTION 'a payout rent month is the start of a rent period'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_period_before_closed() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    PERFORM 1
    FROM public.ledger_books
    WHERE id = NEW.book_id
    FOR UPDATE;

    IF EXISTS (
        SELECT 1
        FROM public.accounting_periods
        WHERE book_id = NEW.book_id
          AND status = 'closed'
          AND starts_on > NEW.starts_on
    ) THEN
        RAISE EXCEPTION 'a period cannot start before a closed period'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_posted_run_line() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    run_status text;
BEGIN
    SELECT status INTO run_status FROM public.payout_runs
    WHERE id = COALESCE(NEW.run_id, OLD.run_id);
    IF TG_OP = 'DELETE' THEN
        IF run_status <> 'draft' THEN
            RAISE EXCEPTION 'a settled payout run report cannot change'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;
    IF run_status = 'draft' OR run_status IS NULL THEN
        RETURN NEW;
    END IF;
    IF (NEW.sales_minor, NEW.discount_minor, NEW.commission_minor, NEW.tax_minor,
        NEW.return_minor, NEW.void_minor, NEW.draw_minor, NEW.check_paid_minor,
        NEW.settlement_applied_minor, NEW.rent_minor, NEW.rent_charged_minor,
        NEW.rent_brought_forward_minor, NEW.rent_paid_since_minor,
        NEW.adjustment_minor, NEW.brought_forward_minor, NEW.carried_payable_minor,
        NEW.carried_rent_minor, NEW.settled_minor, NEW.check_minor, NEW.owes_minor,
        NEW.net_minor, NEW.settlement_journal_id, NEW.mode, NEW.vendor_id, NEW.run_id)
       IS DISTINCT FROM
       (OLD.sales_minor, OLD.discount_minor, OLD.commission_minor, OLD.tax_minor,
        OLD.return_minor, OLD.void_minor, OLD.draw_minor, OLD.check_paid_minor,
        OLD.settlement_applied_minor, OLD.rent_minor, OLD.rent_charged_minor,
        OLD.rent_brought_forward_minor, OLD.rent_paid_since_minor,
        OLD.adjustment_minor, OLD.brought_forward_minor, OLD.carried_payable_minor,
        OLD.carried_rent_minor, OLD.settled_minor, OLD.check_minor, OLD.owes_minor,
        OLD.net_minor, OLD.settlement_journal_id, OLD.mode, OLD.vendor_id, OLD.run_id)
    THEN
        RAISE EXCEPTION 'a settled payout run money line cannot change'
            USING ERRCODE = '23514';
    END IF;
    IF OLD.check_number IS NOT NULL AND NEW.check_number IS DISTINCT FROM OLD.check_number THEN
        RAISE EXCEPTION 'a check number is written once'
            USING ERRCODE = '23514';
    END IF;
    IF OLD.disbursement_journal_id IS NOT NULL
       AND NEW.disbursement_journal_id IS DISTINCT FROM OLD.disbursement_journal_id THEN
        RAISE EXCEPTION 'a disbursement journal is written once'
            USING ERRCODE = '23514';
    END IF;
    IF run_status = 'paid'
       AND OLD.check_number IS NULL
       AND NEW.check_number IS NOT NULL
       AND NEW.disbursement_journal_id IS NOT DISTINCT FROM OLD.disbursement_journal_id THEN
        RETURN NEW;
    END IF;
    IF run_status <> 'settled'
       AND (NEW.check_number IS DISTINCT FROM OLD.check_number
            OR NEW.disbursement_journal_id IS DISTINCT FROM OLD.disbursement_journal_id) THEN
        RAISE EXCEPTION 'a check is written only while the run is settled'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_posted_run_sale() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    run_status text;
BEGIN
    SELECT status INTO run_status FROM public.payout_runs
    WHERE id = COALESCE(NEW.run_id, OLD.run_id);
    IF TG_OP = 'DELETE' THEN
        IF run_status <> 'draft' THEN
            RAISE EXCEPTION 'a settled payout run sale row cannot change'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;
    IF run_status = 'draft' OR run_status IS NULL THEN
        RETURN NEW;
    END IF;
    IF (NEW.run_id, NEW.vendor_id, NEW.journal_id, NEW.line_no, NEW.item_id, NEW.sold_on,
        NEW.item_code, NEW.description, NEW.price_minor, NEW.commission_minor,
        NEW.tax_minor, NEW.discount_minor, NEW.quantity)
       IS DISTINCT FROM
       (OLD.run_id, OLD.vendor_id, OLD.journal_id, OLD.line_no, OLD.item_id, OLD.sold_on,
        OLD.item_code, OLD.description, OLD.price_minor, OLD.commission_minor,
        OLD.tax_minor, OLD.discount_minor, OLD.quantity)
    THEN
        RAISE EXCEPTION 'a settled payout run sale row cannot change'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_referenced_party_delete() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_TABLE_NAME = 'vendors' AND EXISTS (
        SELECT 1
        FROM public.journal_lines
        WHERE subledger_type = 'vendor'
          AND subledger_ref = OLD.id::text
    ) THEN
        RAISE EXCEPTION 'a vendor referenced by a journal line cannot be deleted'
            USING ERRCODE = '23514';
    END IF;

    IF TG_TABLE_NAME = 'booths' AND EXISTS (
        SELECT 1 FROM public.booth_assignments WHERE booth_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'a booth with an assignment cannot be deleted'
            USING ERRCODE = '23514';
    END IF;

    IF TG_TABLE_NAME = 'booths' AND EXISTS (
        SELECT 1 FROM public.booth_rent_rates WHERE booth_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'a booth with a rent rate cannot be deleted'
            USING ERRCODE = '23514';
    END IF;
    RETURN OLD;
END;
$$;

CREATE FUNCTION public.stall_reject_register_check() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a check number cannot be deleted'
            USING ERRCODE = '23514';
    END IF;
    RAISE EXCEPTION 'a check number cannot be changed'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_rent_policy() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.rent_cycle_day IS DISTINCT FROM OLD.rent_cycle_day AND EXISTS (
        SELECT 1
        FROM public.journals AS posted
        WHERE posted.source_type = 'rent_charge'
          AND NOT posted.is_reversal
          AND NOT EXISTS (
              SELECT 1
              FROM public.journals AS reversal
              WHERE reversal.reverses_journal_id = posted.id
          )
    ) THEN
        RAISE EXCEPTION 'the rent cycle day cannot change after a rent charge is posted'
            USING ERRCODE = '23514';
    END IF;

    IF OLD.booth_rentals_enabled AND NOT NEW.booth_rentals_enabled AND EXISTS (
        SELECT 1
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = 'booth_rent_receivable'
          AND line.subledger_type = 'assignment'
        GROUP BY line.subledger_ref
        HAVING sum(line.debit_minor - line.credit_minor) > 0
    ) THEN
        RAISE EXCEPTION 'booth rentals stay on while a booth still owes rent'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_run_journal_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a payout run journal cannot change'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_run_status() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.status <> 'draft' THEN
            RAISE EXCEPTION 'a payout run leaves draft only through settle'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;
    IF OLD.status = 'reversed' THEN
        RAISE EXCEPTION 'a reversed payout run cannot change'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
        (OLD.status = 'draft' AND NEW.status = 'settled')
        OR (OLD.status = 'settled' AND NEW.status = 'paid')
        OR (OLD.status IN ('settled', 'paid') AND NEW.status = 'reversed')
    ) THEN
        RAISE EXCEPTION 'a payout run status cannot skip'
            USING ERRCODE = '23514';
    END IF;
    IF OLD.status <> 'draft' AND (
        NEW.sales_from IS DISTINCT FROM OLD.sales_from
        OR NEW.sales_to IS DISTINCT FROM OLD.sales_to
        OR NEW.rent_month IS DISTINCT FROM OLD.rent_month
        OR NEW.tender IS DISTINCT FROM OLD.tender
        OR NEW.kind IS DISTINCT FROM OLD.kind
        OR NEW.book_id IS DISTINCT FROM OLD.book_id
        OR NEW.run_no IS DISTINCT FROM OLD.run_no
    ) THEN
        RAISE EXCEPTION 'a settled payout run window cannot change'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_second_book() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'the mall has one book'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_second_vendor_memo() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.is_reversal IS DISTINCT FROM true
        OR NEW.source_type <> 'vendor_memo'
        OR NEW.reverses_journal_id IS NULL THEN
        RETURN NEW;
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.journals AS other
        WHERE other.reverses_journal_id = NEW.reverses_journal_id
          AND other.is_reversal = true
          AND other.id <> NEW.id
    ) THEN
        RAISE EXCEPTION 'a second void is refused'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_session_post() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    source text;
    open_session uuid;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a register session post cannot be deleted'
            USING ERRCODE = '23514';
    END IF;
    IF TG_OP = 'UPDATE' THEN
        RAISE EXCEPTION 'a register session post cannot be changed'
            USING ERRCODE = '23514';
    END IF;

    SELECT source_type INTO source
    FROM public.journals
    WHERE id = NEW.journal_id;

    IF source IS NULL OR source NOT IN (
        'sale',
        'item_return',
        'rent_payment',
        'cash_disbursement',
        'gift_certificate_issue',
        'gift_card_issue',
        'store_credit_issue',
        'cash_drop',
        'register_variance',
        'layaway_deposit',
        'layaway_refund',
        'booth_deposit',
        'rent_advance',
        'unclaimed_payout'
    ) THEN
        RAISE EXCEPTION 'a drawer journal needs an open register'
            USING ERRCODE = '23514';
    END IF;

    SELECT id INTO open_session
    FROM public.register_sessions
    WHERE id = NEW.session_id
      AND closed_at IS NULL;

    IF open_session IS NULL THEN
        RAISE EXCEPTION 'a drawer journal needs an open register'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_session_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE
    counts jsonb;
    expected text[] := ARRAY['10000', '5000', '2000', '1000', '500', '100', '25', '10', '5', '1'];
    bill text;
    qty bigint;
    total bigint;
    stored bigint;
    message text;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'a register session cannot be deleted'
            USING ERRCODE = '23514';
    END IF;

    IF TG_OP = 'INSERT' AND (
        NEW.closed_at IS NOT NULL
        OR NEW.closing_counts IS NOT NULL
        OR NEW.counted_cash_minor IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'a session opens before it closes'
            USING ERRCODE = '23514';
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF OLD.closed_at IS NOT NULL THEN
            RAISE EXCEPTION 'a closed session cannot be changed'
                USING ERRCODE = '23514';
        END IF;
        IF NEW.id IS DISTINCT FROM OLD.id
            OR NEW.register_id IS DISTINCT FROM OLD.register_id
            OR NEW.cashier IS DISTINCT FROM OLD.cashier
            OR NEW.opened_at IS DISTINCT FROM OLD.opened_at
            OR NEW.opening_counts IS DISTINCT FROM OLD.opening_counts
            OR NEW.opening_cash_minor IS DISTINCT FROM OLD.opening_cash_minor THEN
            RAISE EXCEPTION 'an opening count cannot be changed'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF TG_OP = 'INSERT' THEN
        counts := NEW.opening_counts;
        stored := NEW.opening_cash_minor;
        message := 'opening cash is the bill and coin count';
    ELSE
        counts := NEW.closing_counts;
        stored := NEW.counted_cash_minor;
        message := 'counted cash is the bill and coin count';
    END IF;

    total := 0;
    IF counts IS NULL OR jsonb_typeof(counts) <> 'object' OR (
        SELECT count(*) FROM jsonb_object_keys(counts)
    ) <> 10 THEN
        RAISE EXCEPTION '%', message
            USING ERRCODE = '23514';
    END IF;
    FOREACH bill IN ARRAY expected LOOP
        IF NOT counts ? bill
            OR jsonb_typeof(counts -> bill) <> 'number'
            OR (counts ->> bill) !~ '^[0-9]+$' THEN
            RAISE EXCEPTION '%', message
                USING ERRCODE = '23514';
        END IF;
        qty := (counts ->> bill)::bigint;
        total := total + (qty * bill::bigint);
    END LOOP;
    IF stored IS DISTINCT FROM total THEN
        RAISE EXCEPTION '%', message
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$_$;

CREATE FUNCTION public.stall_reject_store_use_write() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a store use cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.stall_reject_stored_value_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF EXISTS (
            SELECT 1
            FROM public.journal_lines
            WHERE subledger_type = OLD.kind
              AND subledger_ref = OLD.id::text
        ) THEN
            RAISE EXCEPTION 'a stored value referenced by a journal line cannot be deleted'
                USING ERRCODE = '23514';
        END IF;
        RETURN OLD;
    END IF;

    RAISE EXCEPTION 'a stored value number cannot be changed'
        USING ERRCODE = '23514';
END;
$$;

CREATE FUNCTION public.stall_reject_unknown_subledger() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    line_role text;
BEGIN
    SELECT role.role INTO line_role
    FROM public.chart_roles AS role
    WHERE role.account_id = NEW.account_id;

    -- Rent and deposits belong to one stay: one vendor, one booth, one date range.
    IF line_role IN ('booth_rent_receivable', 'booth_deposit_held', 'rent_paid_in_advance')
       AND NEW.subledger_type IS DISTINCT FROM 'assignment' THEN
        RAISE EXCEPTION 'a rent or deposit line names its booth assignment'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.subledger_type = 'vendor' THEN
        PERFORM 1
        FROM public.vendors
        WHERE id = NEW.subledger_ref::uuid
        FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'vendor payable subledger ref must be a vendor id'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.subledger_type = 'assignment' THEN
        IF line_role IS NULL OR line_role NOT IN ('booth_rent_receivable', 'booth_deposit_held', 'rent_paid_in_advance') THEN
            RAISE EXCEPTION 'only rent and deposit lines name a booth assignment'
                USING ERRCODE = '23514';
        END IF;
        PERFORM 1
        FROM public.booth_assignments
        WHERE id = NEW.subledger_ref::uuid
        FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'a rent or deposit line must name a booth assignment'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.subledger_type IN ('gift_certificate', 'gift_card', 'store_credit') THEN
        PERFORM 1
        FROM public.stored_values
        WHERE id = NEW.subledger_ref::uuid
          AND kind = NEW.subledger_type
        FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'stored value subledger ref must be that kind of number'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.subledger_type = 'ticket' THEN
        -- A layaway deposit names its ticket; stall_assert_layaway checks that ticket.
        NULL;
    ELSIF NEW.subledger_type IS NOT NULL THEN
        RAISE EXCEPTION 'that subledger type is not one the books keep'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_vendor_letter() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a letter cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.stall_reject_vendor_memo_write() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a vendor memo cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE FUNCTION public.stall_rent_cycle_day() RETURNS integer
    LANGUAGE sql STABLE
    AS $$
    SELECT rent_cycle_day FROM public.mall
$$;

CREATE FUNCTION public.stall_report_donated(starts_on date, ends_on date) RETURNS TABLE(posted_on date, code text, description text, quantity bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT disposition.posted_on,
           item.code,
           item.description,
           item.quantity::bigint
    FROM public.item_dispositions AS disposition
    JOIN public.items AS item ON item.id = disposition.item_id
    WHERE disposition.kind = 'donate'
      AND disposition.posted_on >= starts_on
      AND disposition.posted_on <= ends_on
    ORDER BY disposition.posted_on, lower(item.code), item.code;
$$;

CREATE FUNCTION public.stall_report_expiring() RETURNS TABLE(code text, description text, vendor text, expires_on date, quantity bigint, price_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT item.code,
           item.description,
           COALESCE(vendor.name, vendor.code, ''),
           item.expires_on,
           item.quantity::bigint,
           item.price_minor
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    CROSS JOIN public.mall
    WHERE item.placement = 'consigned'
      AND item.quantity > 0
      AND item.expires_on IS NOT NULL
      AND item.expires_on <= ((clock_timestamp() AT TIME ZONE mall.time_zone)::date + 14)
      AND NOT EXISTS (SELECT 1 FROM public.item_dispositions AS disposition WHERE disposition.item_id = item.id)
      AND NOT EXISTS (SELECT 1 FROM public.item_buys AS buy WHERE buy.item_id = item.id)
    ORDER BY item.expires_on, lower(item.code), item.code;
$$;

CREATE FUNCTION public.stall_report_payouts(starts_on date, ends_on date) RETURNS TABLE(paid_on date, vendor text, amount_minor bigint, kind text)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT journal.posting_date, COALESCE(vendor.name, ''),
           COALESCE(sum(line.debit_minor), 0)::bigint, journal.source_type
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
    LEFT JOIN public.vendors AS vendor ON vendor.id = line.subledger_ref::uuid
    WHERE journal.source_type IN ('check_disbursement', 'cash_disbursement', 'safe_disbursement')
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY journal.posting_date, vendor.name, journal.source_type, journal.id
    ORDER BY journal.posting_date, vendor.name;
$$;

CREATE FUNCTION public.stall_report_rent() RETURNS TABLE(booth text, vendor text, open_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT booth.code, COALESCE(vendor.name, ''),
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    JOIN public.booths AS booth ON booth.id = line.subledger_ref::uuid
    LEFT JOIN public.booth_assignments AS assignment
      ON assignment.booth_id = booth.id AND assignment.ends_on IS NULL
    LEFT JOIN public.vendors AS vendor ON vendor.id = assignment.vendor_id
    GROUP BY booth.code, vendor.name
    HAVING COALESCE(sum(line.debit_minor - line.credit_minor), 0) <> 0
    ORDER BY booth.code;
$$;

CREATE FUNCTION public.stall_report_sales(starts_on date, ends_on date, grouped text) RETURNS TABLE(label text, sales_minor bigint, tax_minor bigint, sale_count bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT journal.posting_date::text,
           COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint,
           COALESCE(sum(sale_line.tax_minor), 0)::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
    WHERE grouped = 'day'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY journal.posting_date
    UNION ALL
    SELECT COALESCE(vendor.name, 'Store'),
           COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint,
           COALESCE(sum(sale_line.tax_minor), 0)::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
    JOIN public.items AS item ON item.id = sale_line.item_id
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE grouped = 'vendor'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY vendor.name
    UNION ALL
    SELECT COALESCE(session.cashier, ''),
           COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint,
           COALESCE(sum(sale_line.tax_minor), 0)::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
    LEFT JOIN public.register_session_posts AS posted ON posted.journal_id = journal.id
    LEFT JOIN public.register_sessions AS session ON session.id = posted.session_id
    WHERE grouped = 'cashier'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY session.cashier
    UNION ALL
    SELECT role.role,
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint,
           0::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE grouped = 'tender'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND role.role IN ('cash', 'card', 'checks', 'gift_card', 'gift_certificate', 'store_credit')
    GROUP BY role.role
    UNION ALL
    SELECT to_char((journal.occurred_at AT TIME ZONE mall.time_zone), 'HH24') || ':00',
           COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint,
           COALESCE(sum(sale_line.tax_minor), 0)::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
    CROSS JOIN public.mall
    WHERE grouped = 'hour'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY to_char((journal.occurred_at AT TIME ZONE mall.time_zone), 'HH24')
    UNION ALL
    SELECT COALESCE(category.name, 'Uncategorized'),
           COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint,
           COALESCE(sum(sale_line.tax_minor), 0)::bigint,
           count(DISTINCT journal.id)::bigint
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
    JOIN public.items AS item ON item.id = sale_line.item_id
    LEFT JOIN public.categories AS category ON category.id = item.category_id
    WHERE grouped = 'category'
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    GROUP BY category.name;
$$;

CREATE FUNCTION public.stall_report_sell_through(starts_on date, ends_on date) RETURNS TABLE(category text, sold_qty bigint, on_hand_qty bigint, sales_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH sold AS (
        SELECT COALESCE(category.name, 'Uncategorized') AS category,
               COALESCE(sum(sale_line.quantity), 0)::bigint AS sold_qty,
               COALESCE(sum(sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor), 0)::bigint AS sales_minor
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
        GROUP BY category.name
    ),
    on_hand AS (
        SELECT COALESCE(category.name, 'Uncategorized') AS category,
               COALESCE(sum(item.quantity), 0)::bigint AS on_hand_qty
        FROM public.items AS item
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE item.quantity > 0
        GROUP BY category.name
    )
    SELECT COALESCE(sold.category, on_hand.category) AS category,
           COALESCE(sold.sold_qty, 0)::bigint,
           COALESCE(on_hand.on_hand_qty, 0)::bigint,
           COALESCE(sold.sales_minor, 0)::bigint
    FROM sold
    FULL OUTER JOIN on_hand ON on_hand.category = sold.category
    ORDER BY COALESCE(sold.category, on_hand.category);
$$;

CREATE FUNCTION public.stall_report_stored_value() RETURNS TABLE(kind text, balance_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT role.role, COALESCE(balance.balance_minor, 0)::bigint
    FROM public.chart_roles AS role
    JOIN public.account_balances AS balance ON balance.account_id = role.account_id
    WHERE role.role IN ('gift_card', 'gift_certificate', 'store_credit')
    ORDER BY role.role;
$$;

CREATE FUNCTION public.stall_restore_commission_rate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    prior_tax text;
BEGIN
    IF current_setting('stall.prior_bps', true) IS NOT NULL THEN
        UPDATE public.items
        SET commission_bps = NULLIF(current_setting('stall.prior_bps', true), '')::integer
        WHERE id = NEW.item_id
          AND placement <> 'store';
    END IF;
    prior_tax := current_setting('stall.prior_tax', true);
    IF prior_tax IS NOT NULL AND prior_tax <> '' THEN
        UPDATE public.mall
        SET tax_bps = prior_tax::integer;
    END IF;
    PERFORM set_config('stall.snap_priced', '', true);
    PERFORM set_config('stall.prior_bps', '', true);
    PERFORM set_config('stall.prior_tax', '', true);

    RETURN NULL;
END;
$$;

CREATE FUNCTION public.stall_restore_missed_sale() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.is_reversal IS DISTINCT FROM true
        OR NEW.source_type <> 'missed_sale'
        OR NEW.reverses_journal_id IS NULL THEN
        RETURN NEW;
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.journals AS other
        WHERE other.reverses_journal_id = NEW.reverses_journal_id
          AND other.is_reversal = true
          AND other.id <> NEW.id
    ) THEN
        RAISE EXCEPTION 'a second void is refused'
            USING ERRCODE = '23514';
    END IF;
    PERFORM public.stall_count_item(missed.item_id, 1, 'missed_sale_undone', NEW.id)
    FROM public.missed_sales AS missed
    WHERE missed.journal_id = NEW.reverses_journal_id
      AND missed.item_id IS NOT NULL;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_restore_on_hand() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    units integer;
    item uuid;
BEGIN
    IF NEW.is_reversal IS DISTINCT FROM true OR NEW.reverses_journal_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF NEW.source_type = 'sale' THEN
        FOR item, units IN
            SELECT sale.item_id,
                   sale.quantity - COALESCE((
                       SELECT sum(returned.quantity)::integer
                       FROM public.item_returns AS returned
                       JOIN public.journals AS return_journal ON return_journal.id = returned.journal_id
                       WHERE returned.sale_journal_id = NEW.reverses_journal_id
                         AND returned.item_id = sale.item_id
                         AND return_journal.is_reversal = false
                         AND NOT EXISTS (
                             SELECT 1
                             FROM public.journals AS reversal
                             WHERE reversal.reverses_journal_id = return_journal.id
                               AND reversal.is_reversal = true
                         )
                   ), 0)
            FROM public.sale_lines AS sale
            WHERE sale.journal_id = NEW.reverses_journal_id
        LOOP
            IF units > 0 THEN
                PERFORM public.stall_count_item(item, units, 'sale_undone', NEW.id);
            END IF;
        END LOOP;
    ELSIF NEW.source_type = 'item_return' THEN
        PERFORM public.stall_count_item(returned.item_id, -returned.quantity, 'customer_return_undone', NEW.id)
        FROM public.item_returns AS returned
        WHERE returned.journal_id = NEW.reverses_journal_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_restore_store_use() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.is_reversal IS DISTINCT FROM true
        OR NEW.source_type <> 'store_use'
        OR NEW.reverses_journal_id IS NULL THEN
        RETURN NEW;
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.journals AS other
        WHERE other.reverses_journal_id = NEW.reverses_journal_id
          AND other.is_reversal = true
          AND other.id <> NEW.id
    ) THEN
        RAISE EXCEPTION 'a second void is refused'
            USING ERRCODE = '23514';
    END IF;
    PERFORM public.stall_count_item(used.item_id, 1, 'store_use_undone', NEW.id)
    FROM public.store_uses AS used
    WHERE used.journal_id = NEW.reverses_journal_id
      AND used.item_id IS NOT NULL;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reverse_payout_run(target uuid, entry_day date, actor text, reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    original public.payout_runs%ROWTYPE;
    reversal_id uuid;
    period uuid;
    composed text;
    item record;
    new_journal uuid;
    role_name text;
BEGIN
    IF actor IS NULL OR btrim(actor) = '' OR reason IS NULL OR btrim(reason) = '' THEN
        RAISE EXCEPTION 'a payout reversal needs the operator and a reason'
            USING ERRCODE = '23514';
    END IF;

    SELECT * INTO original FROM public.payout_runs WHERE id = target FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'that payout run is not in this mall'
            USING ERRCODE = '23503';
    END IF;
    IF original.reverses_run_id IS NOT NULL OR original.status NOT IN ('settled', 'paid') THEN
        RAISE EXCEPTION 'a payout run status cannot skip'
            USING ERRCODE = '23514';
    END IF;

    composed := left('Reversal of run ' || original.run_no::text || ' — ' || btrim(reason), 2000);
    INSERT INTO public.payout_runs (
        book_id, kind, cadence, sales_from, sales_to, rent_month, tender, status, posting_date,
        note, reverses_run_id, reversed_by, reversal_reason
    ) VALUES (
        original.book_id, original.kind, original.cadence, original.sales_from, original.sales_to,
        original.rent_month, original.tender, 'settled', entry_day,
        composed, original.id, btrim(actor), btrim(reason)
    ) RETURNING id INTO reversal_id;

    SELECT id INTO period
    FROM public.accounting_periods
    WHERE book_id = original.book_id
      AND status = 'open'
      AND period_range @> entry_day;
    IF period IS NULL THEN
        RAISE EXCEPTION 'journal posting date must fall inside its period'
            USING ERRCODE = '23514';
    END IF;

    SET CONSTRAINTS ALL DEFERRED;

    FOREACH role_name IN ARRAY ARRAY['disbursement', 'settlement', 'rent_charge']
    LOOP
        FOR item IN
            SELECT linked.journal_id
            FROM public.payout_run_journals AS linked
            WHERE linked.run_id = original.id
              AND linked.role = role_name
            ORDER BY linked.journal_id
        LOOP
            new_journal := uuidv7();
            INSERT INTO public.journals (
                id, book_id, posting_key, posting_date, occurred_at, period_id,
                currency, source_type, source_reference, description, is_reversal, reverses_journal_id,
                debit_total_minor, credit_total_minor
            )
            SELECT
                new_journal, posted.book_id, 'reversal:' || posted.id::text, entry_day,
                GREATEST(clock_timestamp(), entry_day::timestamp AT TIME ZONE 'UTC' + interval '1 second'), period,
                posted.currency, posted.source_type, posted.source_reference, 'Reversal', true, posted.id,
                posted.credit_total_minor, posted.debit_total_minor
            FROM public.journals AS posted
            WHERE posted.id = item.journal_id;

            INSERT INTO public.journal_lines (
                journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref, memo
            )
            SELECT
                new_journal, line.book_id, line.line_no, line.account_id, line.credit_minor, line.debit_minor,
                line.subledger_type, line.subledger_ref, line.memo
            FROM public.journal_lines AS line
            WHERE line.journal_id = item.journal_id;

            INSERT INTO public.payout_run_journals (run_id, journal_id, role)
            VALUES (reversal_id, new_journal, 'reversal');
        END LOOP;
    END LOOP;

    UPDATE public.payout_runs
    SET status = 'reversed', reversed_at = clock_timestamp()
    WHERE id = original.id;

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    RETURN reversal_id;
END;
$$;

CREATE FUNCTION public.stall_sales_tax_collected(starts_on date, ends_on date) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id AND journal.book_id = line.book_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE role.role = 'sales_tax_payable'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND journal.source_type IN ('sale', 'item_return');
$$;

CREATE FUNCTION public.stall_sales_tax_sheet(starts_on date, ends_on date) RETURNS TABLE(section text, label text, sale_count bigint, items_sold bigint, subtotal_minor bigint, discount_minor bigint, tax_minor bigint, total_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH sale AS (
        SELECT
            journal.id,
            sale_line.quantity,
            sale_line.price_minor * sale_line.quantity AS gross_minor,
            sale_line.discount_minor + sale_line.store_discount_minor AS discount_minor,
            sale_line.tax_minor,
            CASE
                WHEN ticket.tax_waiver_reason IS NOT NULL THEN ticket.tax_waiver_reason
                WHEN vendor.tax_exempt THEN 'vendor resale'
                ELSE ''
            END AS exempt_reason,
            CASE
                WHEN (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) > 0
                    THEN (
                        (sale_line.tax_minor * 100000)
                        + ((sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) / 2)
                    ) / (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor)
                ELSE 0
            END AS rate_bps
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.tickets AS ticket ON ticket.posted_journal_id = journal.id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    returned AS (
        SELECT
            item_return.quantity,
            item_return.price_minor * item_return.quantity AS gross_minor,
            item_return.discount_minor + item_return.store_discount_minor AS discount_minor,
            item_return.tax_minor
        FROM public.item_returns AS item_return
        JOIN public.journals AS journal ON journal.id = item_return.journal_id
        WHERE journal.source_type = 'item_return'
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    )
    SELECT 'taxable', 'Taxable sales', count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason = ''
    UNION ALL
    SELECT 'exempt', sale.exempt_reason, count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason <> ''
    GROUP BY sale.exempt_reason
    UNION ALL
    SELECT 'return', 'Returns', count(*)::bigint, COALESCE(sum(returned.quantity), 0)::bigint,
           (-COALESCE(sum(returned.gross_minor), 0))::bigint, (-COALESCE(sum(returned.discount_minor), 0))::bigint,
           (-COALESCE(sum(returned.tax_minor), 0))::bigint,
           (-COALESCE(sum(returned.gross_minor - returned.discount_minor + returned.tax_minor), 0))::bigint
    FROM returned
    UNION ALL
    SELECT 'void', 'Voids', count(DISTINCT journal.id)::bigint, 0,
           0, 0,
           (-COALESCE(sum(line.debit_minor - line.credit_minor), 0))::bigint,
           (-COALESCE(sum(line.debit_minor - line.credit_minor), 0))::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.source_type = 'sale'
      AND journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'rate', sale.rate_bps::text, count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor), 0)::bigint, 0,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason = ''
    GROUP BY sale.rate_bps
    UNION ALL
    SELECT 'nontaxable', 'Booth rent collected', count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE journal.source_type = 'rent_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'nontaxable', kind.label, count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM (VALUES
        ('gift_certificate_issue', 'gift_certificate', 'Gift certificates issued'),
        ('gift_card_issue', 'gift_card', 'Gift cards issued'),
        ('store_credit_issue', 'store_credit', 'Store credit issued')
    ) AS kind(source_type, role_name, label)
    JOIN public.journals AS journal ON journal.source_type = kind.source_type
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = kind.role_name
    WHERE journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND NOT journal.is_reversal
    GROUP BY kind.label
    UNION ALL
    SELECT 'liability', 'Opening', 0, 0, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.posting_date < starts_on
    UNION ALL
    SELECT 'liability', 'Collected', 0, 0, 0, 0, public.stall_sales_tax_collected(starts_on, ends_on), 0
    UNION ALL
    SELECT 'liability', 'Paid', 0, 0, 0, 0,
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint, 0
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.source_type = 'tax_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'liability', 'Closing', 0, 0, 0, 0,
           (
               COALESCE((
                   SELECT sum(line.credit_minor - line.debit_minor)
                   FROM public.journal_lines AS line
                   JOIN public.journals AS journal ON journal.id = line.journal_id
                   JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
                   WHERE journal.posting_date <= ends_on
               ), 0)
           )::bigint,
           0;
$$;

CREATE FUNCTION public.stall_seed_assignment_rent_rate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stay_start date;
BEGIN
    SELECT starts_on INTO stay_start
    FROM public.booth_assignments
    WHERE id = NEW.assignment_id;
    IF stay_start IS NULL THEN
        RAISE EXCEPTION 'a rent rate needs an assignment'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.assignment_rent_rates (assignment_id, starts_on, amount_minor)
    VALUES (NEW.assignment_id, stay_start, NEW.amount_minor)
    ON CONFLICT (assignment_id, starts_on) DO NOTHING;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_seed_export_accounts() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    INSERT INTO public.export_accounts (system, role, external_code)
    SELECT systems.system, role.role, account.code
    FROM public.chart_roles AS role
    JOIN public.accounts AS account ON account.id = role.account_id
    CROSS JOIN (VALUES ('quickbooks'), ('xero')) AS systems (system)
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.export_accounts AS existing
        WHERE existing.system = systems.system
          AND existing.role = role.role
    );
END;
$$;

CREATE FUNCTION public.stall_sticker_deal(item uuid) RETURNS text
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_day date;
    tag bigint;
    best_savings bigint := 0;
    best_name text := '';
    best_offer uuid;
    row_offer uuid;
    row_name text;
    row_kind text;
    row_threshold integer;
    row_deal bigint;
    savings bigint;
BEGIN
    SELECT item_row.price_minor INTO tag
    FROM public.items AS item_row
    WHERE item_row.id = item;
    IF tag IS NULL THEN
        RETURN '';
    END IF;

    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO mall_day
    FROM public.mall;

    FOR row_offer, row_name, row_kind, row_threshold, row_deal IN
        SELECT offer.id, offer.name, offer.kind, offer.threshold_qty, offer.deal_minor
        FROM public.offers AS offer
        WHERE offer.scope = 'item'
          AND offer.scope_id = item
          AND offer.starts_on <= mall_day
          AND (offer.ends_on IS NULL OR offer.ends_on >= mall_day)
    LOOP
        savings := 0;
        IF row_kind = 'bundle' AND row_deal < tag * row_threshold THEN
            savings := tag * row_threshold - row_deal;
        ELSIF row_kind = 'unit_break' AND row_deal < tag THEN
            savings := row_threshold * (tag - row_deal);
        END IF;
        IF savings > best_savings OR (savings = best_savings AND savings > 0 AND row_offer < best_offer) THEN
            best_savings := savings;
            best_name := row_name;
            best_offer := row_offer;
        END IF;
    END LOOP;

    RETURN best_name;
END;
$$;

CREATE FUNCTION public.stall_sync_snap(snap_key text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    snap public.register_snaps%ROWTYPE;
    on_hand integer;
    vendor uuid;
    cash_id uuid;
    commission_id uuid;
    payable_id uuid;
    tax_id uuid;
    posted_id uuid;
    payable bigint;
    posted_no bigint;
    book uuid;
    period uuid;
    commission_bps integer;
    commission_minor bigint;
    tax_expected bigint;
    mall_tax integer;
BEGIN
    SELECT * INTO snap
    FROM public.register_snaps AS row
    WHERE row.posting_key = snap_key
    FOR UPDATE;

    IF snap.id IS NULL THEN
        RAISE EXCEPTION 'that snap is not on this register'
            USING ERRCODE = '23514';
    END IF;

    IF snap.status = 'posted' AND snap.journal_no IS NOT NULL THEN
        RETURN snap.journal_no;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = snap.session_id
          AND session.closed_at IS NULL
    ) THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a register session is required'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.journals AS journal WHERE journal.posting_key = snap.posting_key
    ) THEN
        SELECT journal.id, journal.journal_no
        INTO posted_id, posted_no
        FROM public.journals AS journal
        WHERE journal.posting_key = snap.posting_key;
        UPDATE public.register_snaps
        SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
        WHERE id = snap.id;
        RETURN posted_no;
    END IF;

    SELECT role.account_id INTO cash_id FROM public.chart_roles AS role WHERE role.role = 'cash';
    SELECT role.account_id INTO commission_id FROM public.chart_roles AS role WHERE role.role = 'commission_revenue';
    SELECT role.account_id INTO payable_id FROM public.chart_roles AS role WHERE role.role = 'vendor_payable';
    SELECT role.account_id INTO tax_id FROM public.chart_roles AS role WHERE role.role = 'sales_tax_payable';
    SELECT id INTO book FROM public.ledger_books WHERE is_default;
    SELECT open_period.id INTO period
    FROM public.accounting_periods AS open_period
    WHERE open_period.book_id = book
      AND open_period.starts_on <= snap.business_date
      AND open_period.ends_on >= snap.business_date
      AND open_period.status = 'open';

    IF period IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a closed period refuses a new journal'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    SELECT item.quantity, item.vendor_id
    INTO on_hand, vendor
    FROM public.items AS item
    WHERE item.id = snap.item_id
      AND item.placement = 'consigned'
    FOR UPDATE;

    IF vendor IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a sale line needs an item'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF on_hand < snap.quantity THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'there are not enough on hand'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    commission_bps := public.stall_commission_for(snap.item_id, snap.price_minor, snap.business_date);
    commission_minor := public.stall_half_up(snap.price_minor * snap.quantity, commission_bps);
    SELECT mall.tax_bps INTO mall_tax FROM public.mall AS mall;
    tax_expected := public.stall_tax_minor(snap.price_minor * snap.quantity, mall_tax);
    UPDATE public.register_snaps
    SET tax_expected_minor = tax_expected,
        tax_variance_minor = snap.tax_minor - tax_expected
    WHERE id = snap.id;

    payable := snap.price_minor * snap.quantity - commission_minor;
    posted_id := uuidv7();

    BEGIN
        INSERT INTO public.journals (
            id, book_id, posting_key, posting_date, occurred_at, period_id,
            currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
        ) VALUES (
            posted_id, book, snap.posting_key, snap.business_date, clock_timestamp(), period,
            'USD', 'sale', snap.posting_key, 'Snapped sale',
            snap.price_minor * snap.quantity + snap.tax_minor,
            snap.price_minor * snap.quantity + snap.tax_minor
        );
        INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
        VALUES (posted_id, book, 1, cash_id, snap.price_minor * snap.quantity + snap.tax_minor, 0);
        IF commission_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, 2, commission_id, 0, commission_minor);
        END IF;
        INSERT INTO public.journal_lines (
            journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
        ) VALUES (
            posted_id, book, 3, payable_id, 0, payable, 'vendor', vendor::text
        );
        IF snap.tax_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, 4, tax_id, 0, snap.tax_minor);
        END IF;
        INSERT INTO public.sale_lines (journal_id, line_no, item_id, price_minor, quantity, commission_minor, tax_minor)
        VALUES (posted_id, 1, snap.item_id, snap.price_minor, snap.quantity, commission_minor, snap.tax_minor);
        INSERT INTO public.register_session_posts (session_id, journal_id)
        VALUES (snap.session_id, posted_id);
        SET CONSTRAINTS ALL IMMEDIATE;
        SELECT journal.journal_no INTO posted_no FROM public.journals AS journal WHERE journal.id = posted_id;
    EXCEPTION WHEN OTHERS THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = SQLERRM
        WHERE id = snap.id;
        RETURN NULL;
    END;

    SET CONSTRAINTS ALL DEFERRED;

    UPDATE public.register_snaps
    SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
    WHERE id = snap.id;

    RETURN posted_no;
END;
$$;

CREATE FUNCTION public.stall_tax_minor(net bigint, tax_bps bigint) RETURNS bigint
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT (net * tax_bps + 50000) / 100000;
$$;

CREATE FUNCTION public.stall_vendor_open(entry_hash text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    vendor uuid;
    token_id uuid;
BEGIN
    SELECT link.id, link.vendor_id
    INTO token_id, vendor
    FROM public.vendor_entry_tokens AS link
    WHERE link.token_hash = entry_hash
      AND link.used_at IS NULL
      AND link.expires_at > clock_timestamp()
    FOR UPDATE;

    IF token_id IS NULL THEN
        RETURN NULL;
    END IF;

    UPDATE public.vendor_entry_tokens
    SET used_at = clock_timestamp()
    WHERE id = token_id;

    RETURN vendor;
END;
$$;

CREATE FUNCTION public.stall_vendor_prefer(mode text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    vendor uuid;
BEGIN
    IF mode IS NULL OR mode NOT IN ('pay', 'hold') THEN
        RAISE EXCEPTION 'a payout preference is check or hold'
            USING ERRCODE = '23514';
    END IF;
    BEGIN
        vendor := NULLIF(current_setting('stall.vendor_id', true), '')::uuid;
    EXCEPTION WHEN invalid_text_representation THEN
        vendor := NULL;
    END;
    IF vendor IS NULL THEN
        RAISE EXCEPTION 'a vendor setting is required'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.vendors
    SET payout_mode = mode
    WHERE id = vendor;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'a vendor setting is required'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE TABLE public.accounts (
    id uuid DEFAULT uuidv7() NOT NULL,
    book_id uuid NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    account_type text NOT NULL,
    normal_balance text NOT NULL,
    is_postable boolean NOT NULL,
    is_control boolean DEFAULT false NOT NULL,
    subledger_type text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounts_code_chk CHECK (((code = btrim(code)) AND (code <> ''::text))),
    CONSTRAINT accounts_control_subledger_chk CHECK (((is_control AND (subledger_type IS NOT NULL) AND (subledger_type = btrim(subledger_type)) AND (subledger_type <> ''::text)) OR ((NOT is_control) AND (subledger_type IS NULL)))),
    CONSTRAINT accounts_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text))),
    CONSTRAINT accounts_normal_chk CHECK ((normal_balance = ANY (ARRAY['debit'::text, 'credit'::text]))),
    CONSTRAINT accounts_type_chk CHECK ((account_type = ANY (ARRAY['asset'::text, 'liability'::text, 'equity'::text, 'revenue'::text, 'expense'::text])))
);

CREATE VIEW public.account_balances AS
 SELECT account.book_id,
    account.id AS account_id,
    account.code,
    account.account_type,
    account.normal_balance,
    (COALESCE(sum(line.debit_minor), (0)::numeric))::bigint AS debit_minor,
    (COALESCE(sum(line.credit_minor), (0)::numeric))::bigint AS credit_minor,
    (
        CASE account.normal_balance
            WHEN 'debit'::text THEN (COALESCE(sum(line.debit_minor), (0)::numeric) - COALESCE(sum(line.credit_minor), (0)::numeric))
            ELSE (COALESCE(sum(line.credit_minor), (0)::numeric) - COALESCE(sum(line.debit_minor), (0)::numeric))
        END)::bigint AS balance_minor
   FROM (public.accounts account
     LEFT JOIN public.journal_lines line ON (((line.account_id = account.id) AND (line.book_id = account.book_id))))
  GROUP BY account.book_id, account.id, account.code, account.account_type, account.normal_balance;

CREATE TABLE public.accounting_periods (
    id uuid DEFAULT uuidv7() NOT NULL,
    book_id uuid NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    status text NOT NULL,
    period_range daterange GENERATED ALWAYS AS (daterange(starts_on, ends_on, '[]'::text)) STORED,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_periods_range_chk CHECK ((starts_on <= ends_on)),
    CONSTRAINT accounting_periods_status_chk CHECK ((status = ANY (ARRAY['open'::text, 'closed'::text])))
);

CREATE TABLE public.assignment_rent_rates (
    id uuid DEFAULT uuidv7() NOT NULL,
    assignment_id uuid NOT NULL,
    starts_on date NOT NULL,
    amount_minor bigint NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT assignment_rent_rates_amount_chk CHECK ((amount_minor > 0))
);

CREATE TABLE public.audit_events (
    id uuid DEFAULT uuidv7() NOT NULL,
    actor text NOT NULL,
    role text NOT NULL,
    action text NOT NULL,
    entity_type text NOT NULL,
    entity_id text NOT NULL,
    request_id text NOT NULL,
    at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT audit_events_action_chk CHECK (((action = btrim(action)) AND (action <> ''::text))),
    CONSTRAINT audit_events_actor_chk CHECK (((actor = btrim(actor)) AND (actor <> ''::text))),
    CONSTRAINT audit_events_role_chk CHECK ((role = ANY (ARRAY['owner'::text, 'cashier'::text, 'vendor'::text, 'books'::text])))
);

CREATE TABLE public.book_journal_counters (
    book_id uuid NOT NULL,
    last_no bigint NOT NULL,
    CONSTRAINT book_journal_counters_last_no_chk CHECK ((last_no >= 0))
);

CREATE TABLE public.book_payout_run_counters (
    book_id uuid NOT NULL,
    last_no bigint NOT NULL,
    CONSTRAINT book_payout_run_counters_last_no_chk CHECK ((last_no >= 0))
);

CREATE TABLE public.booth_rent_rates (
    booth_id uuid NOT NULL,
    amount_minor bigint NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT booth_rent_rates_amount_chk CHECK ((amount_minor > 0))
);

CREATE TABLE public.brands (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT brands_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.categories (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT categories_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.chart_source_rules (
    role text NOT NULL,
    source_type text NOT NULL,
    CONSTRAINT chart_source_rules_source_chk CHECK (((source_type = btrim(source_type)) AND (source_type <> ''::text)))
);

CREATE TABLE public.colors (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT colors_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.commission_rules (
    id uuid DEFAULT uuidv7() NOT NULL,
    vendor_id uuid,
    item_id uuid,
    priority integer DEFAULT 0 NOT NULL,
    min_minor bigint NOT NULL,
    max_minor bigint,
    bps integer NOT NULL,
    starts_on date NOT NULL,
    ends_on date,
    CONSTRAINT commission_rules_bps_chk CHECK (((bps >= 0) AND (bps <= 10000))),
    CONSTRAINT commission_rules_dates_chk CHECK (((ends_on IS NULL) OR (starts_on <= ends_on))),
    CONSTRAINT commission_rules_price_chk CHECK (((min_minor >= 0) AND ((max_minor IS NULL) OR (min_minor <= max_minor)))),
    CONSTRAINT commission_rules_target_chk CHECK ((NOT ((item_id IS NOT NULL) AND (vendor_id IS NOT NULL))))
);

CREATE TABLE public.conditions (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT conditions_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.customers (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    phone text,
    email text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT customers_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200)))),
    CONSTRAINT customers_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text) AND (char_length(name) <= 120))),
    CONSTRAINT customers_phone_chk CHECK (((phone IS NULL) OR ((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40))))
);

CREATE TABLE public.departments (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT departments_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.export_accounts (
    system text NOT NULL,
    role text NOT NULL,
    external_code text NOT NULL,
    CONSTRAINT export_accounts_code_chk CHECK (((external_code = btrim(external_code)) AND (external_code <> ''::text))),
    CONSTRAINT export_accounts_system_chk CHECK ((system = ANY (ARRAY['quickbooks'::text, 'xero'::text])))
);

CREATE VIEW public.export_lines AS
 SELECT journal.journal_no,
    journal.posting_date,
    journal.occurred_at,
    line.line_no,
    journal.posting_key,
    journal.source_type,
    journal.source_reference,
    account.code AS account_code,
    line.debit_minor,
    line.credit_minor,
    line.subledger_type,
    line.subledger_ref,
    journal.description,
    journal.currency
   FROM ((public.journal_lines line
     JOIN public.journals journal ON (((journal.id = line.journal_id) AND (journal.book_id = line.book_id))))
     JOIN public.accounts account ON (((account.id = line.account_id) AND (account.book_id = line.book_id))));

CREATE TABLE public.floor_findings (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    kind text NOT NULL,
    noted_on date NOT NULL,
    noted_by text NOT NULL,
    CONSTRAINT floor_findings_by_chk CHECK (((noted_by = btrim(noted_by)) AND (noted_by <> ''::text) AND (char_length(noted_by) <= 80))),
    CONSTRAINT floor_findings_kind_chk CHECK ((kind = ANY (ARRAY['missing'::text, 'misplaced'::text, 'held'::text])))
);

CREATE TABLE public.item_buys (
    id uuid DEFAULT uuidv7() NOT NULL,
    journal_id uuid NOT NULL,
    item_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    amount_minor bigint NOT NULL,
    CONSTRAINT item_buys_amount_chk CHECK ((amount_minor >= 0))
);

CREATE TABLE public.item_dispositions (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    kind text NOT NULL,
    posted_on date NOT NULL,
    CONSTRAINT item_dispositions_kind_chk CHECK ((kind = ANY (ARRAY['return'::text, 'donate'::text, 'abandoned'::text])))
);

CREATE TABLE public.item_floors (
    item_id uuid NOT NULL,
    floor_minor bigint NOT NULL,
    CONSTRAINT item_floors_amount_chk CHECK ((floor_minor >= 0))
);

CREATE TABLE public.item_photos (
    item_id uuid NOT NULL,
    photo bytea NOT NULL,
    CONSTRAINT item_photos_size_chk CHECK (((octet_length(photo) >= 1) AND (octet_length(photo) <= 2000000)))
);

CREATE TABLE public.item_price_events (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    step_id uuid NOT NULL,
    prior_minor bigint NOT NULL,
    price_minor bigint NOT NULL,
    applied_on date NOT NULL,
    CONSTRAINT item_price_events_prices_chk CHECK (((prior_minor > 0) AND (price_minor > 0) AND (price_minor < prior_minor)))
);

CREATE TABLE public.item_returns (
    journal_id uuid NOT NULL,
    sale_journal_id uuid NOT NULL,
    item_id uuid NOT NULL,
    price_minor bigint NOT NULL,
    commission_minor bigint NOT NULL,
    tax_minor bigint NOT NULL,
    discount_minor bigint DEFAULT 0 NOT NULL,
    quantity integer DEFAULT 1 NOT NULL,
    store_discount_minor bigint DEFAULT 0 NOT NULL,
    CONSTRAINT item_returns_commission_chk CHECK (((commission_minor >= 0) AND (commission_minor <= price_minor))),
    CONSTRAINT item_returns_discount_chk CHECK (((discount_minor >= 0) AND (discount_minor <= price_minor))),
    CONSTRAINT item_returns_price_chk CHECK ((price_minor > 0)),
    CONSTRAINT item_returns_quantity_chk CHECK ((quantity > 0)),
    CONSTRAINT item_returns_store_chk CHECK (((store_discount_minor >= 0) AND ((discount_minor + store_discount_minor) <= price_minor))),
    CONSTRAINT item_returns_tax_chk CHECK ((tax_minor >= 0))
);

CREATE TABLE public.job_mail_sent (
    kind text NOT NULL,
    mail_date date NOT NULL,
    email text NOT NULL,
    sent_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT job_mail_sent_email_chk CHECK (((email = btrim(email)) AND (char_length(email) >= 3) AND (char_length(email) <= 200))),
    CONSTRAINT job_mail_sent_kind_chk CHECK ((kind = ANY (ARRAY['vendor-digest'::text, 'rent-reminder'::text, 'sale-notice'::text])))
);

CREATE TABLE public.journal_cash_tendered (
    journal_id uuid NOT NULL,
    tendered_minor bigint NOT NULL,
    CONSTRAINT journal_cash_tendered_amount_chk CHECK ((tendered_minor > 0))
);

CREATE TABLE public.ledger_books (
    id uuid DEFAULT uuidv7() NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    currency character(3) NOT NULL,
    currency_scale smallint NOT NULL,
    is_default boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT ledger_books_code_chk CHECK (((code = btrim(code)) AND (code <> ''::text))),
    CONSTRAINT ledger_books_currency_chk CHECK ((((currency)::text = upper((currency)::text)) AND (currency ~ '^[A-Z]{3}$'::text))),
    CONSTRAINT ledger_books_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text))),
    CONSTRAINT ledger_books_scale_chk CHECK (((currency_scale >= 0) AND (currency_scale <= 4)))
);

CREATE TABLE public.mall_sales (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    percent_bps integer NOT NULL,
    absorbed_by text NOT NULL,
    CONSTRAINT mall_sales_absorbed_chk CHECK ((absorbed_by = ANY (ARRAY['mall'::text, 'vendor'::text]))),
    CONSTRAINT mall_sales_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text) AND (char_length(name) <= 80))),
    CONSTRAINT mall_sales_percent_chk CHECK (((percent_bps > 0) AND (percent_bps <= 5000))),
    CONSTRAINT mall_sales_span_chk CHECK ((starts_on <= ends_on))
);

CREATE TABLE public.map_floors (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    sort_order integer NOT NULL,
    CONSTRAINT map_floors_name_chk CHECK (((name = btrim(name)) AND ((char_length(name) >= 1) AND (char_length(name) <= 40)))),
    CONSTRAINT map_floors_sort_chk CHECK ((sort_order >= 0))
);

CREATE TABLE public.markdown_proposals (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    step_id uuid NOT NULL,
    proposed_minor bigint NOT NULL,
    status text DEFAULT 'proposed'::text NOT NULL,
    proposed_on date NOT NULL,
    CONSTRAINT markdown_proposals_price_chk CHECK ((proposed_minor > 0)),
    CONSTRAINT markdown_proposals_status_chk CHECK ((status = ANY (ARRAY['proposed'::text, 'confirmed'::text, 'skipped'::text])))
);

CREATE TABLE public.markdown_steps (
    id uuid DEFAULT uuidv7() NOT NULL,
    days_on_floor integer NOT NULL,
    percent integer NOT NULL,
    CONSTRAINT markdown_steps_days_chk CHECK (((days_on_floor >= 1) AND (days_on_floor <= 365))),
    CONSTRAINT markdown_steps_percent_chk CHECK (((percent >= 1) AND (percent <= 99)))
);

CREATE TABLE public.missed_sales (
    id uuid DEFAULT uuidv7() NOT NULL,
    journal_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    item_id uuid NOT NULL,
    price_minor bigint NOT NULL,
    description text NOT NULL,
    memo text NOT NULL,
    CONSTRAINT missed_sales_description_chk CHECK (((description = btrim(description)) AND (description <> ''::text) AND (char_length(description) <= 200))),
    CONSTRAINT missed_sales_memo_chk CHECK (((memo = btrim(memo)) AND (memo <> ''::text) AND (char_length(memo) <= 200))),
    CONSTRAINT missed_sales_price_chk CHECK ((price_minor > 0))
);

CREATE TABLE public.offers (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    scope text NOT NULL,
    scope_id uuid,
    kind text NOT NULL,
    threshold_qty integer NOT NULL,
    deal_minor bigint NOT NULL,
    funded_by text NOT NULL,
    starts_on date NOT NULL,
    ends_on date,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT offers_dates_chk CHECK (((ends_on IS NULL) OR (starts_on <= ends_on))),
    CONSTRAINT offers_deal_chk CHECK ((deal_minor > 0)),
    CONSTRAINT offers_funded_chk CHECK ((funded_by = ANY (ARRAY['vendor'::text, 'store'::text]))),
    CONSTRAINT offers_kind_chk CHECK ((kind = ANY (ARRAY['bundle'::text, 'unit_break'::text]))),
    CONSTRAINT offers_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text) AND (char_length(name) <= 80))),
    CONSTRAINT offers_scope_chk CHECK ((((scope = 'store'::text) AND (scope_id IS NULL)) OR ((scope = ANY (ARRAY['item'::text, 'vendor'::text])) AND (scope_id IS NOT NULL)))),
    CONSTRAINT offers_threshold_chk CHECK ((threshold_qty >= 2))
);

CREATE TABLE public.override_sign_in_failures (
    id uuid DEFAULT uuidv7() NOT NULL,
    username text NOT NULL,
    failed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT override_sign_in_failures_username_chk CHECK (((username = btrim(username)) AND (username ~ '^[a-z][a-z0-9-]{0,62}$'::text)))
);

CREATE TABLE public.payout_run_lines (
    id uuid DEFAULT uuidv7() NOT NULL,
    run_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    mode text NOT NULL,
    sales_minor bigint DEFAULT 0 NOT NULL,
    commission_minor bigint DEFAULT 0 NOT NULL,
    tax_minor bigint DEFAULT 0 NOT NULL,
    discount_minor bigint DEFAULT 0 NOT NULL,
    return_minor bigint DEFAULT 0 NOT NULL,
    void_minor bigint DEFAULT 0 NOT NULL,
    draw_minor bigint DEFAULT 0 NOT NULL,
    check_paid_minor bigint DEFAULT 0 NOT NULL,
    settlement_applied_minor bigint DEFAULT 0 NOT NULL,
    rent_minor bigint DEFAULT 0 NOT NULL,
    rent_charged_minor bigint DEFAULT 0 NOT NULL,
    rent_brought_forward_minor bigint DEFAULT 0 NOT NULL,
    rent_paid_since_minor bigint DEFAULT 0 NOT NULL,
    adjustment_minor bigint DEFAULT 0 NOT NULL,
    brought_forward_minor bigint DEFAULT 0 NOT NULL,
    carried_payable_minor bigint DEFAULT 0 NOT NULL,
    carried_rent_minor bigint DEFAULT 0 NOT NULL,
    settled_minor bigint DEFAULT 0 NOT NULL,
    check_minor bigint DEFAULT 0 NOT NULL,
    owes_minor bigint DEFAULT 0 NOT NULL,
    net_minor bigint DEFAULT 0 NOT NULL,
    settlement_journal_id uuid,
    disbursement_journal_id uuid,
    check_number text,
    CONSTRAINT payout_run_lines_check_number_chk CHECK (((check_number IS NULL) OR ((check_number = btrim(check_number)) AND (check_number <> ''::text)))),
    CONSTRAINT payout_run_lines_mode_chk CHECK ((mode = ANY (ARRAY['pay'::text, 'credit_only'::text, 'hold'::text])))
);

CREATE TABLE public.payout_run_sales (
    run_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    journal_id uuid NOT NULL,
    line_no integer NOT NULL,
    item_id uuid NOT NULL,
    sold_on date NOT NULL,
    item_code text NOT NULL,
    description text NOT NULL,
    price_minor bigint NOT NULL,
    commission_minor bigint NOT NULL,
    tax_minor bigint NOT NULL,
    discount_minor bigint DEFAULT 0 NOT NULL,
    quantity integer DEFAULT 1 NOT NULL
);

CREATE TABLE public.payout_runs (
    id uuid DEFAULT uuidv7() NOT NULL,
    book_id uuid NOT NULL,
    run_no bigint NOT NULL,
    kind text NOT NULL,
    cadence text NOT NULL,
    sales_from date NOT NULL,
    sales_to date NOT NULL,
    rent_month date,
    tender text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    posting_date date NOT NULL,
    note text,
    reversed_by text,
    reversal_reason text,
    reviewed_checksum text,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    settled_at timestamp with time zone,
    paid_at timestamp with time zone,
    reversed_at timestamp with time zone,
    reverses_run_id uuid,
    CONSTRAINT payout_runs_cadence_chk CHECK ((cadence = ANY (ARRAY['weekly'::text, 'biweekly'::text, 'monthly'::text, 'ad_hoc'::text]))),
    CONSTRAINT payout_runs_kind_chk CHECK ((kind = ANY (ARRAY['batch'::text, 'single'::text]))),
    CONSTRAINT payout_runs_note_chk CHECK (((note IS NULL) OR ((note = btrim(note)) AND (note <> ''::text) AND (char_length(note) <= 2000)))),
    CONSTRAINT payout_runs_reversal_audit_chk CHECK ((((reverses_run_id IS NULL) AND (reversed_by IS NULL) AND (reversal_reason IS NULL)) OR ((reverses_run_id IS NOT NULL) AND (reversed_by = btrim(reversed_by)) AND (reversed_by <> ''::text) AND (reversal_reason = btrim(reversal_reason)) AND (reversal_reason <> ''::text) AND (char_length(reversal_reason) <= 2000)))),
    CONSTRAINT payout_runs_reversal_chk CHECK (((reverses_run_id IS NULL) OR ((status = 'settled'::text) AND (reverses_run_id <> id)))),
    CONSTRAINT payout_runs_status_chk CHECK ((status = ANY (ARRAY['draft'::text, 'settled'::text, 'paid'::text, 'reversed'::text]))),
    CONSTRAINT payout_runs_tender_chk CHECK ((tender = ANY (ARRAY['drawer_cash'::text, 'safe_cash'::text, 'check'::text]))),
    CONSTRAINT payout_runs_window_chk CHECK ((sales_from <= sales_to))
);

CREATE TABLE public.pickups (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    picked_up_on date NOT NULL,
    received_by text NOT NULL,
    CONSTRAINT pickups_by_chk CHECK (((received_by = btrim(received_by)) AND (received_by <> ''::text) AND (char_length(received_by) <= 80)))
);

CREATE TABLE public.register_checks (
    journal_id uuid NOT NULL,
    check_number text NOT NULL,
    CONSTRAINT register_checks_number_chk CHECK (((check_number = btrim(check_number)) AND (check_number <> ''::text) AND (char_length(check_number) <= 40)))
);

CREATE TABLE public.register_session_posts (
    journal_id uuid NOT NULL,
    session_id uuid NOT NULL
);

CREATE TABLE public.register_sessions (
    id uuid DEFAULT uuidv7() NOT NULL,
    register_id uuid NOT NULL,
    cashier text NOT NULL,
    opened_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    closed_at timestamp with time zone,
    opening_counts jsonb NOT NULL,
    opening_cash_minor bigint NOT NULL,
    closing_counts jsonb,
    counted_cash_minor bigint,
    counted_card_minor bigint,
    counted_checks_minor bigint,
    CONSTRAINT register_sessions_cashier_chk CHECK (((cashier = btrim(cashier)) AND (cashier <> ''::text) AND (char_length(cashier) <= 80))),
    CONSTRAINT register_sessions_close_shape_chk CHECK ((((closed_at IS NULL) AND (closing_counts IS NULL) AND (counted_cash_minor IS NULL) AND (counted_card_minor IS NULL) AND (counted_checks_minor IS NULL)) OR ((closed_at IS NOT NULL) AND (closing_counts IS NOT NULL) AND (counted_cash_minor IS NOT NULL) AND (counted_card_minor IS NOT NULL) AND (counted_card_minor >= 0) AND (counted_checks_minor IS NOT NULL) AND (counted_checks_minor >= 0)))),
    CONSTRAINT register_sessions_counted_chk CHECK (((counted_cash_minor IS NULL) OR (counted_cash_minor >= 0))),
    CONSTRAINT register_sessions_open_cash_chk CHECK ((opening_cash_minor >= 0))
);

CREATE TABLE public.register_snaps (
    id uuid DEFAULT uuidv7() NOT NULL,
    posting_key text NOT NULL,
    session_id uuid NOT NULL,
    business_date date NOT NULL,
    item_id uuid NOT NULL,
    price_minor bigint NOT NULL,
    tax_minor bigint NOT NULL,
    commission_minor bigint NOT NULL,
    commission_bps integer DEFAULT 0 NOT NULL,
    tax_bps integer DEFAULT 0 NOT NULL,
    quantity integer DEFAULT 1 NOT NULL,
    status text DEFAULT 'waiting'::text NOT NULL,
    refusal text,
    journal_id uuid,
    journal_no bigint,
    tax_expected_minor bigint,
    tax_variance_minor bigint,
    CONSTRAINT register_snaps_key_chk CHECK ((posting_key ~ '^[0-9a-f-]{36}$'::text)),
    CONSTRAINT register_snaps_money_chk CHECK (((price_minor > 0) AND (tax_minor >= 0) AND (commission_minor >= 0) AND (quantity > 0) AND (commission_bps >= 0) AND (commission_bps <= 10000) AND (tax_bps >= 0) AND (tax_bps <= 100000))),
    CONSTRAINT register_snaps_status_chk CHECK ((status = ANY (ARRAY['waiting'::text, 'posted'::text, 'refused'::text])))
);

CREATE TABLE public.registers (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT registers_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text) AND (char_length(name) <= 40)))
);

CREATE TABLE public.saved_reports (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    source text NOT NULL,
    grouped text NOT NULL,
    filter_text text DEFAULT ''::text NOT NULL,
    CONSTRAINT saved_reports_grouped_chk CHECK ((grouped = ANY (ARRAY['day'::text, 'tender'::text, 'vendor'::text, 'cashier'::text, 'hour'::text, 'category'::text, 'none'::text]))),
    CONSTRAINT saved_reports_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text) AND (char_length(name) <= 80) AND (lower(name) <> 'sales tax'::text))),
    CONSTRAINT saved_reports_source_chk CHECK ((source = ANY (ARRAY['sales'::text, 'rent'::text, 'payouts'::text, 'stored_value'::text])))
);

CREATE TABLE public.schema_migrations (
    filename text NOT NULL,
    checksum text NOT NULL,
    applied_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT schema_migrations_checksum_chk CHECK ((checksum ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT schema_migrations_filename_chk CHECK ((filename ~ '^[0-9]{3}_[a-z0-9_]+\.sql$'::text))
);

CREATE TABLE public.sizes (
    id uuid DEFAULT uuidv7() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT sizes_name_chk CHECK (((name = btrim(name)) AND (name <> ''::text)))
);

CREATE TABLE public.staff (
    id uuid DEFAULT uuidv7() NOT NULL,
    username text NOT NULL,
    display_name text NOT NULL,
    password_hash text NOT NULL,
    role text NOT NULL,
    vendor_id uuid,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    email text,
    credentials_version integer DEFAULT 1 NOT NULL,
    discount_ceiling_bps integer DEFAULT 10000 NOT NULL,
    tax_free_ceiling_minor bigint DEFAULT 100000000 NOT NULL,
    CONSTRAINT staff_credentials_version_chk CHECK ((credentials_version >= 1)),
    CONSTRAINT staff_discount_ceiling_chk CHECK (((discount_ceiling_bps >= 0) AND (discount_ceiling_bps <= 10000))),
    CONSTRAINT staff_display_name_chk CHECK (((display_name = btrim(display_name)) AND (display_name <> ''::text) AND (char_length(display_name) <= 80))),
    CONSTRAINT staff_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (char_length(email) <= 200) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)))),
    CONSTRAINT staff_password_chk CHECK ((char_length(password_hash) >= 20)),
    CONSTRAINT staff_role_chk CHECK ((role = ANY (ARRAY['cashier'::text, 'vendor'::text, 'books'::text]))),
    CONSTRAINT staff_tax_free_ceiling_chk CHECK ((tax_free_ceiling_minor >= 0)),
    CONSTRAINT staff_username_chk CHECK (((username = btrim(username)) AND (username ~ '^[a-z][a-z0-9-]{0,62}$'::text))),
    CONSTRAINT staff_vendor_chk CHECK ((((role = 'vendor'::text) AND (vendor_id IS NOT NULL)) OR ((role = ANY (ARRAY['cashier'::text, 'books'::text])) AND (vendor_id IS NULL))))
);

CREATE VIEW public.stall_vendor_agreement WITH (security_barrier='true') AS
 SELECT agreement_starts_on,
    agreement_ends_on,
    payout_mode
   FROM public.vendors vendor
  WHERE (id = (NULLIF(current_setting('stall.vendor_id'::text, true), ''::text))::uuid);

CREATE VIEW public.stall_vendor_expiring WITH (security_barrier='true') AS
 SELECT item.id,
    item.code,
    item.description,
    item.expires_on
   FROM (public.items item
     CROSS JOIN public.mall mall)
  WHERE ((item.vendor_id = (NULLIF(current_setting('stall.vendor_id'::text, true), ''::text))::uuid) AND (item.quantity > 0) AND (item.expires_on IS NOT NULL) AND (item.expires_on <= (((clock_timestamp() AT TIME ZONE mall.time_zone))::date + 14)));

CREATE VIEW public.stall_vendor_items WITH (security_barrier='true') AS
 SELECT id,
    code,
    description,
    price_minor,
    quantity,
    expires_on
   FROM public.items item
  WHERE (vendor_id = (NULLIF(current_setting('stall.vendor_id'::text, true), ''::text))::uuid);

CREATE VIEW public.vendor_statement AS
 SELECT
        CASE
            WHEN (role.role = ANY (ARRAY['vendor_payable'::text, 'vendor_receivable'::text])) THEN (line.subledger_ref)::uuid
            ELSE assignment.vendor_id
        END AS vendor_id,
    journal.posting_date,
    journal.occurred_at,
    journal.journal_no,
    line.line_no,
    journal.id AS journal_id,
    journal.source_type,
    journal.posting_key,
    role.role,
    line.subledger_type,
    line.subledger_ref,
    line.debit_minor,
    line.credit_minor
   FROM (((public.journal_lines line
     JOIN public.journals journal ON (((journal.id = line.journal_id) AND (journal.book_id = line.book_id))))
     JOIN public.chart_roles role ON ((role.account_id = line.account_id)))
     LEFT JOIN public.booth_assignments assignment ON (((role.role = ANY (ARRAY['booth_rent_receivable'::text, 'booth_deposit_held'::text])) AND (line.subledger_type = 'assignment'::text) AND ((assignment.id)::text = line.subledger_ref))))
  WHERE (role.role = ANY (ARRAY['vendor_payable'::text, 'vendor_receivable'::text, 'booth_rent_receivable'::text, 'booth_deposit_held'::text]));

CREATE VIEW public.stall_vendor_payable WITH (security_barrier='true') AS
 SELECT (COALESCE(sum((credit_minor - debit_minor)), (0)::numeric))::bigint AS open_minor
   FROM public.vendor_statement line
  WHERE ((vendor_id = (NULLIF(current_setting('stall.vendor_id'::text, true), ''::text))::uuid) AND (role = 'vendor_payable'::text));

CREATE VIEW public.stall_vendor_sales WITH (security_barrier='true') AS
 SELECT sale.journal_id,
    sale.price_minor,
    sale.quantity,
    sale.commission_minor,
    journal.posting_date
   FROM ((public.sale_lines sale
     JOIN public.journals journal ON ((journal.id = sale.journal_id)))
     JOIN public.items item ON ((item.id = sale.item_id)))
  WHERE (item.vendor_id = (NULLIF(current_setting('stall.vendor_id'::text, true), ''::text))::uuid);

CREATE TABLE public.store_uses (
    id uuid DEFAULT uuidv7() NOT NULL,
    journal_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    item_id uuid,
    amount_minor bigint NOT NULL,
    description text NOT NULL,
    memo text NOT NULL,
    CONSTRAINT store_uses_amount_chk CHECK ((amount_minor > 0)),
    CONSTRAINT store_uses_description_chk CHECK (((description = btrim(description)) AND (description <> ''::text) AND (char_length(description) <= 200))),
    CONSTRAINT store_uses_memo_chk CHECK (((memo = btrim(memo)) AND (memo <> ''::text) AND (char_length(memo) <= 200)))
);

CREATE TABLE public.stored_values (
    id uuid DEFAULT uuidv7() NOT NULL,
    kind text NOT NULL,
    number text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT stored_values_kind_chk CHECK ((kind = ANY (ARRAY['gift_certificate'::text, 'gift_card'::text, 'store_credit'::text]))),
    CONSTRAINT stored_values_number_chk CHECK (((number = btrim(number)) AND (number <> ''::text) AND (char_length(number) <= 40)))
);

CREATE TABLE public.ticket_lines (
    ticket_id uuid NOT NULL,
    line_no integer NOT NULL,
    item_id uuid NOT NULL,
    price_minor bigint NOT NULL,
    quantity integer DEFAULT 1 NOT NULL,
    line_discount_kind text,
    line_discount_value bigint,
    line_discount_reason text,
    line_discount_minor bigint DEFAULT 0 NOT NULL,
    offer_id uuid,
    offer_discount_minor bigint DEFAULT 0 NOT NULL,
    store_discount_minor bigint DEFAULT 0 NOT NULL,
    CONSTRAINT ticket_lines_line_discount_chk CHECK (((line_discount_minor >= 0) AND (((line_discount_kind IS NULL) AND (line_discount_value IS NULL) AND (line_discount_reason IS NULL) AND (line_discount_minor = 0)) OR ((line_discount_kind = 'percent'::text) AND (line_discount_value > 0) AND (line_discount_value <= 10000) AND (line_discount_reason = ANY (ARRAY['manager approval'::text, 'damaged'::text, 'loyalty'::text, 'promotion'::text, 'other'::text])) AND (line_discount_minor > 0)) OR ((line_discount_kind = 'amount'::text) AND (line_discount_value > 0) AND (line_discount_reason = ANY (ARRAY['manager approval'::text, 'damaged'::text, 'loyalty'::text, 'promotion'::text, 'other'::text])) AND (line_discount_minor = line_discount_value))))),
    CONSTRAINT ticket_lines_no_chk CHECK ((line_no > 0)),
    CONSTRAINT ticket_lines_offer_chk CHECK (((offer_discount_minor >= 0) AND (store_discount_minor >= 0) AND (((offer_id IS NULL) AND (offer_discount_minor = 0) AND (store_discount_minor = 0)) OR ((offer_id IS NOT NULL) AND (((offer_discount_minor > 0) AND (store_discount_minor = 0)) OR ((store_discount_minor > 0) AND (offer_discount_minor = 0))))))),
    CONSTRAINT ticket_lines_price_chk CHECK ((price_minor > 0)),
    CONSTRAINT ticket_lines_quantity_chk CHECK ((quantity > 0))
);

CREATE TABLE public.ticket_tenders (
    ticket_id uuid NOT NULL,
    role text NOT NULL,
    amount_minor bigint NOT NULL,
    reference text,
    CONSTRAINT ticket_tenders_amount_chk CHECK ((amount_minor > 0)),
    CONSTRAINT ticket_tenders_reference_chk CHECK (((reference IS NULL) OR ((reference = btrim(reference)) AND (char_length(reference) <= 40)))),
    CONSTRAINT ticket_tenders_role_chk CHECK ((role = ANY (ARRAY['cash'::text, 'card'::text, 'checks'::text, 'gift_certificate'::text, 'gift_card'::text, 'store_credit'::text, 'vendor_draw'::text])))
);

CREATE TABLE public.tickets (
    id uuid NOT NULL,
    session_id uuid NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    posted_journal_id uuid,
    discount_kind text,
    discount_value bigint,
    discount_reason text,
    tax_waiver_reason text,
    buyer_id uuid,
    customer_id uuid,
    park_label text,
    posting_key text GENERATED ALWAYS AS (('sale:'::text || (id)::text)) STORED,
    CONSTRAINT tickets_discount_chk CHECK ((((discount_kind IS NULL) AND (discount_value IS NULL) AND (discount_reason IS NULL)) OR ((discount_kind = 'percent'::text) AND (discount_value > 0) AND (discount_value <= 10000) AND (discount_reason = ANY (ARRAY['manager approval'::text, 'damaged'::text, 'loyalty'::text, 'promotion'::text, 'other'::text]))) OR ((discount_kind = 'amount'::text) AND (discount_value > 0) AND (discount_reason = ANY (ARRAY['manager approval'::text, 'damaged'::text, 'loyalty'::text, 'promotion'::text, 'other'::text]))))),
    CONSTRAINT tickets_park_label_chk CHECK (((park_label IS NULL) OR ((park_label = btrim(park_label)) AND ((char_length(park_label) >= 1) AND (char_length(park_label) <= 40))))),
    CONSTRAINT tickets_posted_chk CHECK ((((status = ANY (ARRAY['open'::text, 'parked'::text, 'layaway'::text])) AND (posted_journal_id IS NULL)) OR ((status = 'posted'::text) AND (posted_journal_id IS NOT NULL)))),
    CONSTRAINT tickets_posting_key_chk CHECK ((posting_key ~ '^sale:[0-9a-f-]{36}$'::text)),
    CONSTRAINT tickets_status_chk CHECK ((status = ANY (ARRAY['open'::text, 'posted'::text, 'parked'::text, 'layaway'::text]))),
    CONSTRAINT tickets_waiver_chk CHECK (((tax_waiver_reason IS NULL) OR (tax_waiver_reason = ANY (ARRAY['resale'::text, 'charity'::text, 'government or school'::text, 'other'::text]))))
);

CREATE TABLE public.vendor_entry_requests (
    id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    requested_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT vendor_entry_requests_email_chk CHECK (((email = btrim(email)) AND (email <> ''::text)))
);

CREATE TABLE public.vendor_entry_tokens (
    id uuid DEFAULT uuidv7() NOT NULL,
    vendor_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    used_at timestamp with time zone,
    CONSTRAINT vendor_entry_tokens_hash_chk CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text))
);

CREATE TABLE public.vendor_letter_copies (
    letter_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    email text NOT NULL,
    sent_at timestamp with time zone,
    CONSTRAINT vendor_letter_copies_email_chk CHECK (((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200)))
);

CREATE TABLE public.vendor_letters (
    id uuid DEFAULT uuidv7() NOT NULL,
    subject text NOT NULL,
    body text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT vendor_letters_body_chk CHECK (((body = btrim(body)) AND (body <> ''::text) AND (char_length(body) <= 4000))),
    CONSTRAINT vendor_letters_subject_chk CHECK (((subject = btrim(subject)) AND (subject <> ''::text) AND (char_length(subject) <= 150) AND (subject !~ '[\r\n]'::text)))
);

CREATE TABLE public.vendor_memos (
    id uuid DEFAULT uuidv7() NOT NULL,
    journal_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    direction text NOT NULL,
    amount_minor bigint NOT NULL,
    reason text NOT NULL,
    CONSTRAINT vendor_memos_amount_chk CHECK ((amount_minor > 0)),
    CONSTRAINT vendor_memos_direction_chk CHECK ((direction = ANY (ARRAY['credit'::text, 'debit'::text]))),
    CONSTRAINT vendor_memos_reason_chk CHECK (((reason = btrim(reason)) AND (reason <> ''::text) AND (char_length(reason) <= 200)))
);

CREATE TABLE public.wait_list (
    id uuid DEFAULT uuidv7() NOT NULL,
    first_name text NOT NULL,
    last_name text NOT NULL,
    email text NOT NULL,
    phone text NOT NULL,
    width_ft integer,
    depth_ft integer,
    status text DEFAULT 'waiting'::text NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT wait_list_email_chk CHECK (((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200))),
    CONSTRAINT wait_list_first_name_chk CHECK (((first_name = btrim(first_name)) AND (first_name <> ''::text))),
    CONSTRAINT wait_list_last_name_chk CHECK (((last_name = btrim(last_name)) AND (last_name <> ''::text))),
    CONSTRAINT wait_list_notes_chk CHECK (((notes IS NULL) OR ((notes = btrim(notes)) AND (notes <> ''::text) AND (char_length(notes) <= 2000)))),
    CONSTRAINT wait_list_phone_chk CHECK (((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40))),
    CONSTRAINT wait_list_size_chk CHECK ((((width_ft IS NULL) = (depth_ft IS NULL)) AND ((width_ft IS NULL) OR ((width_ft > 0) AND (depth_ft > 0))))),
    CONSTRAINT wait_list_status_chk CHECK ((status = ANY (ARRAY['waiting'::text, 'contacted'::text, 'placed'::text, 'declined'::text])))
);

INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000010', '01900000-0000-7000-8000-000000000001', '1000', 'Cash', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:50.443136+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000011', '01900000-0000-7000-8000-000000000001', '1010', 'Bank', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:50.443673+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000012', '01900000-0000-7000-8000-000000000001', '4000', 'Commission revenue', 'revenue', 'credit', true, false, NULL, '2026-10-21 00:42:50.443696+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000013', '01900000-0000-7000-8000-000000000001', '2100', 'Sales tax payable', 'liability', 'credit', true, false, NULL, '2026-10-21 00:42:50.443701+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000014', '01900000-0000-7000-8000-000000000001', '2000', 'Vendor payable', 'liability', 'credit', true, true, 'vendor', '2026-10-21 00:42:50.443707+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000015', '01900000-0000-7000-8000-000000000001', '1200', 'Booth rent receivable', 'asset', 'debit', true, true, 'assignment', '2026-10-21 00:42:50.443713+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000016', '01900000-0000-7000-8000-000000000001', '1020', 'Card', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:50.521647+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000017', '01900000-0000-7000-8000-000000000001', '4100', 'Rent revenue', 'revenue', 'credit', true, false, NULL, '2026-10-21 00:42:50.538444+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000018', '01900000-0000-7000-8000-000000000001', '6000', 'Operating expense', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:50.610894+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000019', '01900000-0000-7000-8000-000000000001', '3000', 'Retained earnings', 'equity', 'credit', true, false, NULL, '2026-10-21 00:42:50.686443+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001c', '01900000-0000-7000-8000-000000000001', '2200', 'Gift certificates', 'liability', 'credit', true, true, 'gift_certificate', '2026-10-21 00:42:50.925665+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001f', '01900000-0000-7000-8000-000000000001', '6150', 'Cash over/short', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:50.926074+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001e', '01900000-0000-7000-8000-000000000001', '2220', 'Store credit', 'liability', 'credit', true, true, 'store_credit', '2026-10-21 00:42:50.926087+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001b', '01900000-0000-7000-8000-000000000001', '1100', 'Checks', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:50.926101+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001a', '01900000-0000-7000-8000-000000000001', '1015', 'Cash in safe', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:50.926109+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000001d', '01900000-0000-7000-8000-000000000001', '2210', 'Gift cards', 'liability', 'credit', true, true, 'gift_card', '2026-10-21 00:42:50.926116+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000020', '01900000-0000-7000-8000-000000000001', '6160', 'Cash rounding', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:51.066886+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000021', '01900000-0000-7000-8000-000000000001', '2230', 'Layaway deposits', 'liability', 'credit', true, true, 'ticket', '2026-10-21 00:42:51.140466+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000022', '01900000-0000-7000-8000-000000000001', '6100', 'Store purchases', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:51.168172+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000023', '01900000-0000-7000-8000-000000000001', '4110', 'Late fee income', 'revenue', 'credit', true, false, NULL, '2026-10-21 00:42:51.443162+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000024', '01900000-0000-7000-8000-000000000001', '6200', 'Promotion expense', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:51.504616+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000027', '01900000-0000-7000-8000-000000000001', '5000', 'Cost of goods', 'expense', 'debit', true, false, NULL, '2026-10-21 00:42:51.784291+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000026', '01900000-0000-7000-8000-000000000001', '1300', 'Inventory', 'asset', 'debit', true, false, NULL, '2026-10-21 00:42:51.784366+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000025', '01900000-0000-7000-8000-000000000001', '4120', 'Store sales', 'revenue', 'credit', true, false, NULL, '2026-10-21 00:42:51.784373+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000028', '01900000-0000-7000-8000-000000000001', '6015', 'Vendor allowance', 'expense', 'debit', true, false, NULL, '2026-10-28 06:05:55.017747+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000029', '01900000-0000-7000-8000-000000000001', '4210', 'Vendor charge', 'revenue', 'credit', true, false, NULL, '2026-10-28 06:05:55.017899+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002a', '01900000-0000-7000-8000-000000000001', '1290', 'Returned checks', 'asset', 'debit', true, false, NULL, '2026-10-28 06:05:55.615756+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002b', '01900000-0000-7000-8000-000000000001', '4220', 'Booth extras', 'revenue', 'credit', true, false, NULL, '2026-10-28 06:05:55.615876+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002c', '01900000-0000-7000-8000-000000000001', '2150', 'Booth deposits', 'liability', 'credit', true, false, NULL, '2026-10-28 06:05:55.615883+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002d', '01900000-0000-7000-8000-000000000001', '2151', 'Booth deposits held', 'liability', 'credit', true, true, 'assignment', '2026-10-28 06:05:56.044917+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002e', '01900000-0000-7000-8000-000000000001', '1210', 'Vendor receivable', 'asset', 'debit', true, true, 'vendor', '2026-10-28 06:05:57.306203+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-00000000002f', '01900000-0000-7000-8000-000000000001', '2160', 'Rent paid in advance', 'liability', 'credit', true, true, 'assignment', '2026-11-27 18:00:00+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000030', '01900000-0000-7000-8000-000000000001', '4230', 'Forfeited booth reservations', 'revenue', 'credit', true, false, NULL, '2026-11-27 18:00:00+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000031', '01900000-0000-7000-8000-000000000001', '6300', 'Bad debt', 'expense', 'debit', true, false, NULL, '2026-11-27 18:00:00+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000032', '01900000-0000-7000-8000-000000000001', '4240', 'Bad debt recovered', 'revenue', 'credit', true, false, NULL, '2026-11-27 18:00:00+00');
INSERT INTO public.accounts (id, book_id, code, name, account_type, normal_balance, is_postable, is_control, subledger_type, created_at) VALUES ('01900000-0000-7000-8000-000000000033', '01900000-0000-7000-8000-000000000001', '2400', 'Unclaimed vendor money', 'liability', 'credit', true, true, 'vendor', '2026-11-27 18:00:00+00');

INSERT INTO public.book_journal_counters (book_id, last_no) VALUES ('01900000-0000-7000-8000-000000000001', 0);

INSERT INTO public.book_payout_run_counters (book_id, last_no) VALUES ('01900000-0000-7000-8000-000000000001', 0);

INSERT INTO public.chart_roles (role, account_id) VALUES ('cash', '01900000-0000-7000-8000-000000000010');
INSERT INTO public.chart_roles (role, account_id) VALUES ('bank', '01900000-0000-7000-8000-000000000011');
INSERT INTO public.chart_roles (role, account_id) VALUES ('commission_revenue', '01900000-0000-7000-8000-000000000012');
INSERT INTO public.chart_roles (role, account_id) VALUES ('sales_tax_payable', '01900000-0000-7000-8000-000000000013');
INSERT INTO public.chart_roles (role, account_id) VALUES ('vendor_payable', '01900000-0000-7000-8000-000000000014');
INSERT INTO public.chart_roles (role, account_id) VALUES ('booth_rent_receivable', '01900000-0000-7000-8000-000000000015');
INSERT INTO public.chart_roles (role, account_id) VALUES ('card', '01900000-0000-7000-8000-000000000016');
INSERT INTO public.chart_roles (role, account_id) VALUES ('rent_revenue', '01900000-0000-7000-8000-000000000017');
INSERT INTO public.chart_roles (role, account_id) VALUES ('operating_expense', '01900000-0000-7000-8000-000000000018');
INSERT INTO public.chart_roles (role, account_id) VALUES ('retained_earnings', '01900000-0000-7000-8000-000000000019');
INSERT INTO public.chart_roles (role, account_id) VALUES ('checks', '01900000-0000-7000-8000-00000000001b');
INSERT INTO public.chart_roles (role, account_id) VALUES ('gift_certificate', '01900000-0000-7000-8000-00000000001c');
INSERT INTO public.chart_roles (role, account_id) VALUES ('store_credit', '01900000-0000-7000-8000-00000000001e');
INSERT INTO public.chart_roles (role, account_id) VALUES ('cash_over_short', '01900000-0000-7000-8000-00000000001f');
INSERT INTO public.chart_roles (role, account_id) VALUES ('gift_card', '01900000-0000-7000-8000-00000000001d');
INSERT INTO public.chart_roles (role, account_id) VALUES ('cash_in_safe', '01900000-0000-7000-8000-00000000001a');
INSERT INTO public.chart_roles (role, account_id) VALUES ('cash_rounding', '01900000-0000-7000-8000-000000000020');
INSERT INTO public.chart_roles (role, account_id) VALUES ('layaway_deposit', '01900000-0000-7000-8000-000000000021');
INSERT INTO public.chart_roles (role, account_id) VALUES ('store_purchases', '01900000-0000-7000-8000-000000000022');
INSERT INTO public.chart_roles (role, account_id) VALUES ('late_fee_income', '01900000-0000-7000-8000-000000000023');
INSERT INTO public.chart_roles (role, account_id) VALUES ('promotion_expense', '01900000-0000-7000-8000-000000000024');
INSERT INTO public.chart_roles (role, account_id) VALUES ('store_sales', '01900000-0000-7000-8000-000000000025');
INSERT INTO public.chart_roles (role, account_id) VALUES ('inventory', '01900000-0000-7000-8000-000000000026');
INSERT INTO public.chart_roles (role, account_id) VALUES ('cost_of_goods', '01900000-0000-7000-8000-000000000027');
INSERT INTO public.chart_roles (role, account_id) VALUES ('vendor_allowance', '01900000-0000-7000-8000-000000000028');
INSERT INTO public.chart_roles (role, account_id) VALUES ('vendor_charge', '01900000-0000-7000-8000-000000000029');
INSERT INTO public.chart_roles (role, account_id) VALUES ('returned_checks', '01900000-0000-7000-8000-00000000002a');
INSERT INTO public.chart_roles (role, account_id) VALUES ('booth_other_revenue', '01900000-0000-7000-8000-00000000002b');
INSERT INTO public.chart_roles (role, account_id) VALUES ('booth_deposits', '01900000-0000-7000-8000-00000000002c');
INSERT INTO public.chart_roles (role, account_id) VALUES ('booth_deposit_held', '01900000-0000-7000-8000-00000000002d');
INSERT INTO public.chart_roles (role, account_id) VALUES ('vendor_receivable', '01900000-0000-7000-8000-00000000002e');
INSERT INTO public.chart_roles (role, account_id) VALUES ('rent_paid_in_advance', '01900000-0000-7000-8000-00000000002f');
INSERT INTO public.chart_roles (role, account_id) VALUES ('forfeited_reservation_income', '01900000-0000-7000-8000-000000000030');
INSERT INTO public.chart_roles (role, account_id) VALUES ('bad_debt_expense', '01900000-0000-7000-8000-000000000031');
INSERT INTO public.chart_roles (role, account_id) VALUES ('bad_debt_recovered', '01900000-0000-7000-8000-000000000032');
INSERT INTO public.chart_roles (role, account_id) VALUES ('unclaimed_property_payable', '01900000-0000-7000-8000-000000000033');

INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'tax_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'tax_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'tax_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_revenue', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_revenue', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_revenue', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_revenue', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'rent_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'adjustment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'period_close');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_revenue', 'period_close');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'period_close');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('retained_earnings', 'period_close');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_card', 'gift_card_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'gift_card_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_certificate', 'gift_certificate_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'gift_certificate_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'gift_certificate_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'cash_drop');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash_in_safe', 'cash_drop');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'store_credit_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'gift_card_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'store_credit_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash_over_short', 'register_variance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_credit', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_certificate', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'gift_card_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'store_credit_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'gift_certificate_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_credit', 'store_credit_issue');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'register_variance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_card', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash_rounding', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('commission_revenue', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_certificate', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('sales_tax_payable', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_credit', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('gift_card', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'layaway_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'layaway_refund');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'layaway_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'layaway_refund');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('layaway_deposit', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('layaway_deposit', 'layaway_refund');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'layaway_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'layaway_refund');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('layaway_deposit', 'layaway_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'safe_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'cash_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'check_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'cash_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_purchases', 'store_purchase');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash_in_safe', 'safe_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'settlement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'store_purchase');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'check_disbursement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'settlement');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'rent_payment');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'late_fee');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('late_fee_income', 'late_fee');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'booth_correction');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('promotion_expense', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('promotion_expense', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cost_of_goods', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('inventory', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_sales', 'sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('inventory', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_sales', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cost_of_goods', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('operating_expense', 'missed_sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'missed_sale');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_allowance', 'vendor_memo');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_charge', 'vendor_memo');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'vendor_memo');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('store_purchases', 'store_use');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'store_use');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('returned_checks', 'check_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'check_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'booth_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_other_revenue', 'booth_charge');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'booth_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_deposits', 'booth_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_deposit_held', 'booth_deposit');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_receivable', 'item_return');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_receivable', 'clawback_reclass');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_receivable', 'clawback_apply');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'clawback_reclass');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'clawback_apply');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('rent_paid_in_advance', 'rent_advance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'rent_advance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('forfeited_reservation_income', 'rent_advance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bad_debt_expense', 'rent_write_off');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'rent_write_off');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bad_debt_expense', 'clawback_write_off');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_receivable', 'clawback_write_off');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('booth_rent_receivable', 'rent_write_off_recovery');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bad_debt_recovered', 'rent_write_off_recovery');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_receivable', 'clawback_write_off_recovery');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bad_debt_recovered', 'clawback_write_off_recovery');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('vendor_payable', 'payable_to_unclaimed');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('unclaimed_property_payable', 'payable_to_unclaimed');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('unclaimed_property_payable', 'unclaimed_payout');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'unclaimed_payout');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'unclaimed_payout');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('unclaimed_property_payable', 'unclaimed_remittance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('bank', 'unclaimed_remittance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('cash', 'rent_advance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('card', 'rent_advance');
INSERT INTO public.chart_source_rules (role, source_type) VALUES ('checks', 'rent_advance');

INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'vendor_payable', '2000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'cash', '1000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'bank', '1010');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'booth_rent_receivable', '1200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'sales_tax_payable', '2100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'operating_expense', '6000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'commission_revenue', '4000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'card', '1020');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'rent_revenue', '4100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'vendor_payable', '2000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'cash', '1000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'bank', '1010');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'booth_rent_receivable', '1200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'sales_tax_payable', '2100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'operating_expense', '6000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'commission_revenue', '4000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'card', '1020');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'rent_revenue', '4100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'retained_earnings', '3000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'retained_earnings', '3000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'gift_certificate', '2200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'checks', '1100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'store_credit', '2220');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'cash_over_short', '6150');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'gift_card', '2210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'cash_in_safe', '1015');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'gift_certificate', '2200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'checks', '1100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'store_credit', '2220');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'cash_over_short', '6150');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'gift_card', '2210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'cash_in_safe', '1015');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'cash_rounding', '6160');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'cash_rounding', '6160');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'layaway_deposit', '2230');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'layaway_deposit', '2230');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'store_purchases', '6100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'store_purchases', '6100');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'late_fee_income', '4110');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'late_fee_income', '4110');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'promotion_expense', '6200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'promotion_expense', '6200');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'inventory', '1300');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'store_sales', '4120');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'cost_of_goods', '5000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'store_sales', '4120');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'inventory', '1300');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'cost_of_goods', '5000');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'vendor_allowance', '6015');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'vendor_charge', '4210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'vendor_allowance', '6015');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'vendor_charge', '4210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'returned_checks', '1290');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'booth_other_revenue', '4220');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'booth_deposits', '2150');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'returned_checks', '1290');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'booth_other_revenue', '4220');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'booth_deposits', '2150');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'booth_deposit_held', '2151');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'booth_deposit_held', '2151');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'vendor_receivable', '1210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'vendor_receivable', '1210');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'rent_paid_in_advance', '2160');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'rent_paid_in_advance', '2160');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'forfeited_reservation_income', '4230');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'forfeited_reservation_income', '4230');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'bad_debt_expense', '6300');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'bad_debt_expense', '6300');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'bad_debt_recovered', '4240');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'bad_debt_recovered', '4240');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('quickbooks', 'unclaimed_property_payable', '2400');
INSERT INTO public.export_accounts (system, role, external_code) VALUES ('xero', 'unclaimed_property_payable', '2400');

INSERT INTO public.ledger_books (id, code, name, currency, currency_scale, is_default, created_at) VALUES ('01900000-0000-7000-8000-000000000001', 'mall', 'Mall', 'USD', 2, true, '2026-10-21 00:42:50.440076+00');

INSERT INTO public.mall (id, time_zone, booth_width_ft, booth_depth_ft, floor_width_ft, floor_depth_ft, commission_bps, floor_days, tax_bps, operating_mode, payout_cadence, rent_prepaid_from_prior_sales, use_color, use_category, use_size, use_condition, use_department, label_stock, use_brand, booth_rentals_enabled, rent_cycle_day, street, street2, city, state, postal, phone, email, late_fees_enabled, late_fee_grace_days, late_fee_first_minor, late_fee_next_minor, receipt_footer, consignment_enabled, store_stock_enabled, receipt_mail_via, gmail_address, gmail_app_password, late_fee_effective_on, cash_round_minor) VALUES (true, 'America/Los_Angeles', 10, 10, 120, 90, 0, NULL, 0, 'both', 'monthly', false, true, true, true, true, true, 'avery_8160', true, true, 1, NULL, NULL, NULL, NULL, NULL, NULL, NULL, false, 0, 0, 0, 'Thank you', true, false, 'server', NULL, NULL, NULL, 0);

INSERT INTO public.map_floors (id, name, sort_order) VALUES ('01a15be9-2e20-73a5-85ed-43ebc7a867f3', 'Main Floor', 0);

INSERT INTO public.registers (id, name, created_at) VALUES ('01900000-0000-7000-8000-000000000d10', 'Register', '2026-10-21 00:42:50.890252+00');

ALTER TABLE ONLY public.accounting_periods
    ADD CONSTRAINT accounting_periods_book_id_key UNIQUE (book_id, id);

ALTER TABLE ONLY public.accounting_periods
    ADD CONSTRAINT accounting_periods_book_start_key UNIQUE (book_id, starts_on);

ALTER TABLE ONLY public.accounting_periods
    ADD CONSTRAINT accounting_periods_no_overlap EXCLUDE USING gist (book_id WITH =, period_range WITH &&);

ALTER TABLE ONLY public.accounting_periods
    ADD CONSTRAINT accounting_periods_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_book_code_key UNIQUE (book_id, code);

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_book_id_key UNIQUE (book_id, id);

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.assignment_rent
    ADD CONSTRAINT assignment_rent_pkey PRIMARY KEY (assignment_id);

ALTER TABLE ONLY public.assignment_rent_rates
    ADD CONSTRAINT assignment_rent_rates_assignment_starts_key UNIQUE (assignment_id, starts_on);

ALTER TABLE ONLY public.assignment_rent_rates
    ADD CONSTRAINT assignment_rent_rates_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.audit_events
    ADD CONSTRAINT audit_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.book_journal_counters
    ADD CONSTRAINT book_journal_counters_pkey PRIMARY KEY (book_id);

ALTER TABLE ONLY public.book_payout_run_counters
    ADD CONSTRAINT book_payout_run_counters_pkey PRIMARY KEY (book_id);

ALTER TABLE ONLY public.booth_assignments
    ADD CONSTRAINT booth_assignments_no_overlap EXCLUDE USING gist (booth_id WITH =, assignment_range WITH &&);

ALTER TABLE ONLY public.booth_assignments
    ADD CONSTRAINT booth_assignments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.booth_rent_rates
    ADD CONSTRAINT booth_rent_rates_pkey PRIMARY KEY (booth_id);

ALTER TABLE ONLY public.booths
    ADD CONSTRAINT booths_code_key UNIQUE (code);

ALTER TABLE ONLY public.booths
    ADD CONSTRAINT booths_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.brands
    ADD CONSTRAINT brands_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.chart_roles
    ADD CONSTRAINT chart_roles_account_id_key UNIQUE (account_id);

ALTER TABLE ONLY public.chart_roles
    ADD CONSTRAINT chart_roles_pkey PRIMARY KEY (role);

ALTER TABLE ONLY public.chart_source_rules
    ADD CONSTRAINT chart_source_rules_pkey PRIMARY KEY (role, source_type);

ALTER TABLE ONLY public.colors
    ADD CONSTRAINT colors_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.commission_rules
    ADD CONSTRAINT commission_rules_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.conditions
    ADD CONSTRAINT conditions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.export_accounts
    ADD CONSTRAINT export_accounts_pkey PRIMARY KEY (system, role);

ALTER TABLE ONLY public.floor_findings
    ADD CONSTRAINT floor_findings_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_item_id_key UNIQUE (item_id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_journal_id_key UNIQUE (journal_id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.item_dispositions
    ADD CONSTRAINT item_dispositions_item_id_key UNIQUE (item_id);

ALTER TABLE ONLY public.item_dispositions
    ADD CONSTRAINT item_dispositions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.item_floors
    ADD CONSTRAINT item_floors_pkey PRIMARY KEY (item_id);

ALTER TABLE ONLY public.item_photos
    ADD CONSTRAINT item_photos_pkey PRIMARY KEY (item_id);

ALTER TABLE ONLY public.item_price_events
    ADD CONSTRAINT item_price_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.item_price_events
    ADD CONSTRAINT item_price_events_step_key UNIQUE (item_id, step_id);

ALTER TABLE ONLY public.item_returns
    ADD CONSTRAINT item_returns_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.job_mail_sent
    ADD CONSTRAINT job_mail_sent_pkey PRIMARY KEY (kind, mail_date, email);

ALTER TABLE ONLY public.journal_cash_tendered
    ADD CONSTRAINT journal_cash_tendered_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_journal_line_key UNIQUE (journal_id, line_no);

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_book_no_key UNIQUE (book_id, journal_no);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_id_book_key UNIQUE (id, book_id);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.ledger_books
    ADD CONSTRAINT ledger_books_code_key UNIQUE (code);

ALTER TABLE ONLY public.ledger_books
    ADD CONSTRAINT ledger_books_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.mall
    ADD CONSTRAINT mall_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.mall_sales
    ADD CONSTRAINT mall_sales_no_overlap EXCLUDE USING gist (daterange(starts_on, ends_on, '[]'::text) WITH &&);

ALTER TABLE ONLY public.mall_sales
    ADD CONSTRAINT mall_sales_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.map_floors
    ADD CONSTRAINT map_floors_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.markdown_proposals
    ADD CONSTRAINT markdown_proposals_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.markdown_steps
    ADD CONSTRAINT markdown_steps_days_key UNIQUE (days_on_floor);

ALTER TABLE ONLY public.markdown_steps
    ADD CONSTRAINT markdown_steps_percent_key UNIQUE (percent);

ALTER TABLE ONLY public.markdown_steps
    ADD CONSTRAINT markdown_steps_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.missed_sales
    ADD CONSTRAINT missed_sales_journal_key UNIQUE (journal_id);

ALTER TABLE ONLY public.missed_sales
    ADD CONSTRAINT missed_sales_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.offers
    ADD CONSTRAINT offers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.override_sign_in_failures
    ADD CONSTRAINT override_sign_in_failures_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.payout_run_journals
    ADD CONSTRAINT payout_run_journals_pkey PRIMARY KEY (run_id, journal_id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_run_vendor_key UNIQUE (run_id, vendor_id);

ALTER TABLE ONLY public.payout_run_sales
    ADD CONSTRAINT payout_run_sales_pkey PRIMARY KEY (run_id, journal_id, line_no);

ALTER TABLE ONLY public.payout_runs
    ADD CONSTRAINT payout_runs_book_id_key UNIQUE (book_id, id);

ALTER TABLE ONLY public.payout_runs
    ADD CONSTRAINT payout_runs_book_no_key UNIQUE (book_id, run_no);

ALTER TABLE ONLY public.payout_runs
    ADD CONSTRAINT payout_runs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.pickups
    ADD CONSTRAINT pickups_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.register_checks
    ADD CONSTRAINT register_checks_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.register_session_posts
    ADD CONSTRAINT register_session_posts_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.register_sessions
    ADD CONSTRAINT register_sessions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.register_snaps
    ADD CONSTRAINT register_snaps_key_key UNIQUE (posting_key);

ALTER TABLE ONLY public.register_snaps
    ADD CONSTRAINT register_snaps_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.registers
    ADD CONSTRAINT registers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.sale_lines
    ADD CONSTRAINT sale_lines_item_key UNIQUE (journal_id, item_id);

ALTER TABLE ONLY public.sale_lines
    ADD CONSTRAINT sale_lines_pkey PRIMARY KEY (journal_id, line_no);

ALTER TABLE ONLY public.saved_reports
    ADD CONSTRAINT saved_reports_name_key UNIQUE (name);

ALTER TABLE ONLY public.saved_reports
    ADD CONSTRAINT saved_reports_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (filename);

ALTER TABLE ONLY public.sizes
    ADD CONSTRAINT sizes_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.store_uses
    ADD CONSTRAINT store_uses_journal_key UNIQUE (journal_id);

ALTER TABLE ONLY public.store_uses
    ADD CONSTRAINT store_uses_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.stored_values
    ADD CONSTRAINT stored_values_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.ticket_lines
    ADD CONSTRAINT ticket_lines_item_key UNIQUE (ticket_id, item_id);

ALTER TABLE ONLY public.ticket_lines
    ADD CONSTRAINT ticket_lines_pkey PRIMARY KEY (ticket_id, line_no);

ALTER TABLE ONLY public.ticket_tenders
    ADD CONSTRAINT ticket_tenders_pkey PRIMARY KEY (ticket_id, role);

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_posting_key_key UNIQUE (posting_key);

ALTER TABLE ONLY public.vendor_entry_requests
    ADD CONSTRAINT vendor_entry_requests_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.vendor_entry_tokens
    ADD CONSTRAINT vendor_entry_tokens_hash_key UNIQUE (token_hash);

ALTER TABLE ONLY public.vendor_entry_tokens
    ADD CONSTRAINT vendor_entry_tokens_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.vendor_letter_copies
    ADD CONSTRAINT vendor_letter_copies_pkey PRIMARY KEY (letter_id, vendor_id);

ALTER TABLE ONLY public.vendor_letters
    ADD CONSTRAINT vendor_letters_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.vendor_memos
    ADD CONSTRAINT vendor_memos_journal_key UNIQUE (journal_id);

ALTER TABLE ONLY public.vendor_memos
    ADD CONSTRAINT vendor_memos_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.vendors
    ADD CONSTRAINT vendors_code_key UNIQUE (code);

ALTER TABLE ONLY public.vendors
    ADD CONSTRAINT vendors_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.wait_list
    ADD CONSTRAINT wait_list_pkey PRIMARY KEY (id);

CREATE INDEX assignment_rent_rates_assignment_idx ON public.assignment_rent_rates USING btree (assignment_id, starts_on DESC);

CREATE UNIQUE INDEX brands_name_key ON public.brands USING btree (lower(name));

CREATE UNIQUE INDEX categories_name_key ON public.categories USING btree (lower(name));

CREATE UNIQUE INDEX colors_name_key ON public.colors USING btree (lower(name));

CREATE UNIQUE INDEX conditions_name_key ON public.conditions USING btree (lower(name));

CREATE UNIQUE INDEX departments_name_key ON public.departments USING btree (lower(name));

CREATE UNIQUE INDEX items_barcode_key ON public.items USING btree (lower(barcode));

CREATE UNIQUE INDEX items_code_key ON public.items USING btree (lower(code));

CREATE INDEX journal_lines_account_subledger_idx ON public.journal_lines USING btree (account_id, subledger_type, subledger_ref);

CREATE INDEX journals_book_key_lookup ON public.journals USING btree (book_id, posting_key);

CREATE UNIQUE INDEX journals_one_reversal ON public.journals USING btree (reverses_journal_id) WHERE (reverses_journal_id IS NOT NULL);

CREATE INDEX journals_period_idx ON public.journals USING btree (book_id, period_id);

CREATE INDEX journals_posting_date_idx ON public.journals USING btree (book_id, posting_date);

CREATE INDEX journals_source_idx ON public.journals USING btree (source_type, source_reference);

CREATE UNIQUE INDEX ledger_books_one_default ON public.ledger_books USING btree (is_default) WHERE is_default;

CREATE UNIQUE INDEX map_floors_name_key ON public.map_floors USING btree (lower(name));

CREATE INDEX override_sign_in_failures_window ON public.override_sign_in_failures USING btree (username, failed_at);

CREATE UNIQUE INDEX payout_runs_one_draft_window ON public.payout_runs USING btree (book_id, sales_from, sales_to, COALESCE(rent_month, '0001-01-01'::date)) WHERE ((status = 'draft'::text) AND (reverses_run_id IS NULL) AND (kind = 'batch'::text));

CREATE UNIQUE INDEX register_sessions_one_open ON public.register_sessions USING btree (register_id) WHERE (closed_at IS NULL);

CREATE UNIQUE INDEX registers_name_key ON public.registers USING btree (lower(name));

CREATE UNIQUE INDEX sizes_name_key ON public.sizes USING btree (lower(name));

CREATE UNIQUE INDEX staff_username_key ON public.staff USING btree (lower(username));

CREATE UNIQUE INDEX stored_values_number_key ON public.stored_values USING btree (kind, lower(number));

CREATE UNIQUE INDEX tickets_one_open ON public.tickets USING btree (session_id) WHERE (status = 'open'::text);

CREATE UNIQUE INDEX wait_list_open_email_key ON public.wait_list USING btree (lower(email)) WHERE (status = ANY (ARRAY['waiting'::text, 'contacted'::text]));

CREATE TRIGGER accounting_periods_before_closed BEFORE INSERT ON public.accounting_periods FOR EACH ROW EXECUTE FUNCTION public.stall_reject_period_before_closed();

CREATE TRIGGER accounting_periods_export_tie BEFORE UPDATE OF status ON public.accounting_periods FOR EACH ROW EXECUTE FUNCTION public.stall_guard_period_export();

CREATE TRIGGER accounting_periods_frozen BEFORE DELETE OR UPDATE ON public.accounting_periods FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_period_change();

CREATE TRIGGER accounting_periods_no_truncate BEFORE TRUNCATE ON public.accounting_periods FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.accounting_periods ENABLE ALWAYS TRIGGER accounting_periods_no_truncate;

CREATE TRIGGER accounts_chart_frozen BEFORE UPDATE OF book_id, code, account_type, normal_balance, is_postable, is_control, subledger_type ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.stall_reject_chart_account_change();

CREATE TRIGGER accounts_chart_no_delete BEFORE DELETE ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.stall_reject_chart_account_delete();

ALTER TABLE public.accounts ENABLE ALWAYS TRIGGER accounts_chart_no_delete;

CREATE TRIGGER accounts_no_truncate BEFORE TRUNCATE ON public.accounts FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.accounts ENABLE ALWAYS TRIGGER accounts_no_truncate;

CREATE TRIGGER accounts_posted_frozen BEFORE UPDATE OF book_id, is_postable, is_control, subledger_type, account_type, normal_balance, code ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_account_change();

CREATE TRIGGER assignment_rent_frozen_after_charge BEFORE DELETE OR UPDATE ON public.assignment_rent FOR EACH ROW EXECUTE FUNCTION public.stall_reject_assignment_rent_rewrite();

CREATE TRIGGER assignment_rent_no_truncate BEFORE TRUNCATE ON public.assignment_rent FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.assignment_rent ENABLE ALWAYS TRIGGER assignment_rent_no_truncate;

CREATE TRIGGER assignment_rent_rates_append_only BEFORE DELETE OR UPDATE ON public.assignment_rent_rates FOR EACH ROW EXECUTE FUNCTION public.stall_reject_assignment_rent_rate_rewrite();

ALTER TABLE public.assignment_rent_rates ENABLE ALWAYS TRIGGER assignment_rent_rates_append_only;

CREATE TRIGGER assignment_rent_rates_no_truncate BEFORE TRUNCATE ON public.assignment_rent_rates FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.assignment_rent_rates ENABLE ALWAYS TRIGGER assignment_rent_rates_no_truncate;

CREATE TRIGGER assignment_rent_seed_rate AFTER INSERT ON public.assignment_rent FOR EACH ROW EXECUTE FUNCTION public.stall_seed_assignment_rent_rate();

CREATE TRIGGER audit_events_no_delete BEFORE DELETE OR UPDATE ON public.audit_events FOR EACH ROW EXECUTE FUNCTION public.stall_reject_audit_write();

ALTER TABLE public.audit_events ENABLE ALWAYS TRIGGER audit_events_no_delete;

CREATE TRIGGER audit_events_no_truncate BEFORE TRUNCATE ON public.audit_events FOR EACH STATEMENT EXECUTE FUNCTION public.stall_reject_audit_write();

ALTER TABLE public.audit_events ENABLE ALWAYS TRIGGER audit_events_no_truncate;

CREATE TRIGGER booth_assignments_append_only BEFORE DELETE OR UPDATE ON public.booth_assignments FOR EACH ROW EXECUTE FUNCTION public.stall_reject_assignment_rewrite();

ALTER TABLE public.booth_assignments ENABLE ALWAYS TRIGGER booth_assignments_append_only;

CREATE TRIGGER booth_assignments_no_truncate BEFORE TRUNCATE ON public.booth_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.booth_assignments ENABLE ALWAYS TRIGGER booth_assignments_no_truncate;

CREATE TRIGGER booth_rent_rates_no_truncate BEFORE TRUNCATE ON public.booth_rent_rates FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.booth_rent_rates ENABLE ALWAYS TRIGGER booth_rent_rates_no_truncate;

CREATE TRIGGER booths_floor_id BEFORE UPDATE OF floor_id ON public.booths FOR EACH ROW EXECUTE FUNCTION public.stall_reject_booth_place();

ALTER TABLE public.booths ENABLE ALWAYS TRIGGER booths_floor_id;

CREATE TRIGGER booths_no_truncate BEFORE TRUNCATE ON public.booths FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.booths ENABLE ALWAYS TRIGGER booths_no_truncate;

CREATE TRIGGER booths_on_floor BEFORE INSERT OR UPDATE OF x_ft, z_ft, width_ft, depth_ft ON public.booths FOR EACH ROW EXECUTE FUNCTION public.stall_reject_booth_place();

ALTER TABLE public.booths ENABLE ALWAYS TRIGGER booths_on_floor;

CREATE TRIGGER booths_referenced_no_delete BEFORE DELETE ON public.booths FOR EACH ROW EXECUTE FUNCTION public.stall_reject_referenced_party_delete();

ALTER TABLE public.booths ENABLE ALWAYS TRIGGER booths_referenced_no_delete;

CREATE TRIGGER brands_no_truncate BEFORE TRUNCATE ON public.brands FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.brands ENABLE ALWAYS TRIGGER brands_no_truncate;

CREATE TRIGGER categories_no_truncate BEFORE TRUNCATE ON public.categories FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.categories ENABLE ALWAYS TRIGGER categories_no_truncate;

CREATE TRIGGER chart_roles_frozen BEFORE DELETE OR UPDATE ON public.chart_roles FOR EACH ROW EXECUTE FUNCTION public.stall_reject_chart_role_change();

CREATE TRIGGER chart_roles_no_truncate BEFORE TRUNCATE ON public.chart_roles FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.chart_roles ENABLE ALWAYS TRIGGER chart_roles_no_truncate;

CREATE TRIGGER chart_source_rules_no_truncate BEFORE TRUNCATE ON public.chart_source_rules FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.chart_source_rules ENABLE ALWAYS TRIGGER chart_source_rules_no_truncate;

CREATE TRIGGER colors_no_truncate BEFORE TRUNCATE ON public.colors FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.colors ENABLE ALWAYS TRIGGER colors_no_truncate;

CREATE TRIGGER commission_rules_guard BEFORE INSERT OR UPDATE ON public.commission_rules FOR EACH ROW EXECUTE FUNCTION public.stall_guard_commission_rule();

CREATE TRIGGER conditions_no_truncate BEFORE TRUNCATE ON public.conditions FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.conditions ENABLE ALWAYS TRIGGER conditions_no_truncate;

CREATE TRIGGER customers_no_truncate BEFORE TRUNCATE ON public.customers FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.customers ENABLE ALWAYS TRIGGER customers_no_truncate;

CREATE TRIGGER departments_no_truncate BEFORE TRUNCATE ON public.departments FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.departments ENABLE ALWAYS TRIGGER departments_no_truncate;

CREATE TRIGGER item_buys_apply BEFORE INSERT ON public.item_buys FOR EACH ROW EXECUTE FUNCTION public.stall_apply_item_buy();

CREATE TRIGGER item_buys_no_truncate BEFORE TRUNCATE ON public.item_buys FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_buys ENABLE ALWAYS TRIGGER item_buys_no_truncate;

CREATE TRIGGER item_buys_store_use_no_delete BEFORE INSERT ON public.item_buys FOR EACH ROW EXECUTE FUNCTION public.stall_reject_buy_of_store_use();

ALTER TABLE public.item_buys ENABLE ALWAYS TRIGGER item_buys_store_use_no_delete;

CREATE TRIGGER item_dispositions_apply BEFORE INSERT ON public.item_dispositions FOR EACH ROW EXECUTE FUNCTION public.stall_apply_disposition();

CREATE TRIGGER item_dispositions_no_truncate BEFORE TRUNCATE ON public.item_dispositions FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_dispositions ENABLE ALWAYS TRIGGER item_dispositions_no_truncate;

CREATE TRIGGER item_photos_no_truncate BEFORE TRUNCATE ON public.item_photos FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_photos ENABLE ALWAYS TRIGGER item_photos_no_truncate;

CREATE TRIGGER item_price_events_apply BEFORE INSERT ON public.item_price_events FOR EACH ROW EXECUTE FUNCTION public.stall_apply_markdown();

CREATE TRIGGER item_price_events_no_truncate BEFORE TRUNCATE ON public.item_price_events FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_price_events ENABLE ALWAYS TRIGGER item_price_events_no_truncate;

CREATE TRIGGER item_returns_no_delete BEFORE INSERT OR DELETE OR UPDATE ON public.item_returns FOR EACH ROW EXECUTE FUNCTION public.stall_assert_item_return();

ALTER TABLE public.item_returns ENABLE ALWAYS TRIGGER item_returns_no_delete;

CREATE TRIGGER item_returns_no_truncate BEFORE TRUNCATE ON public.item_returns FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_returns ENABLE ALWAYS TRIGGER item_returns_no_truncate;

CREATE TRIGGER items_disabled_attribute BEFORE INSERT OR UPDATE OF color_id, category_id, size_id, condition_id, department_id ON public.items FOR EACH ROW EXECUTE FUNCTION public.items_reject_disabled_attribute();

CREATE TRIGGER items_disabled_brand BEFORE INSERT OR UPDATE OF brand_id ON public.items FOR EACH ROW EXECUTE FUNCTION public.items_reject_disabled_brand();

CREATE TRIGGER items_no_truncate BEFORE TRUNCATE ON public.items FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.items ENABLE ALWAYS TRIGGER items_no_truncate;

CREATE TRIGGER items_placement BEFORE INSERT OR UPDATE OF placement, vendor_id, commission_bps, expires_on, cost_minor ON public.items FOR EACH ROW EXECUTE FUNCTION public.stall_guard_item_placement();

CREATE TRIGGER journal_lines_account BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_line_account();

CREATE TRIGGER journal_lines_append_only BEFORE DELETE OR UPDATE ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_mutation();

ALTER TABLE public.journal_lines ENABLE ALWAYS TRIGGER journal_lines_append_only;

CREATE TRIGGER journal_lines_booth_deposit_append_only AFTER INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_booth_deposit_overdraw();

ALTER TABLE public.journal_lines ENABLE ALWAYS TRIGGER journal_lines_booth_deposit_append_only;

CREATE TRIGGER journal_lines_control_source BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.stall_reject_control_source();

CREATE TRIGGER journal_lines_no_truncate BEFORE TRUNCATE ON public.journal_lines FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.journal_lines ENABLE ALWAYS TRIGGER journal_lines_no_truncate;

CREATE TRIGGER journal_lines_seal BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_line_after_post();

CREATE TRIGGER journal_lines_subledger_identity BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.stall_reject_unknown_subledger();

CREATE CONSTRAINT TRIGGER journals_adjustment AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_adjustment();

CREATE TRIGGER journals_append_only BEFORE DELETE OR UPDATE ON public.journals FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_mutation();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_append_only;

CREATE CONSTRAINT TRIGGER journals_balanced AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.ledger_assert_journal_balance();

CREATE CONSTRAINT TRIGGER journals_cash_drop_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_cash_drop();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_cash_drop_no_delete;

CREATE CONSTRAINT TRIGGER journals_clawback_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_clawback();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_clawback_no_delete;

CREATE TRIGGER journals_closed_payout_window AFTER INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_reject_closed_payout_window();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_closed_payout_window;

CREATE TRIGGER journals_context BEFORE INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_journal_context();

CREATE CONSTRAINT TRIGGER journals_disbursement AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_disbursement();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_disbursement;

CREATE CONSTRAINT TRIGGER journals_item_return AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_item_return();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_item_return;

CREATE CONSTRAINT TRIGGER journals_layaway_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_layaway();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_layaway_no_delete;

CREATE TRIGGER journals_live_key BEFORE INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_reject_live_posting_key();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_live_key;

CREATE CONSTRAINT TRIGGER journals_missed_sale_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_missed_sale();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_missed_sale_no_delete;

CREATE TRIGGER journals_missed_sale_restore AFTER INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_restore_missed_sale();

CREATE TRIGGER journals_no_truncate BEFORE TRUNCATE ON public.journals FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_no_truncate;

CREATE CONSTRAINT TRIGGER journals_opening AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_opening();

CREATE TRIGGER journals_opening_key BEFORE INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_reject_duplicate_opening();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_opening_key;

CREATE CONSTRAINT TRIGGER journals_payable_floor_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_subledger_non_negative();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_payable_floor_no_delete;

CREATE CONSTRAINT TRIGGER journals_payout AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_payout();

CREATE CONSTRAINT TRIGGER journals_period_close AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_period_close();

CREATE CONSTRAINT TRIGGER journals_register_session AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_register_session();

CREATE CONSTRAINT TRIGGER journals_register_variance_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_register_variance();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_register_variance_no_delete;

CREATE CONSTRAINT TRIGGER journals_rent_charge AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_rent_charge();

CREATE CONSTRAINT TRIGGER journals_rent_payment AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_rent_payment();

CREATE TRIGGER journals_restore_on_hand AFTER INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_restore_on_hand();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_restore_on_hand;

CREATE CONSTRAINT TRIGGER journals_reversal_shape AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.ledger_assert_reversal();

CREATE CONSTRAINT TRIGGER journals_sale_shape AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_sale_shape();

CREATE CONSTRAINT TRIGGER journals_settlement AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_settlement();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_settlement;

CREATE CONSTRAINT TRIGGER journals_store_purchase AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_store_purchase();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_store_purchase;

CREATE CONSTRAINT TRIGGER journals_store_use_no_delete AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_store_use();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_store_use_no_delete;

CREATE TRIGGER journals_store_use_restore_no_delete AFTER INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_restore_store_use();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_store_use_restore_no_delete;

CREATE CONSTRAINT TRIGGER journals_stored_value_issue AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_stored_value_issue();

CREATE CONSTRAINT TRIGGER journals_subledger_non_negative AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_subledger_non_negative();

CREATE CONSTRAINT TRIGGER journals_tax_payment AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_tax_payment();

CREATE TRIGGER journals_vendor_memo_once AFTER INSERT ON public.journals FOR EACH ROW EXECUTE FUNCTION public.stall_reject_second_vendor_memo();

CREATE CONSTRAINT TRIGGER journals_vendor_memo_shape AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_vendor_memo();

CREATE TRIGGER ledger_books_currency_frozen BEFORE UPDATE OF currency, currency_scale ON public.ledger_books FOR EACH ROW EXECUTE FUNCTION public.ledger_reject_book_currency();

CREATE TRIGGER ledger_books_journal_counter AFTER INSERT ON public.ledger_books FOR EACH ROW EXECUTE FUNCTION public.ledger_seed_journal_counter();

CREATE TRIGGER ledger_books_no_truncate BEFORE TRUNCATE ON public.ledger_books FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.ledger_books ENABLE ALWAYS TRIGGER ledger_books_no_truncate;

CREATE TRIGGER ledger_books_one_book BEFORE INSERT ON public.ledger_books FOR EACH ROW EXECUTE FUNCTION public.stall_reject_second_book();

CREATE TRIGGER mall_floor BEFORE UPDATE OF booth_width_ft, booth_depth_ft, floor_width_ft, floor_depth_ft ON public.mall FOR EACH ROW EXECUTE FUNCTION public.stall_reject_floor_change();

ALTER TABLE public.mall ENABLE ALWAYS TRIGGER mall_floor;

CREATE TRIGGER mall_no_delete BEFORE DELETE ON public.mall FOR EACH ROW EXECUTE FUNCTION public.mall_reject_delete();

ALTER TABLE public.mall ENABLE ALWAYS TRIGGER mall_no_delete;

CREATE TRIGGER mall_no_truncate BEFORE TRUNCATE ON public.mall FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.mall ENABLE ALWAYS TRIGGER mall_no_truncate;

CREATE TRIGGER mall_rent_policy BEFORE UPDATE OF rent_cycle_day, booth_rentals_enabled ON public.mall FOR EACH ROW EXECUTE FUNCTION public.stall_reject_rent_policy();

CREATE TRIGGER mall_shop_capabilities BEFORE INSERT OR UPDATE OF floor_days, consignment_enabled, booth_rentals_enabled, store_stock_enabled ON public.mall FOR EACH ROW EXECUTE FUNCTION public.stall_guard_shop_capabilities();

CREATE TRIGGER mall_stock_on_hand BEFORE UPDATE OF consignment_enabled, store_stock_enabled ON public.mall FOR EACH ROW EXECUTE FUNCTION public.stall_guard_capabilities_stock();

CREATE TRIGGER mall_zone BEFORE INSERT OR UPDATE OF time_zone ON public.mall FOR EACH ROW EXECUTE FUNCTION public.mall_reject_zone();

CREATE TRIGGER map_floors_limit BEFORE INSERT ON public.map_floors FOR EACH ROW EXECUTE FUNCTION public.stall_reject_map_floor_insert();

ALTER TABLE public.map_floors ENABLE ALWAYS TRIGGER map_floors_limit;

CREATE TRIGGER map_floors_no_delete BEFORE DELETE ON public.map_floors FOR EACH ROW EXECUTE FUNCTION public.stall_reject_map_floor_delete();

ALTER TABLE public.map_floors ENABLE ALWAYS TRIGGER map_floors_no_delete;

CREATE TRIGGER markdown_steps_no_truncate BEFORE TRUNCATE ON public.markdown_steps FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.markdown_steps ENABLE ALWAYS TRIGGER markdown_steps_no_truncate;

CREATE TRIGGER markdown_steps_order BEFORE INSERT OR UPDATE ON public.markdown_steps FOR EACH ROW EXECUTE FUNCTION public.stall_guard_markdown_step();

CREATE TRIGGER missed_sales_apply_no_delete BEFORE INSERT ON public.missed_sales FOR EACH ROW EXECUTE FUNCTION public.stall_apply_missed_sale();

ALTER TABLE public.missed_sales ENABLE ALWAYS TRIGGER missed_sales_apply_no_delete;

CREATE TRIGGER missed_sales_no_delete BEFORE DELETE OR UPDATE ON public.missed_sales FOR EACH ROW EXECUTE FUNCTION public.stall_reject_missed_sale_write();

ALTER TABLE public.missed_sales ENABLE ALWAYS TRIGGER missed_sales_no_delete;

CREATE TRIGGER missed_sales_no_truncate BEFORE TRUNCATE ON public.missed_sales FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.missed_sales ENABLE ALWAYS TRIGGER missed_sales_no_truncate;

CREATE TRIGGER offers_guard BEFORE INSERT OR DELETE OR UPDATE ON public.offers FOR EACH ROW EXECUTE FUNCTION public.stall_assert_offer();

ALTER TABLE public.offers ENABLE ALWAYS TRIGGER offers_guard;

CREATE TRIGGER offers_no_truncate BEFORE TRUNCATE ON public.offers FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.offers ENABLE ALWAYS TRIGGER offers_no_truncate;

CREATE TRIGGER payout_run_journals_append_only BEFORE DELETE OR UPDATE ON public.payout_run_journals FOR EACH ROW EXECUTE FUNCTION public.stall_reject_run_journal_change();

ALTER TABLE public.payout_run_journals ENABLE ALWAYS TRIGGER payout_run_journals_append_only;

CREATE TRIGGER payout_run_journals_no_truncate BEFORE TRUNCATE ON public.payout_run_journals FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.payout_run_journals ENABLE ALWAYS TRIGGER payout_run_journals_no_truncate;

CREATE TRIGGER payout_run_lines_frozen BEFORE DELETE OR UPDATE ON public.payout_run_lines FOR EACH ROW EXECUTE FUNCTION public.stall_reject_posted_run_line();

ALTER TABLE public.payout_run_lines ENABLE ALWAYS TRIGGER payout_run_lines_frozen;

CREATE TRIGGER payout_run_lines_no_truncate BEFORE TRUNCATE ON public.payout_run_lines FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.payout_run_lines ENABLE ALWAYS TRIGGER payout_run_lines_no_truncate;

CREATE TRIGGER payout_run_sales_frozen BEFORE DELETE OR UPDATE ON public.payout_run_sales FOR EACH ROW EXECUTE FUNCTION public.stall_reject_posted_run_sale();

ALTER TABLE public.payout_run_sales ENABLE ALWAYS TRIGGER payout_run_sales_frozen;

CREATE TRIGGER payout_run_sales_no_truncate BEFORE TRUNCATE ON public.payout_run_sales FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.payout_run_sales ENABLE ALWAYS TRIGGER payout_run_sales_no_truncate;

CREATE TRIGGER payout_runs_assign_no BEFORE INSERT ON public.payout_runs FOR EACH ROW EXECUTE FUNCTION public.stall_assign_payout_run_no();

ALTER TABLE public.payout_runs ENABLE ALWAYS TRIGGER payout_runs_assign_no;

CREATE TRIGGER payout_runs_no_truncate BEFORE TRUNCATE ON public.payout_runs FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.payout_runs ENABLE ALWAYS TRIGGER payout_runs_no_truncate;

CREATE TRIGGER payout_runs_rent_period BEFORE INSERT OR UPDATE OF rent_month ON public.payout_runs FOR EACH ROW EXECUTE FUNCTION public.stall_reject_payout_rent_month();

CREATE TRIGGER payout_runs_status BEFORE DELETE OR UPDATE ON public.payout_runs FOR EACH ROW EXECUTE FUNCTION public.stall_reject_run_status();

ALTER TABLE public.payout_runs ENABLE ALWAYS TRIGGER payout_runs_status;

CREATE TRIGGER register_checks_append_only BEFORE UPDATE ON public.register_checks FOR EACH ROW EXECUTE FUNCTION public.stall_reject_register_check();

ALTER TABLE public.register_checks ENABLE ALWAYS TRIGGER register_checks_append_only;

CREATE TRIGGER register_checks_disbursement_number BEFORE INSERT ON public.register_checks FOR EACH ROW EXECUTE FUNCTION public.stall_reject_duplicate_disbursement_check();

ALTER TABLE public.register_checks ENABLE ALWAYS TRIGGER register_checks_disbursement_number;

CREATE TRIGGER register_checks_no_delete BEFORE DELETE ON public.register_checks FOR EACH ROW EXECUTE FUNCTION public.stall_reject_register_check();

ALTER TABLE public.register_checks ENABLE ALWAYS TRIGGER register_checks_no_delete;

CREATE TRIGGER register_checks_no_truncate BEFORE TRUNCATE ON public.register_checks FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.register_checks ENABLE ALWAYS TRIGGER register_checks_no_truncate;

CREATE TRIGGER register_session_posts_append_only BEFORE INSERT OR UPDATE ON public.register_session_posts FOR EACH ROW EXECUTE FUNCTION public.stall_reject_session_post();

ALTER TABLE public.register_session_posts ENABLE ALWAYS TRIGGER register_session_posts_append_only;

CREATE TRIGGER register_session_posts_no_delete BEFORE DELETE ON public.register_session_posts FOR EACH ROW EXECUTE FUNCTION public.stall_reject_session_post();

ALTER TABLE public.register_session_posts ENABLE ALWAYS TRIGGER register_session_posts_no_delete;

CREATE TRIGGER register_session_posts_no_truncate BEFORE TRUNCATE ON public.register_session_posts FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.register_session_posts ENABLE ALWAYS TRIGGER register_session_posts_no_truncate;

CREATE TRIGGER register_sessions_append_only BEFORE INSERT OR UPDATE ON public.register_sessions FOR EACH ROW EXECUTE FUNCTION public.stall_reject_session_rewrite();

ALTER TABLE public.register_sessions ENABLE ALWAYS TRIGGER register_sessions_append_only;

CREATE TRIGGER register_sessions_close_no_delete BEFORE UPDATE ON public.register_sessions FOR EACH ROW EXECUTE FUNCTION public.stall_assert_register_close();

ALTER TABLE public.register_sessions ENABLE ALWAYS TRIGGER register_sessions_close_no_delete;

CREATE TRIGGER register_sessions_no_delete BEFORE DELETE ON public.register_sessions FOR EACH ROW EXECUTE FUNCTION public.stall_reject_session_rewrite();

ALTER TABLE public.register_sessions ENABLE ALWAYS TRIGGER register_sessions_no_delete;

CREATE TRIGGER register_sessions_no_truncate BEFORE TRUNCATE ON public.register_sessions FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.register_sessions ENABLE ALWAYS TRIGGER register_sessions_no_truncate;

CREATE TRIGGER register_sessions_open_ticket_no_delete BEFORE UPDATE ON public.register_sessions FOR EACH ROW EXECUTE FUNCTION public.stall_reject_close_with_open_ticket();

ALTER TABLE public.register_sessions ENABLE ALWAYS TRIGGER register_sessions_open_ticket_no_delete;

CREATE TRIGGER registers_last_no_delete BEFORE DELETE ON public.registers FOR EACH ROW EXECUTE FUNCTION public.stall_reject_last_register();

ALTER TABLE public.registers ENABLE ALWAYS TRIGGER registers_last_no_delete;

CREATE TRIGGER registers_no_truncate BEFORE TRUNCATE ON public.registers FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.registers ENABLE ALWAYS TRIGGER registers_no_truncate;

CREATE TRIGGER sale_lines_00_price BEFORE INSERT ON public.sale_lines FOR EACH ROW EXECUTE FUNCTION public.stall_apply_snap_price();

CREATE TRIGGER sale_lines_00_rate BEFORE INSERT ON public.sale_lines FOR EACH ROW EXECUTE FUNCTION public.stall_apply_commission_rate();

CREATE TRIGGER sale_lines_append_only BEFORE INSERT OR DELETE OR UPDATE ON public.sale_lines FOR EACH ROW EXECUTE FUNCTION public.stall_assert_sale_shape();

ALTER TABLE public.sale_lines ENABLE ALWAYS TRIGGER sale_lines_append_only;

CREATE TRIGGER sale_lines_no_truncate BEFORE TRUNCATE ON public.sale_lines FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.sale_lines ENABLE ALWAYS TRIGGER sale_lines_no_truncate;

CREATE CONSTRAINT TRIGGER sale_lines_open_ticket_no_delete AFTER INSERT ON public.sale_lines DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_sale_not_on_ticket();

ALTER TABLE public.sale_lines ENABLE ALWAYS TRIGGER sale_lines_open_ticket_no_delete;

CREATE TRIGGER sale_lines_zz_rate AFTER INSERT ON public.sale_lines FOR EACH ROW EXECUTE FUNCTION public.stall_restore_commission_rate();

CREATE TRIGGER sizes_no_truncate BEFORE TRUNCATE ON public.sizes FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.sizes ENABLE ALWAYS TRIGGER sizes_no_truncate;

CREATE TRIGGER staff_no_truncate BEFORE TRUNCATE ON public.staff FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.staff ENABLE ALWAYS TRIGGER staff_no_truncate;

CREATE TRIGGER staff_sign_in_directory AFTER INSERT OR UPDATE OF email, username ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_sign_in_directory();

CREATE TRIGGER staff_sign_in_directory_delete AFTER DELETE ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_sign_in_directory();

CREATE TRIGGER store_uses_apply_no_delete BEFORE INSERT ON public.store_uses FOR EACH ROW EXECUTE FUNCTION public.stall_apply_store_use();

ALTER TABLE public.store_uses ENABLE ALWAYS TRIGGER store_uses_apply_no_delete;

CREATE TRIGGER store_uses_no_delete BEFORE DELETE OR UPDATE ON public.store_uses FOR EACH ROW EXECUTE FUNCTION public.stall_reject_store_use_write();

ALTER TABLE public.store_uses ENABLE ALWAYS TRIGGER store_uses_no_delete;

CREATE TRIGGER store_uses_no_truncate BEFORE TRUNCATE ON public.store_uses FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.store_uses ENABLE ALWAYS TRIGGER store_uses_no_truncate;

CREATE TRIGGER stored_values_append_only BEFORE UPDATE ON public.stored_values FOR EACH ROW EXECUTE FUNCTION public.stall_reject_stored_value_change();

ALTER TABLE public.stored_values ENABLE ALWAYS TRIGGER stored_values_append_only;

CREATE TRIGGER stored_values_no_delete BEFORE DELETE ON public.stored_values FOR EACH ROW EXECUTE FUNCTION public.stall_reject_stored_value_change();

ALTER TABLE public.stored_values ENABLE ALWAYS TRIGGER stored_values_no_delete;

CREATE TRIGGER stored_values_no_truncate BEFORE TRUNCATE ON public.stored_values FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.stored_values ENABLE ALWAYS TRIGGER stored_values_no_truncate;

CREATE TRIGGER ticket_lines_no_delete BEFORE INSERT OR DELETE OR UPDATE ON public.ticket_lines FOR EACH ROW EXECUTE FUNCTION public.stall_assert_ticket_line();

ALTER TABLE public.ticket_lines ENABLE ALWAYS TRIGGER ticket_lines_no_delete;

CREATE TRIGGER ticket_lines_no_truncate BEFORE TRUNCATE ON public.ticket_lines FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.ticket_lines ENABLE ALWAYS TRIGGER ticket_lines_no_truncate;

CREATE TRIGGER tickets_no_delete BEFORE INSERT OR DELETE OR UPDATE ON public.tickets FOR EACH ROW EXECUTE FUNCTION public.stall_assert_ticket();

ALTER TABLE public.tickets ENABLE ALWAYS TRIGGER tickets_no_delete;

CREATE TRIGGER tickets_no_truncate BEFORE TRUNCATE ON public.tickets FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.tickets ENABLE ALWAYS TRIGGER tickets_no_truncate;

CREATE TRIGGER vendor_letter_copies_apply_no_delete BEFORE INSERT ON public.vendor_letter_copies FOR EACH ROW EXECUTE FUNCTION public.stall_apply_vendor_letter_copy();

ALTER TABLE public.vendor_letter_copies ENABLE ALWAYS TRIGGER vendor_letter_copies_apply_no_delete;

CREATE TRIGGER vendor_letter_copies_no_delete BEFORE DELETE OR UPDATE ON public.vendor_letter_copies FOR EACH ROW EXECUTE FUNCTION public.stall_guard_vendor_letter_copy();

ALTER TABLE public.vendor_letter_copies ENABLE ALWAYS TRIGGER vendor_letter_copies_no_delete;

CREATE TRIGGER vendor_letter_copies_no_truncate BEFORE TRUNCATE ON public.vendor_letter_copies FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.vendor_letter_copies ENABLE ALWAYS TRIGGER vendor_letter_copies_no_truncate;

CREATE TRIGGER vendor_letters_no_delete BEFORE DELETE OR UPDATE ON public.vendor_letters FOR EACH ROW EXECUTE FUNCTION public.stall_reject_vendor_letter();

ALTER TABLE public.vendor_letters ENABLE ALWAYS TRIGGER vendor_letters_no_delete;

CREATE TRIGGER vendor_letters_no_truncate BEFORE TRUNCATE ON public.vendor_letters FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.vendor_letters ENABLE ALWAYS TRIGGER vendor_letters_no_truncate;

CREATE TRIGGER vendor_memos_apply_no_delete BEFORE INSERT ON public.vendor_memos FOR EACH ROW EXECUTE FUNCTION public.stall_apply_vendor_memo();

ALTER TABLE public.vendor_memos ENABLE ALWAYS TRIGGER vendor_memos_apply_no_delete;

CREATE TRIGGER vendor_memos_no_delete BEFORE DELETE OR UPDATE ON public.vendor_memos FOR EACH ROW EXECUTE FUNCTION public.stall_reject_vendor_memo_write();

ALTER TABLE public.vendor_memos ENABLE ALWAYS TRIGGER vendor_memos_no_delete;

CREATE TRIGGER vendor_memos_no_truncate BEFORE TRUNCATE ON public.vendor_memos FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.vendor_memos ENABLE ALWAYS TRIGGER vendor_memos_no_truncate;

CREATE TRIGGER vendors_no_truncate BEFORE TRUNCATE ON public.vendors FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.vendors ENABLE ALWAYS TRIGGER vendors_no_truncate;

CREATE TRIGGER vendors_referenced_no_delete BEFORE DELETE ON public.vendors FOR EACH ROW EXECUTE FUNCTION public.stall_reject_referenced_party_delete();

ALTER TABLE public.vendors ENABLE ALWAYS TRIGGER vendors_referenced_no_delete;

CREATE TRIGGER wait_list_no_truncate BEFORE TRUNCATE ON public.wait_list FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.wait_list ENABLE ALWAYS TRIGGER wait_list_no_truncate;

ALTER TABLE ONLY public.accounting_periods
    ADD CONSTRAINT accounting_periods_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.assignment_rent
    ADD CONSTRAINT assignment_rent_assignment_id_fkey FOREIGN KEY (assignment_id) REFERENCES public.booth_assignments(id);

ALTER TABLE ONLY public.assignment_rent_rates
    ADD CONSTRAINT assignment_rent_rates_assignment_fkey FOREIGN KEY (assignment_id) REFERENCES public.booth_assignments(id);

ALTER TABLE ONLY public.book_journal_counters
    ADD CONSTRAINT book_journal_counters_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.book_payout_run_counters
    ADD CONSTRAINT book_payout_run_counters_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.booth_assignments
    ADD CONSTRAINT booth_assignments_booth_id_fkey FOREIGN KEY (booth_id) REFERENCES public.booths(id);

ALTER TABLE ONLY public.booth_assignments
    ADD CONSTRAINT booth_assignments_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.booth_rent_rates
    ADD CONSTRAINT booth_rent_rates_booth_id_fkey FOREIGN KEY (booth_id) REFERENCES public.booths(id);

ALTER TABLE ONLY public.booths
    ADD CONSTRAINT booths_floor_id_fkey FOREIGN KEY (floor_id) REFERENCES public.map_floors(id);

ALTER TABLE ONLY public.chart_roles
    ADD CONSTRAINT chart_roles_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

ALTER TABLE ONLY public.chart_source_rules
    ADD CONSTRAINT chart_source_rules_role_fkey FOREIGN KEY (role) REFERENCES public.chart_roles(role);

ALTER TABLE ONLY public.export_accounts
    ADD CONSTRAINT export_accounts_role_fkey FOREIGN KEY (role) REFERENCES public.chart_roles(role);

ALTER TABLE ONLY public.floor_findings
    ADD CONSTRAINT floor_findings_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.item_buys
    ADD CONSTRAINT item_buys_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.item_dispositions
    ADD CONSTRAINT item_dispositions_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_photos
    ADD CONSTRAINT item_photos_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.item_price_events
    ADD CONSTRAINT item_price_events_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_price_events
    ADD CONSTRAINT item_price_events_step_id_fkey FOREIGN KEY (step_id) REFERENCES public.markdown_steps(id);

ALTER TABLE ONLY public.item_returns
    ADD CONSTRAINT item_returns_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_returns
    ADD CONSTRAINT item_returns_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.item_returns
    ADD CONSTRAINT item_returns_sale_journal_id_fkey FOREIGN KEY (sale_journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_brand_id_fkey FOREIGN KEY (brand_id) REFERENCES public.brands(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_color_id_fkey FOREIGN KEY (color_id) REFERENCES public.colors(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_condition_id_fkey FOREIGN KEY (condition_id) REFERENCES public.conditions(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_size_id_fkey FOREIGN KEY (size_id) REFERENCES public.sizes(id);

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.journal_cash_tendered
    ADD CONSTRAINT journal_cash_tendered_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_account_book_fkey FOREIGN KEY (account_id, book_id) REFERENCES public.accounts(id, book_id);

ALTER TABLE ONLY public.journal_lines
    ADD CONSTRAINT journal_lines_journal_book_fkey FOREIGN KEY (journal_id, book_id) REFERENCES public.journals(id, book_id);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_period_book_fkey FOREIGN KEY (book_id, period_id) REFERENCES public.accounting_periods(book_id, id);

ALTER TABLE ONLY public.journals
    ADD CONSTRAINT journals_reverses_journal_id_fkey FOREIGN KEY (reverses_journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.missed_sales
    ADD CONSTRAINT missed_sales_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.missed_sales
    ADD CONSTRAINT missed_sales_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.missed_sales
    ADD CONSTRAINT missed_sales_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.payout_run_journals
    ADD CONSTRAINT payout_run_journals_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.payout_run_journals
    ADD CONSTRAINT payout_run_journals_run_id_fkey FOREIGN KEY (run_id) REFERENCES public.payout_runs(id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_disbursement_journal_id_fkey FOREIGN KEY (disbursement_journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_run_id_fkey FOREIGN KEY (run_id) REFERENCES public.payout_runs(id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_settlement_journal_id_fkey FOREIGN KEY (settlement_journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.payout_run_lines
    ADD CONSTRAINT payout_run_lines_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.payout_run_sales
    ADD CONSTRAINT payout_run_sales_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.payout_run_sales
    ADD CONSTRAINT payout_run_sales_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.payout_run_sales
    ADD CONSTRAINT payout_run_sales_run_id_fkey FOREIGN KEY (run_id) REFERENCES public.payout_runs(id);

ALTER TABLE ONLY public.payout_run_sales
    ADD CONSTRAINT payout_run_sales_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.payout_runs
    ADD CONSTRAINT payout_runs_book_id_fkey FOREIGN KEY (book_id) REFERENCES public.ledger_books(id);

ALTER TABLE ONLY public.payout_runs
    ADD CONSTRAINT payout_runs_reverses_run_id_fkey FOREIGN KEY (reverses_run_id) REFERENCES public.payout_runs(id);

ALTER TABLE ONLY public.pickups
    ADD CONSTRAINT pickups_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.pickups
    ADD CONSTRAINT pickups_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.register_checks
    ADD CONSTRAINT register_checks_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.register_session_posts
    ADD CONSTRAINT register_session_posts_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.register_session_posts
    ADD CONSTRAINT register_session_posts_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.register_sessions(id);

ALTER TABLE ONLY public.register_sessions
    ADD CONSTRAINT register_sessions_register_id_fkey FOREIGN KEY (register_id) REFERENCES public.registers(id);

ALTER TABLE ONLY public.sale_lines
    ADD CONSTRAINT sale_lines_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.sale_lines
    ADD CONSTRAINT sale_lines_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.sale_lines
    ADD CONSTRAINT sale_lines_offer_id_fkey FOREIGN KEY (offer_id) REFERENCES public.offers(id);

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.store_uses
    ADD CONSTRAINT store_uses_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.store_uses
    ADD CONSTRAINT store_uses_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.store_uses
    ADD CONSTRAINT store_uses_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.ticket_lines
    ADD CONSTRAINT ticket_lines_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.ticket_lines
    ADD CONSTRAINT ticket_lines_offer_id_fkey FOREIGN KEY (offer_id) REFERENCES public.offers(id);

ALTER TABLE ONLY public.ticket_lines
    ADD CONSTRAINT ticket_lines_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.tickets(id);

ALTER TABLE ONLY public.ticket_tenders
    ADD CONSTRAINT ticket_tenders_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.tickets(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_buyer_id_fkey FOREIGN KEY (buyer_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id);

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_posted_journal_id_fkey FOREIGN KEY (posted_journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.register_sessions(id);

ALTER TABLE ONLY public.vendor_letter_copies
    ADD CONSTRAINT vendor_letter_copies_letter_id_fkey FOREIGN KEY (letter_id) REFERENCES public.vendor_letters(id);

ALTER TABLE ONLY public.vendor_letter_copies
    ADD CONSTRAINT vendor_letter_copies_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.vendor_memos
    ADD CONSTRAINT vendor_memos_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.vendor_memos
    ADD CONSTRAINT vendor_memos_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

GRANT USAGE ON SCHEMA public TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_close_quiet_period(closed_period uuid) FROM PUBLIC;

GRANT ALL ON FUNCTION public.stall_close_quiet_period(closed_period uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_csv_field(value text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.stall_csv_field(value text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_export_journal_csv(system text, from_date date, to_date date, tax_rate text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.stall_export_journal_csv(system text, from_date date, to_date date, tax_rate text) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_pack_runs() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_pack_runs() TO stall_backup;

GRANT ALL ON FUNCTION public.stall_rent_charge_suffix(period_start date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_rent_charge_suffix(period_start date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_rent_period_end(period_start date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_rent_period_end(period_start date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_rent_period_start(on_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_rent_period_start(on_date date) TO stall_backup;

GRANT SELECT,INSERT,UPDATE ON TABLE public.assignment_rent TO stall_poster;

GRANT SELECT,INSERT,UPDATE ON TABLE public.booth_assignments TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.booths TO stall_poster;

GRANT SELECT ON TABLE public.chart_roles TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.items TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.journal_lines TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.journals TO stall_poster;

GRANT SELECT,UPDATE ON TABLE public.mall TO stall_poster;

GRANT SELECT,INSERT,UPDATE ON TABLE public.vendors TO stall_poster;

GRANT SELECT ON TABLE public.payout_missing_rent TO stall_poster;

GRANT SELECT ON TABLE public.payout_missing_rent TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.payout_run_journals TO stall_poster;

GRANT SELECT ON TABLE public.payout_run_journals TO stall_backup;

GRANT SELECT,INSERT ON TABLE public.sale_lines TO stall_poster;

GRANT SELECT ON TABLE public.sale_lines TO stall_backup;

GRANT SELECT ON TABLE public.payout_pack_sales TO stall_poster;

GRANT SELECT ON TABLE public.payout_pack_sales TO stall_backup;

GRANT SELECT ON TABLE public.payout_pack TO stall_poster;

GRANT SELECT ON TABLE public.payout_pack TO stall_backup;

GRANT ALL ON FUNCTION public.stall_payout_pack(target_run uuid, window_from date, window_to date, window_rent date, window_posting date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_payout_pack(target_run uuid, window_from date, window_to date, window_rent date, window_posting date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_rent_cycle_day() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_rent_cycle_day() TO stall_backup;

GRANT SELECT ON TABLE public.accounts TO stall_poster;

GRANT SELECT ON TABLE public.account_balances TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.accounting_periods TO stall_poster;

GRANT SELECT ON TABLE public.book_journal_counters TO stall_poster;

GRANT SELECT,UPDATE ON TABLE public.book_payout_run_counters TO stall_poster;

GRANT SELECT ON TABLE public.book_payout_run_counters TO stall_backup;

GRANT SELECT,INSERT,UPDATE ON TABLE public.booth_rent_rates TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.brands TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.categories TO stall_poster;

GRANT SELECT ON TABLE public.chart_source_rules TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.colors TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.conditions TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.customers TO stall_poster;

GRANT SELECT ON TABLE public.customers TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.departments TO stall_poster;

GRANT SELECT ON TABLE public.export_accounts TO stall_poster;

GRANT SELECT ON TABLE public.export_lines TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.item_buys TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.item_dispositions TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.item_photos TO stall_poster;

GRANT SELECT ON TABLE public.item_photos TO stall_backup;

GRANT SELECT,INSERT ON TABLE public.item_price_events TO stall_poster;

GRANT SELECT,INSERT ON TABLE public.item_returns TO stall_poster;

GRANT SELECT ON TABLE public.item_returns TO stall_backup;

GRANT SELECT,INSERT ON TABLE public.journal_cash_tendered TO stall_poster;

GRANT SELECT ON TABLE public.journal_cash_tendered TO stall_backup;

GRANT SELECT ON TABLE public.ledger_books TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.map_floors TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.markdown_steps TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.offers TO stall_poster;

GRANT SELECT ON TABLE public.offers TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.payout_run_lines TO stall_poster;

GRANT SELECT ON TABLE public.payout_run_lines TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.payout_run_sales TO stall_poster;

GRANT SELECT ON TABLE public.payout_run_sales TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.payout_runs TO stall_poster;

GRANT SELECT ON TABLE public.payout_runs TO stall_backup;

GRANT SELECT,INSERT ON TABLE public.register_checks TO stall_poster;

GRANT SELECT ON TABLE public.register_checks TO stall_backup;

GRANT SELECT,INSERT ON TABLE public.register_session_posts TO stall_poster;

GRANT SELECT ON TABLE public.register_session_posts TO stall_backup;

GRANT SELECT,INSERT,UPDATE ON TABLE public.register_sessions TO stall_poster;

GRANT SELECT ON TABLE public.register_sessions TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.registers TO stall_poster;

GRANT SELECT ON TABLE public.registers TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.sizes TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.staff TO stall_poster;

GRANT SELECT ON TABLE public.staff TO stall_app;

GRANT SELECT ON TABLE public.staff TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.stored_values TO stall_poster;

GRANT SELECT ON TABLE public.stored_values TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.ticket_lines TO stall_poster;

GRANT SELECT ON TABLE public.ticket_lines TO stall_backup;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.ticket_tenders TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.tickets TO stall_poster;

GRANT SELECT ON TABLE public.tickets TO stall_backup;

GRANT SELECT ON TABLE public.vendor_statement TO stall_poster;

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.wait_list TO stall_poster;

GRANT SELECT ON TABLE public.wait_list TO stall_backup;

GRANT SELECT, INSERT ON TABLE public.audit_events TO stall_poster;

GRANT SELECT ON TABLE public.missed_sales TO stall_poster;

GRANT SELECT, INSERT ON TABLE public.vendor_memos TO stall_poster;

GRANT SELECT, INSERT ON TABLE public.store_uses TO stall_poster;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.saved_reports TO stall_poster;

GRANT SELECT, INSERT, DELETE ON TABLE public.mall_sales TO stall_poster;

GRANT SELECT, INSERT ON TABLE public.floor_findings TO stall_poster;

GRANT SELECT, INSERT ON TABLE public.pickups TO stall_poster;

GRANT ALL ON FUNCTION public.stall_export_tie_delta(system text, from_date date, to_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_export_tie_delta(system text, from_date date, to_date date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_refuse_export_tie(from_date date, to_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_refuse_export_tie(from_date date, to_date date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_export_file_hash(system text, from_date date, to_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_export_file_hash(system text, from_date date, to_date date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_guard_period_export() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_guard_period_export() TO stall_backup;

GRANT SELECT, INSERT ON TABLE public.vendor_letters TO stall_poster;

GRANT SELECT, INSERT ON TABLE public.vendor_letter_copies TO stall_poster;

GRANT UPDATE (sent_at) ON TABLE public.vendor_letter_copies TO stall_poster;

GRANT ALL ON TABLE public.commission_rules TO stall_poster;

GRANT ALL ON TABLE public.commission_rules TO stall_backup;

GRANT ALL ON FUNCTION public.stall_guard_commission_rule() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_guard_commission_rule() TO stall_backup;

GRANT ALL ON FUNCTION public.stall_commission_for(item uuid, unit_price bigint, on_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_commission_for(item uuid, unit_price bigint, on_date date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_apply_commission_rate() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_apply_commission_rate() TO stall_backup;

GRANT ALL ON FUNCTION public.stall_restore_commission_rate() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_restore_commission_rate() TO stall_backup;

GRANT ALL ON TABLE public.item_floors TO stall_poster;

GRANT ALL ON TABLE public.item_floors TO stall_backup;

GRANT ALL ON TABLE public.markdown_proposals TO stall_poster;

GRANT ALL ON TABLE public.markdown_proposals TO stall_backup;

GRANT ALL ON FUNCTION public.stall_propose_markdowns(on_date date) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_propose_markdowns(on_date date) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_confirm_markdown(proposal uuid, actor text, override_floor boolean) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_confirm_markdown(proposal uuid, actor text, override_floor boolean) TO stall_backup;

GRANT USAGE ON SCHEMA public TO stall_vendor;

GRANT SELECT ON public.stall_vendor_items TO stall_vendor;

GRANT SELECT ON public.stall_vendor_sales TO stall_vendor;

GRANT SELECT ON public.stall_vendor_payable TO stall_vendor;

GRANT SELECT ON public.stall_vendor_expiring TO stall_vendor;

GRANT SELECT ON public.stall_vendor_agreement TO stall_vendor;

GRANT ALL ON TABLE public.vendor_entry_tokens TO stall_poster;

GRANT ALL ON TABLE public.vendor_entry_tokens TO stall_backup;

GRANT ALL ON TABLE public.vendor_entry_requests TO stall_poster;

GRANT ALL ON TABLE public.vendor_entry_requests TO stall_backup;

GRANT ALL ON FUNCTION public.stall_vendor_open(entry_hash text) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_vendor_open(entry_hash text) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_vendor_prefer(mode text) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_vendor_prefer(mode text) TO stall_backup;

GRANT SELECT ON public.stall_vendor_items TO stall_poster;

GRANT SELECT ON public.stall_vendor_sales TO stall_poster;

GRANT SELECT ON public.stall_vendor_payable TO stall_poster;

GRANT SELECT ON public.stall_vendor_expiring TO stall_poster;

GRANT SELECT ON public.stall_vendor_agreement TO stall_poster;

GRANT ALL ON TABLE public.register_snaps TO stall_poster;

GRANT ALL ON TABLE public.register_snaps TO stall_backup;

GRANT ALL ON FUNCTION public.stall_sync_snap(snap_key text) TO stall_poster;

GRANT ALL ON FUNCTION public.stall_sync_snap(snap_key text) TO stall_backup;

GRANT ALL ON FUNCTION public.stall_apply_snap_price() TO stall_poster;

GRANT ALL ON FUNCTION public.stall_apply_snap_price() TO stall_backup;

GRANT SELECT, INSERT ON TABLE public.job_mail_sent TO stall_poster;

GRANT SELECT ON TABLE public.job_mail_sent TO stall_backup;

REVOKE ALL ON TABLE public.override_sign_in_failures FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_override_attempts(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_override_record(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_override_clear(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_override_attempts(text) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_override_record(text) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_override_clear(text) TO stall_poster;

GRANT SELECT ON TABLE public.override_sign_in_failures TO stall_backup;

REVOKE ALL ON TABLE public.register_snaps FROM PUBLIC;

REVOKE ALL ON TABLE public.register_snaps FROM stall_poster;

REVOKE ALL ON TABLE public.register_snaps FROM stall_backup;

GRANT SELECT, INSERT ON TABLE public.register_snaps TO stall_poster;

GRANT SELECT ON TABLE public.register_snaps TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_sync_snap(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_sync_snap(text) FROM stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_sync_snap(text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_apply_snap_price() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_apply_snap_price() TO stall_poster;

REVOKE ALL ON TABLE public.vendor_entry_requests FROM PUBLIC;

REVOKE ALL ON TABLE public.vendor_entry_requests FROM stall_poster;

REVOKE ALL ON TABLE public.vendor_entry_requests FROM stall_backup;

GRANT SELECT, INSERT ON TABLE public.vendor_entry_requests TO stall_poster;

GRANT SELECT ON TABLE public.vendor_entry_requests TO stall_backup;

REVOKE ALL ON TABLE public.vendor_entry_tokens FROM PUBLIC;

REVOKE ALL ON TABLE public.vendor_entry_tokens FROM stall_poster;

REVOKE ALL ON TABLE public.vendor_entry_tokens FROM stall_backup;

GRANT SELECT, INSERT ON TABLE public.vendor_entry_tokens TO stall_poster;

GRANT SELECT ON TABLE public.vendor_entry_tokens TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_vendor_open(text) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_vendor_prefer(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open(text) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_vendor_prefer(text) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_vendor_prefer(text) TO stall_vendor;

REVOKE ALL ON TABLE public.markdown_proposals FROM stall_backup;

GRANT SELECT ON TABLE public.markdown_proposals TO stall_backup;

REVOKE ALL ON TABLE public.item_floors FROM stall_backup;

GRANT SELECT ON TABLE public.item_floors TO stall_backup;

REVOKE ALL ON TABLE public.commission_rules FROM stall_backup;

GRANT SELECT ON TABLE public.commission_rules TO stall_backup;

REVOKE SELECT ON public.stall_vendor_items FROM stall_poster;

REVOKE SELECT ON public.stall_vendor_sales FROM stall_poster;

REVOKE SELECT ON public.stall_vendor_payable FROM stall_poster;

REVOKE SELECT ON public.stall_vendor_expiring FROM stall_poster;

REVOKE SELECT ON public.stall_vendor_agreement FROM stall_poster;

REVOKE ALL ON FUNCTION public.stall_cash_round_delta(bigint, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_cash_round_delta(bigint, integer) TO stall_poster;

REVOKE ALL ON TABLE public.assignment_rent_rates FROM PUBLIC;

GRANT SELECT, INSERT ON TABLE public.assignment_rent_rates TO stall_poster;

GRANT SELECT ON TABLE public.assignment_rent_rates TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_pack_vendor_id() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_pack_vendor_id() TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_pack_vendor_id() TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_pack_run_id() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_payout_run_quote(uuid, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_pack_run_id() TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_pack_run_id() TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_backup;



-- >>> folded from 064_staff_manager_role.sql
-- Floor-lead staff role: manager (alongside cashier, books, vendor).

ALTER TABLE staff DROP CONSTRAINT IF EXISTS staff_role_chk;
ALTER TABLE staff
    ADD CONSTRAINT staff_role_chk CHECK (role = ANY (ARRAY[
        'cashier'::text,
        'vendor'::text,
        'books'::text,
        'manager'::text
    ]));

ALTER TABLE staff DROP CONSTRAINT IF EXISTS staff_vendor_chk;
ALTER TABLE staff
    ADD CONSTRAINT staff_vendor_chk CHECK (
        ((role = 'vendor'::text) AND (vendor_id IS NOT NULL))
        OR ((role = ANY (ARRAY['cashier'::text, 'books'::text, 'manager'::text])) AND (vendor_id IS NULL))
    );

ALTER TABLE audit_events DROP CONSTRAINT IF EXISTS audit_events_role_chk;
ALTER TABLE audit_events
    ADD CONSTRAINT audit_events_role_chk CHECK (role = ANY (ARRAY[
        'owner'::text,
        'cashier'::text,
        'vendor'::text,
        'books'::text,
        'manager'::text
    ]));


-- >>> folded from 067_staff_can_sign_in.sql
-- People lifecycle: suspend staff without deleting the row.

ALTER TABLE staff
    ADD COLUMN can_sign_in boolean NOT NULL DEFAULT true;


-- >>> folded from 069_snap_authorize.sql
-- Offline snaps: server-mint price/tax from the open ticket; poster cannot INSERT free-form money.

ALTER TABLE public.register_snaps
    ADD COLUMN ticket_id uuid,
    ADD COLUMN line_no integer,
    ADD COLUMN tax_waiver_reason text;

ALTER TABLE public.register_snaps
    ADD CONSTRAINT register_snaps_waiver_chk CHECK (
        (tax_waiver_reason IS NULL)
        OR (tax_waiver_reason = ANY (ARRAY[
            'resale'::text,
            'charity'::text,
            'government or school'::text,
            'other'::text
        ]))
    );

ALTER TABLE public.register_snaps
    ADD CONSTRAINT register_snaps_line_chk CHECK (
        (line_no IS NULL) OR (line_no > 0)
    );

CREATE OR REPLACE FUNCTION public.stall_mint_register_snaps(
    p_session_id uuid,
    p_ticket_id uuid
) RETURNS SETOF text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    business date;
    mall_tax integer;
    waiver text;
    ticket_line RECORD;
    snap_key text;
    line_tax bigint;
    vendor_exempt boolean;
    line_count integer;
    waiting_count integer;
    mismatch boolean;
BEGIN
    IF p_session_id IS NULL OR p_ticket_id IS NULL THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = p_session_id
          AND session.closed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    SELECT ticket.tax_waiver_reason
    INTO waiver
    FROM public.tickets AS ticket
    WHERE ticket.id = p_ticket_id
      AND ticket.session_id = p_session_id
      AND ticket.status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*)::integer INTO line_count
    FROM public.ticket_lines AS tl
    WHERE tl.ticket_id = p_ticket_id;

    IF line_count < 1 THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT mall.tax_bps,
           (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO mall_tax, business
    FROM public.mall AS mall;

    SELECT count(*)::integer INTO waiting_count
    FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    mismatch := waiting_count IS DISTINCT FROM line_count
        OR EXISTS (
            SELECT 1
            FROM public.ticket_lines AS tl
            JOIN public.items AS item ON item.id = tl.item_id
            LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
            WHERE tl.ticket_id = p_ticket_id
              AND NOT EXISTS (
                  SELECT 1
                  FROM public.register_snaps AS snap
                  WHERE snap.ticket_id = p_ticket_id
                    AND snap.status = 'waiting'
                    AND snap.line_no = tl.line_no
                    AND snap.item_id = tl.item_id
                    AND snap.price_minor = tl.price_minor
                    AND snap.quantity = tl.quantity
                    AND snap.tax_waiver_reason IS NOT DISTINCT FROM waiver
                    AND snap.tax_minor = CASE
                        WHEN waiver IS NOT NULL OR COALESCE(vendor.tax_exempt, false) THEN 0
                        ELSE public.stall_tax_minor(tl.price_minor * tl.quantity, mall_tax)
                    END
              )
        );

    IF NOT mismatch THEN
        RETURN QUERY
        SELECT snap.posting_key
        FROM public.register_snaps AS snap
        WHERE snap.ticket_id = p_ticket_id
          AND snap.status = 'waiting'
        ORDER BY snap.line_no;
        RETURN;
    END IF;

    DELETE FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    FOR ticket_line IN
        SELECT tl.line_no,
               tl.item_id,
               tl.price_minor,
               tl.quantity,
               COALESCE(vendor.tax_exempt, false) AS tax_exempt
        FROM public.ticket_lines AS tl
        JOIN public.items AS item ON item.id = tl.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        WHERE tl.ticket_id = p_ticket_id
        ORDER BY tl.line_no
    LOOP
        vendor_exempt := ticket_line.tax_exempt;
        IF waiver IS NOT NULL OR vendor_exempt THEN
            line_tax := 0;
        ELSE
            line_tax := public.stall_tax_minor(ticket_line.price_minor * ticket_line.quantity, mall_tax);
        END IF;

        snap_key := uuidv7()::text;
        INSERT INTO public.register_snaps (
            posting_key,
            session_id,
            business_date,
            item_id,
            price_minor,
            tax_minor,
            commission_minor,
            commission_bps,
            tax_bps,
            quantity,
            ticket_id,
            line_no,
            tax_waiver_reason
        ) VALUES (
            snap_key,
            p_session_id,
            business,
            ticket_line.item_id,
            ticket_line.price_minor,
            line_tax,
            0,
            0,
            0,
            ticket_line.quantity,
            p_ticket_id,
            ticket_line.line_no,
            waiver
        );
        RETURN NEXT snap_key;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_sync_snap(snap_key text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    snap public.register_snaps%ROWTYPE;
    on_hand integer;
    vendor uuid;
    vendor_exempt boolean;
    cash_id uuid;
    commission_id uuid;
    payable_id uuid;
    tax_id uuid;
    posted_id uuid;
    payable bigint;
    posted_no bigint;
    book uuid;
    period uuid;
    commission_bps integer;
    commission_minor bigint;
    tax_expected bigint;
    mall_tax integer;
BEGIN
    SELECT * INTO snap
    FROM public.register_snaps AS row
    WHERE row.posting_key = snap_key
    FOR UPDATE;

    IF snap.id IS NULL THEN
        RAISE EXCEPTION 'that snap is not on this register'
            USING ERRCODE = '23514';
    END IF;

    IF snap.status = 'posted' AND snap.journal_no IS NOT NULL THEN
        RETURN snap.journal_no;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = snap.session_id
          AND session.closed_at IS NULL
    ) THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a register session is required'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.journals AS journal WHERE journal.posting_key = snap.posting_key
    ) THEN
        SELECT journal.id, journal.journal_no
        INTO posted_id, posted_no
        FROM public.journals AS journal
        WHERE journal.posting_key = snap.posting_key;
        UPDATE public.register_snaps
        SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
        WHERE id = snap.id;
        RETURN posted_no;
    END IF;

    SELECT role.account_id INTO cash_id FROM public.chart_roles AS role WHERE role.role = 'cash';
    SELECT role.account_id INTO commission_id FROM public.chart_roles AS role WHERE role.role = 'commission_revenue';
    SELECT role.account_id INTO payable_id FROM public.chart_roles AS role WHERE role.role = 'vendor_payable';
    SELECT role.account_id INTO tax_id FROM public.chart_roles AS role WHERE role.role = 'sales_tax_payable';
    SELECT id INTO book FROM public.ledger_books WHERE is_default;
    SELECT open_period.id INTO period
    FROM public.accounting_periods AS open_period
    WHERE open_period.book_id = book
      AND open_period.starts_on <= snap.business_date
      AND open_period.ends_on >= snap.business_date
      AND open_period.status = 'open';

    IF period IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a closed period refuses a new journal'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    SELECT item.quantity, item.vendor_id, COALESCE(vendor.tax_exempt, false)
    INTO on_hand, vendor, vendor_exempt
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE item.id = snap.item_id
      AND item.placement = 'consigned'
    FOR UPDATE OF item;

    IF vendor IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a sale line needs an item'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF on_hand < snap.quantity THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'there are not enough on hand'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    commission_bps := public.stall_commission_for(snap.item_id, snap.price_minor, snap.business_date);
    commission_minor := public.stall_half_up(snap.price_minor * snap.quantity, commission_bps);
    SELECT mall.tax_bps INTO mall_tax FROM public.mall AS mall;
    IF snap.tax_waiver_reason IS NOT NULL OR vendor_exempt THEN
        tax_expected := 0;
    ELSE
        tax_expected := public.stall_tax_minor(snap.price_minor * snap.quantity, mall_tax);
    END IF;

    IF snap.tax_minor IS DISTINCT FROM tax_expected THEN
        UPDATE public.register_snaps
        SET status = 'refused',
            refusal = 'a sale tax does not match the mall rate',
            tax_expected_minor = tax_expected,
            tax_variance_minor = snap.tax_minor - tax_expected
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    UPDATE public.register_snaps
    SET tax_expected_minor = tax_expected,
        tax_variance_minor = 0
    WHERE id = snap.id;

    payable := snap.price_minor * snap.quantity - commission_minor;
    posted_id := uuidv7();

    BEGIN
        INSERT INTO public.journals (
            id, book_id, posting_key, posting_date, occurred_at, period_id,
            currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
        ) VALUES (
            posted_id, book, snap.posting_key, snap.business_date, clock_timestamp(), period,
            'USD', 'sale', snap.posting_key, 'Snapped sale',
            snap.price_minor * snap.quantity + snap.tax_minor,
            snap.price_minor * snap.quantity + snap.tax_minor
        );
        INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
        VALUES (posted_id, book, 1, cash_id, snap.price_minor * snap.quantity + snap.tax_minor, 0);
        IF commission_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, 2, commission_id, 0, commission_minor);
        END IF;
        INSERT INTO public.journal_lines (
            journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
        ) VALUES (
            posted_id, book, 3, payable_id, 0, payable, 'vendor', vendor::text
        );
        IF snap.tax_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, 4, tax_id, 0, snap.tax_minor);
        END IF;
        INSERT INTO public.sale_lines (journal_id, line_no, item_id, price_minor, quantity, commission_minor, tax_minor)
        VALUES (posted_id, 1, snap.item_id, snap.price_minor, snap.quantity, commission_minor, snap.tax_minor);
        INSERT INTO public.register_session_posts (session_id, journal_id)
        VALUES (snap.session_id, posted_id);
        IF snap.ticket_id IS NOT NULL THEN
            DELETE FROM public.ticket_lines AS tl
            WHERE tl.ticket_id = snap.ticket_id
              AND tl.item_id = snap.item_id
              AND (snap.line_no IS NULL OR tl.line_no = snap.line_no);
            DELETE FROM public.tickets AS ticket
            WHERE ticket.id = snap.ticket_id
              AND ticket.status = 'open'
              AND NOT EXISTS (
                  SELECT 1 FROM public.ticket_lines AS left_line WHERE left_line.ticket_id = ticket.id
              );
        END IF;
        SET CONSTRAINTS ALL IMMEDIATE;
        SELECT journal.journal_no INTO posted_no FROM public.journals AS journal WHERE journal.id = posted_id;
    EXCEPTION WHEN OTHERS THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = SQLERRM
        WHERE id = snap.id;
        RETURN NULL;
    END;

    SET CONSTRAINTS ALL DEFERRED;

    UPDATE public.register_snaps
    SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
    WHERE id = snap.id;

    RETURN posted_no;
END;
$$;

REVOKE ALL ON TABLE public.register_snaps FROM PUBLIC;
REVOKE ALL ON TABLE public.register_snaps FROM stall_poster;
REVOKE ALL ON TABLE public.register_snaps FROM stall_backup;
GRANT SELECT ON TABLE public.register_snaps TO stall_poster;
GRANT SELECT ON TABLE public.register_snaps TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_mint_register_snaps(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_mint_register_snaps(uuid, uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_sync_snap(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_sync_snap(text) FROM stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_sync_snap(text) TO stall_poster;


-- >>> folded from 072_snap_discounts.sql
-- Offline snaps: mint/sync ticket discounts; snap_priced sales must match snap tax/discounts.

ALTER TABLE public.register_snaps
    ADD COLUMN discount_minor bigint DEFAULT 0 NOT NULL,
    ADD COLUMN store_discount_minor bigint DEFAULT 0 NOT NULL;

ALTER TABLE public.register_snaps
    ADD CONSTRAINT register_snaps_discount_chk CHECK (
        (discount_minor >= 0)
        AND (store_discount_minor >= 0)
        AND (discount_minor + store_discount_minor <= price_minor * quantity)
    );

CREATE OR REPLACE FUNCTION public.stall_apply_snap_price() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    snap_price bigint;
    snap_tax bigint;
    snap_discount bigint;
    snap_store bigint;
    posting text;
BEGIN
    SELECT journal.posting_key INTO posting
    FROM public.journals AS journal
    WHERE journal.id = NEW.journal_id;
    SELECT snap.price_minor, snap.tax_minor, snap.discount_minor, snap.store_discount_minor
    INTO snap_price, snap_tax, snap_discount, snap_store
    FROM public.register_snaps AS snap
    WHERE snap.posting_key = posting
      AND snap.item_id = NEW.item_id;
    IF snap_price IS NULL THEN
        RETURN NEW;
    END IF;
    IF NEW.price_minor IS DISTINCT FROM snap_price THEN
        RAISE EXCEPTION 'a snapped sale keeps its price'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.tax_minor IS DISTINCT FROM snap_tax THEN
        RAISE EXCEPTION 'a sale tax does not match the mall rate'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.discount_minor IS DISTINCT FROM COALESCE(snap_discount, 0)
        OR NEW.store_discount_minor IS DISTINCT FROM COALESCE(snap_store, 0) THEN
        RAISE EXCEPTION 'a sale discount does not match the ticket'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.snap_priced', '1', true);

    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_mint_register_snaps(
    p_session_id uuid,
    p_ticket_id uuid
) RETURNS SETOF text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    business date;
    mall_tax integer;
    waiver text;
    ticket_line RECORD;
    snap_key text;
    line_tax bigint;
    line_discount bigint;
    line_store bigint;
    vendor_exempt boolean;
    line_count integer;
    waiting_count integer;
    mismatch boolean;
    ticket_kind text;
    ticket_value bigint;
BEGIN
    IF p_session_id IS NULL OR p_ticket_id IS NULL THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = p_session_id
          AND session.closed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    SELECT ticket.tax_waiver_reason, ticket.discount_kind, ticket.discount_value
    INTO waiver, ticket_kind, ticket_value
    FROM public.tickets AS ticket
    WHERE ticket.id = p_ticket_id
      AND ticket.session_id = p_session_id
      AND ticket.status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*)::integer INTO line_count
    FROM public.ticket_lines AS tl
    WHERE tl.ticket_id = p_ticket_id;

    IF line_count < 1 THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT mall.tax_bps,
           (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO mall_tax, business
    FROM public.mall AS mall;

    SELECT count(*)::integer INTO waiting_count
    FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    mismatch := waiting_count IS DISTINCT FROM line_count
        OR EXISTS (
            SELECT 1
            FROM public.ticket_lines AS tl
            JOIN public.items AS item ON item.id = tl.item_id
            LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
            WHERE tl.ticket_id = p_ticket_id
              AND NOT EXISTS (
                  SELECT 1
                  FROM public.register_snaps AS snap
                  WHERE snap.ticket_id = p_ticket_id
                    AND snap.status = 'waiting'
                    AND snap.line_no = tl.line_no
                    AND snap.item_id = tl.item_id
                    AND snap.price_minor = tl.price_minor
                    AND snap.quantity = tl.quantity
                    AND snap.tax_waiver_reason IS NOT DISTINCT FROM waiver
                    AND snap.discount_minor = public.stall_line_discount(
                            p_ticket_id, tl.item_id, ticket_kind, ticket_value
                        ) + tl.line_discount_minor + tl.offer_discount_minor
                    AND snap.store_discount_minor = tl.store_discount_minor
                    AND snap.tax_minor = CASE
                        WHEN waiver IS NOT NULL OR COALESCE(vendor.tax_exempt, false) THEN 0
                        ELSE public.stall_tax_minor(
                            tl.price_minor * tl.quantity
                                - (
                                    public.stall_line_discount(
                                        p_ticket_id, tl.item_id, ticket_kind, ticket_value
                                    ) + tl.line_discount_minor + tl.offer_discount_minor
                                    + tl.store_discount_minor
                                ),
                            mall_tax
                        )
                    END
              )
        );

    IF NOT mismatch THEN
        RETURN QUERY
        SELECT snap.posting_key
        FROM public.register_snaps AS snap
        WHERE snap.ticket_id = p_ticket_id
          AND snap.status = 'waiting'
        ORDER BY snap.line_no;
        RETURN;
    END IF;

    DELETE FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    FOR ticket_line IN
        SELECT tl.line_no,
               tl.item_id,
               tl.price_minor,
               tl.quantity,
               tl.line_discount_minor,
               tl.offer_discount_minor,
               tl.store_discount_minor,
               COALESCE(vendor.tax_exempt, false) AS tax_exempt
        FROM public.ticket_lines AS tl
        JOIN public.items AS item ON item.id = tl.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        WHERE tl.ticket_id = p_ticket_id
        ORDER BY tl.line_no
    LOOP
        vendor_exempt := ticket_line.tax_exempt;
        line_discount := public.stall_line_discount(
            p_ticket_id, ticket_line.item_id, ticket_kind, ticket_value
        ) + ticket_line.line_discount_minor + ticket_line.offer_discount_minor;
        line_store := ticket_line.store_discount_minor;
        IF line_discount + line_store > ticket_line.price_minor * ticket_line.quantity THEN
            RAISE EXCEPTION 'a sale discount does not match the ticket'
                USING ERRCODE = '23514';
        END IF;
        IF waiver IS NOT NULL OR vendor_exempt THEN
            line_tax := 0;
        ELSE
            line_tax := public.stall_tax_minor(
                ticket_line.price_minor * ticket_line.quantity - line_discount - line_store,
                mall_tax
            );
        END IF;

        snap_key := uuidv7()::text;
        INSERT INTO public.register_snaps (
            posting_key,
            session_id,
            business_date,
            item_id,
            price_minor,
            tax_minor,
            commission_minor,
            commission_bps,
            tax_bps,
            quantity,
            ticket_id,
            line_no,
            tax_waiver_reason,
            discount_minor,
            store_discount_minor
        ) VALUES (
            snap_key,
            p_session_id,
            business,
            ticket_line.item_id,
            ticket_line.price_minor,
            line_tax,
            0,
            0,
            0,
            ticket_line.quantity,
            p_ticket_id,
            ticket_line.line_no,
            waiver,
            line_discount,
            line_store
        );
        RETURN NEXT snap_key;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_sync_snap(snap_key text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    snap public.register_snaps%ROWTYPE;
    on_hand integer;
    vendor uuid;
    vendor_exempt boolean;
    cash_id uuid;
    commission_id uuid;
    payable_id uuid;
    tax_id uuid;
    promo_id uuid;
    posted_id uuid;
    payable bigint;
    posted_no bigint;
    book uuid;
    period uuid;
    commission_bps integer;
    commission_minor bigint;
    tax_expected bigint;
    mall_tax integer;
    net bigint;
    line_no integer := 1;
BEGIN
    SELECT * INTO snap
    FROM public.register_snaps AS row
    WHERE row.posting_key = snap_key
    FOR UPDATE;

    IF snap.id IS NULL THEN
        RAISE EXCEPTION 'that snap is not on this register'
            USING ERRCODE = '23514';
    END IF;

    IF snap.status = 'posted' AND snap.journal_no IS NOT NULL THEN
        RETURN snap.journal_no;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = snap.session_id
          AND session.closed_at IS NULL
    ) THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a register session is required'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.journals AS journal WHERE journal.posting_key = snap.posting_key
    ) THEN
        SELECT journal.id, journal.journal_no
        INTO posted_id, posted_no
        FROM public.journals AS journal
        WHERE journal.posting_key = snap.posting_key;
        UPDATE public.register_snaps
        SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
        WHERE id = snap.id;
        RETURN posted_no;
    END IF;

    SELECT role.account_id INTO cash_id FROM public.chart_roles AS role WHERE role.role = 'cash';
    SELECT role.account_id INTO commission_id FROM public.chart_roles AS role WHERE role.role = 'commission_revenue';
    SELECT role.account_id INTO payable_id FROM public.chart_roles AS role WHERE role.role = 'vendor_payable';
    SELECT role.account_id INTO tax_id FROM public.chart_roles AS role WHERE role.role = 'sales_tax_payable';
    SELECT role.account_id INTO promo_id FROM public.chart_roles AS role WHERE role.role = 'promotion_expense';
    SELECT id INTO book FROM public.ledger_books WHERE is_default;
    SELECT open_period.id INTO period
    FROM public.accounting_periods AS open_period
    WHERE open_period.book_id = book
      AND open_period.starts_on <= snap.business_date
      AND open_period.ends_on >= snap.business_date
      AND open_period.status = 'open';

    IF period IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a closed period refuses a new journal'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    SELECT item.quantity, item.vendor_id, COALESCE(vendor.tax_exempt, false)
    INTO on_hand, vendor, vendor_exempt
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE item.id = snap.item_id
      AND item.placement = 'consigned'
    FOR UPDATE OF item;

    IF vendor IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a sale line needs an item'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF on_hand < snap.quantity THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'there are not enough on hand'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    net := snap.price_minor * snap.quantity - snap.discount_minor - snap.store_discount_minor;
    commission_bps := public.stall_commission_for(snap.item_id, snap.price_minor, snap.business_date);
    commission_minor := public.stall_half_up(
        snap.price_minor * snap.quantity - snap.discount_minor,
        commission_bps
    );
    SELECT mall.tax_bps INTO mall_tax FROM public.mall AS mall;
    IF snap.tax_waiver_reason IS NOT NULL OR vendor_exempt THEN
        tax_expected := 0;
    ELSE
        tax_expected := public.stall_tax_minor(net, mall_tax);
    END IF;

    IF snap.tax_minor IS DISTINCT FROM tax_expected THEN
        UPDATE public.register_snaps
        SET status = 'refused',
            refusal = 'a sale tax does not match the mall rate',
            tax_expected_minor = tax_expected,
            tax_variance_minor = snap.tax_minor - tax_expected
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    UPDATE public.register_snaps
    SET tax_expected_minor = tax_expected,
        tax_variance_minor = 0
    WHERE id = snap.id;

    payable := snap.price_minor * snap.quantity - snap.discount_minor - commission_minor;
    posted_id := uuidv7();

    BEGIN
        INSERT INTO public.journals (
            id, book_id, posting_key, posting_date, occurred_at, period_id,
            currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
        ) VALUES (
            posted_id, book, snap.posting_key, snap.business_date, clock_timestamp(), period,
            'USD', 'sale', snap.posting_key, 'Snapped sale',
            net + snap.tax_minor + snap.store_discount_minor,
            net + snap.tax_minor + snap.store_discount_minor
        );
        INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
        VALUES (posted_id, book, line_no, cash_id, net + snap.tax_minor, 0);
        line_no := line_no + 1;
        IF snap.store_discount_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, promo_id, snap.store_discount_minor, 0);
            line_no := line_no + 1;
        END IF;
        IF commission_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, commission_id, 0, commission_minor);
            line_no := line_no + 1;
        END IF;
        IF payable > 0 THEN
            INSERT INTO public.journal_lines (
                journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
            ) VALUES (
                posted_id, book, line_no, payable_id, 0, payable, 'vendor', vendor::text
            );
            line_no := line_no + 1;
        END IF;
        IF snap.tax_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, tax_id, 0, snap.tax_minor);
        END IF;
        INSERT INTO public.sale_lines (
            journal_id, line_no, item_id, price_minor, quantity, commission_minor, tax_minor,
            discount_minor, store_discount_minor
        ) VALUES (
            posted_id, 1, snap.item_id, snap.price_minor, snap.quantity, commission_minor, snap.tax_minor,
            snap.discount_minor, snap.store_discount_minor
        );
        INSERT INTO public.register_session_posts (session_id, journal_id)
        VALUES (snap.session_id, posted_id);
        IF snap.ticket_id IS NOT NULL THEN
            DELETE FROM public.ticket_lines AS tl
            WHERE tl.ticket_id = snap.ticket_id
              AND tl.item_id = snap.item_id
              AND (snap.line_no IS NULL OR tl.line_no = snap.line_no);
            DELETE FROM public.tickets AS ticket
            WHERE ticket.id = snap.ticket_id
              AND ticket.status = 'open'
              AND NOT EXISTS (
                  SELECT 1 FROM public.ticket_lines AS left_line WHERE left_line.ticket_id = ticket.id
              );
        END IF;
        SET CONSTRAINTS ALL IMMEDIATE;
        SELECT journal.journal_no INTO posted_no FROM public.journals AS journal WHERE journal.id = posted_id;
    EXCEPTION WHEN OTHERS THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = SQLERRM
        WHERE id = snap.id;
        RETURN NULL;
    END;

    SET CONSTRAINTS ALL DEFERRED;

    UPDATE public.register_snaps
    SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
    WHERE id = snap.id;

    RETURN posted_no;
END;
$$;

REVOKE ALL ON FUNCTION public.stall_mint_register_snaps(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_mint_register_snaps(uuid, uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_sync_snap(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_sync_snap(text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_apply_snap_price() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_apply_snap_price() TO stall_poster;


-- >>> folded from 074_vendor_entry_grants.sql
-- Narrow grants for stall_vendor_entry on consignor entry tables/functions.

GRANT USAGE ON SCHEMA public TO stall_vendor_entry;

GRANT SELECT (id, email, active) ON TABLE public.vendors TO stall_vendor_entry;
GRANT SELECT, INSERT ON TABLE public.vendor_entry_requests TO stall_vendor_entry;
GRANT INSERT ON TABLE public.vendor_entry_tokens TO stall_vendor_entry;
GRANT EXECUTE ON FUNCTION public.stall_vendor_open(text) TO stall_vendor_entry;


-- >>> folded from 077_second_signature_toggle.sql
-- Mall setting: require a second staff signature for discounts, voids, waives, payouts, and booth corrections.
-- Default false for family-run stores; turn on for multi-staff malls that use ceilings.

ALTER TABLE mall
    ADD COLUMN IF NOT EXISTS require_second_signature boolean NOT NULL DEFAULT false;


-- >>> folded from 078_vendor_entry_revoke.sql
-- Inactive vendors cannot redeem entry links. Entry request rows record client address for spray caps.

ALTER TABLE vendor_entry_requests
    ADD COLUMN IF NOT EXISTS client_address text NOT NULL DEFAULT '';

CREATE OR REPLACE FUNCTION public.stall_vendor_open(entry_hash text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    vendor uuid;
    token_id uuid;
    is_active boolean;
BEGIN
    SELECT link.id, link.vendor_id
    INTO token_id, vendor
    FROM public.vendor_entry_tokens AS link
    WHERE link.token_hash = entry_hash
      AND link.used_at IS NULL
      AND link.expires_at > clock_timestamp()
    FOR UPDATE;

    IF token_id IS NULL THEN
        RETURN NULL;
    END IF;

    SELECT vendor_row.active
    INTO is_active
    FROM public.vendors AS vendor_row
    WHERE vendor_row.id = vendor;

    IF is_active IS DISTINCT FROM true THEN
        UPDATE public.vendor_entry_tokens
        SET used_at = clock_timestamp()
        WHERE id = token_id;
        RETURN NULL;
    END IF;

    UPDATE public.vendor_entry_tokens
    SET used_at = clock_timestamp()
    WHERE id = token_id;

    RETURN vendor;
END;
$$;


-- >>> folded from 079_override_client_address.sql
-- Override lockout is per username + client address (same shape as email sign-in).

ALTER TABLE override_sign_in_failures
    ADD COLUMN IF NOT EXISTS client_address text NOT NULL DEFAULT '';

DROP FUNCTION IF EXISTS public.stall_override_attempts(text);
DROP FUNCTION IF EXISTS public.stall_override_record(text);

CREATE FUNCTION public.stall_override_attempts(who text, addr text DEFAULT ''::text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $_$
BEGIN
    IF who IS NULL OR who !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN 0;
    END IF;
    RETURN (
        SELECT count(*)::integer
        FROM public.override_sign_in_failures
        WHERE username = who
          AND client_address = COALESCE(addr, '')
          AND failed_at > clock_timestamp() - interval '15 minutes'
    );
END;
$_$;

CREATE FUNCTION public.stall_override_record(who text, addr text DEFAULT ''::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $_$
BEGIN
    IF who IS NULL OR who !~ '^[a-z][a-z0-9-]{0,62}$' THEN
        RETURN;
    END IF;
    DELETE FROM public.override_sign_in_failures
    WHERE failed_at <= clock_timestamp() - interval '15 minutes';
    INSERT INTO public.override_sign_in_failures (username, client_address)
    VALUES (who, COALESCE(addr, ''));
END;
$_$;

GRANT EXECUTE ON FUNCTION public.stall_override_attempts(text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_override_record(text, text) TO stall_poster;


-- >>> folded from 080_party_model.sql
-- Party model: identity on persons/organizations; vendor/customer/wait_list are roles.
-- Pre-party wait_list identity rows are deleted (truncate is append-only-blocked).
-- Vendors with first_name are backfilled onto parties/persons.

CREATE TABLE IF NOT EXISTS public.parties (
    id uuid DEFAULT uuidv7() NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT parties_pkey PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS public.persons (
    party_id uuid NOT NULL,
    first_name text NOT NULL,
    last_name text NOT NULL,
    display_name text,
    phone text,
    email text,
    address text,
    CONSTRAINT persons_pkey PRIMARY KEY (party_id),
    CONSTRAINT persons_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT,
    CONSTRAINT persons_first_name_chk CHECK (((first_name = btrim(first_name)) AND (first_name <> ''::text))),
    CONSTRAINT persons_last_name_chk CHECK (((last_name = btrim(last_name)) AND (last_name <> ''::text))),
    CONSTRAINT persons_display_name_chk CHECK (((display_name IS NULL) OR ((display_name = btrim(display_name)) AND (display_name <> ''::text) AND (char_length(display_name) <= 120)))),
    CONSTRAINT persons_phone_chk CHECK (((phone IS NULL) OR ((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40)))),
    CONSTRAINT persons_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200)))),
    CONSTRAINT persons_address_chk CHECK (((address IS NULL) OR ((address = btrim(address)) AND (address <> ''::text) AND (char_length(address) <= 400))))
);

CREATE TABLE IF NOT EXISTS public.organizations (
    party_id uuid NOT NULL,
    legal_name text NOT NULL,
    dba_name text,
    phone text,
    email text,
    address text,
    CONSTRAINT organizations_pkey PRIMARY KEY (party_id),
    CONSTRAINT organizations_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT,
    CONSTRAINT organizations_legal_name_chk CHECK (((legal_name = btrim(legal_name)) AND (legal_name <> ''::text) AND (char_length(legal_name) <= 120))),
    CONSTRAINT organizations_dba_name_chk CHECK (((dba_name IS NULL) OR ((dba_name = btrim(dba_name)) AND (dba_name <> ''::text) AND (char_length(dba_name) <= 120)))),
    CONSTRAINT organizations_phone_chk CHECK (((phone IS NULL) OR ((phone = btrim(phone)) AND (phone <> ''::text) AND (char_length(phone) <= 40)))),
    CONSTRAINT organizations_email_chk CHECK (((email IS NULL) OR ((email = btrim(email)) AND (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text) AND (char_length(email) <= 200)))),
    CONSTRAINT organizations_address_chk CHECK (((address IS NULL) OR ((address = btrim(address)) AND (address <> ''::text) AND (char_length(address) <= 400))))
);

CREATE TABLE IF NOT EXISTS public.party_roles (
    id uuid DEFAULT uuidv7() NOT NULL,
    party_id uuid NOT NULL,
    role_type text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT party_roles_pkey PRIMARY KEY (id),
    CONSTRAINT party_roles_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT,
    CONSTRAINT party_roles_party_type_key UNIQUE (party_id, role_type),
    CONSTRAINT party_roles_type_chk CHECK ((role_type = ANY (ARRAY['vendor'::text, 'customer'::text, 'wait_list'::text]))),
    CONSTRAINT party_roles_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text])))
);

CREATE INDEX IF NOT EXISTS party_roles_type_status_idx ON public.party_roles USING btree (role_type, status);

CREATE OR REPLACE FUNCTION public.stall_person_display_name(first_name text, last_name text, display_name text DEFAULT NULL::text) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    SELECT CASE
        WHEN display_name IS NOT NULL AND btrim(display_name) <> '' THEN btrim(display_name)
        WHEN first_name = last_name THEN first_name
        ELSE btrim(first_name || ' ' || last_name)
    END;
$$;

CREATE OR REPLACE FUNCTION public.stall_organization_display_name(legal_name text, dba_name text DEFAULT NULL::text) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    SELECT COALESCE(NULLIF(btrim(dba_name), ''), btrim(legal_name));
$$;

CREATE OR REPLACE FUNCTION public.stall_party_display_name(target_party uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    SELECT COALESCE(
        (SELECT public.stall_person_display_name(p.first_name, p.last_name, p.display_name)
         FROM public.persons p WHERE p.party_id = target_party),
        (SELECT public.stall_organization_display_name(o.legal_name, o.dba_name)
         FROM public.organizations o WHERE o.party_id = target_party),
        ''
    );
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_party_subtype() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF TG_TABLE_NAME = 'persons' AND EXISTS (SELECT 1 FROM public.organizations WHERE party_id = NEW.party_id) THEN
        RAISE EXCEPTION 'a party is a person or an organization, not both'
            USING ERRCODE = '23514';
    END IF;
    IF TG_TABLE_NAME = 'organizations' AND EXISTS (SELECT 1 FROM public.persons WHERE party_id = NEW.party_id) THEN
        RAISE EXCEPTION 'a party is a person or an organization, not both'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS persons_one_subtype ON public.persons;
CREATE TRIGGER persons_one_subtype BEFORE INSERT OR UPDATE ON public.persons
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_party_subtype();

DROP TRIGGER IF EXISTS organizations_one_subtype ON public.organizations;
CREATE TRIGGER organizations_one_subtype BEFORE INSERT OR UPDATE ON public.organizations
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_party_subtype();

CREATE OR REPLACE FUNCTION public.stall_assert_vendor_role_person() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.role_type = 'vendor' AND NEW.status = 'active' THEN
        IF NOT EXISTS (SELECT 1 FROM public.persons WHERE party_id = NEW.party_id) THEN
            RAISE EXCEPTION 'a vendor role needs a person'
                USING ERRCODE = '23514';
        END IF;
        IF EXISTS (SELECT 1 FROM public.organizations WHERE party_id = NEW.party_id) THEN
            RAISE EXCEPTION 'a vendor role needs a person'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    IF NEW.role_type = 'wait_list' AND NEW.status = 'active' THEN
        IF NOT EXISTS (SELECT 1 FROM public.persons WHERE party_id = NEW.party_id) THEN
            RAISE EXCEPTION 'a wait list role needs a person'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS party_roles_vendor_person ON public.party_roles;
CREATE TRIGGER party_roles_vendor_person BEFORE INSERT OR UPDATE ON public.party_roles
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_vendor_role_person();

-- Backfill vendors that still hold identity columns into parties/persons/roles.
DO $$
DECLARE
    row record;
    party uuid;
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'vendors' AND column_name = 'first_name'
    ) AND NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'vendors' AND column_name = 'party_id'
    ) THEN
        ALTER TABLE public.vendors ADD COLUMN party_id uuid;
        FOR row IN SELECT * FROM public.vendors LOOP
            INSERT INTO public.parties DEFAULT VALUES RETURNING id INTO party;
            INSERT INTO public.persons (party_id, first_name, last_name, display_name, phone, email, address)
            VALUES (
                party,
                row.first_name,
                row.last_name,
                row.business_name,
                row.phone,
                row.email,
                row.address
            );
            INSERT INTO public.party_roles (party_id, role_type, status)
            VALUES (party, 'vendor', CASE WHEN row.active THEN 'active' ELSE 'inactive' END);
            UPDATE public.vendors SET party_id = party WHERE id = row.id;
        END LOOP;
        ALTER TABLE public.vendors ALTER COLUMN party_id SET NOT NULL;
        ALTER TABLE public.vendors ADD CONSTRAINT vendors_party_id_key UNIQUE (party_id);
        ALTER TABLE public.vendors
            ADD CONSTRAINT vendors_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT;
        -- Replace generated name with denormalized display synced from persons (reports keep vendor.name).
        DROP FUNCTION IF EXISTS public.stall_payout_run_quote(uuid, uuid);
        DROP FUNCTION IF EXISTS public.stall_payout_quote(uuid, date, date, date, date);
        DROP FUNCTION IF EXISTS public.stall_payout_pack(uuid, date, date, date, date);
        DROP VIEW IF EXISTS public.payout_pack;
        -- email stays on vendors as a synced copy: stall_apply_vendor_letter_copy is bound to
        -- vendor_letter_copies_apply_no_delete and cannot be CREATE OR REPLACE'd to join persons.
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS name;
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS first_name;
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS last_name;
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS business_name;
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS phone;
        ALTER TABLE public.vendors DROP COLUMN IF EXISTS address;
        ALTER TABLE public.vendors ADD COLUMN name text NOT NULL DEFAULT '';
        UPDATE public.vendors AS vendor
        SET name = public.stall_person_display_name(person.first_name, person.last_name, person.display_name),
            email = person.email
        FROM public.persons AS person
        WHERE person.party_id = vendor.party_id;
        ALTER TABLE public.vendors ALTER COLUMN name DROP DEFAULT;
    ELSIF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'vendors' AND column_name = 'party_id'
    ) THEN
        ALTER TABLE public.vendors ADD COLUMN party_id uuid NOT NULL;
        ALTER TABLE public.vendors ADD CONSTRAINT vendors_party_id_key UNIQUE (party_id);
        ALTER TABLE public.vendors
            ADD CONSTRAINT vendors_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_vendor_code() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.vendors AS other
        WHERE other.code = NEW.code AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That code is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS vendors_refuse_duplicate_code ON public.vendors;
CREATE TRIGGER vendors_refuse_duplicate_code BEFORE INSERT OR UPDATE OF code ON public.vendors
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_vendor_code();

CREATE OR REPLACE FUNCTION public.stall_assert_vendor_extension_role() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.party_roles
        WHERE party_id = NEW.party_id AND role_type = 'vendor' AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'a vendor row needs an active vendor role'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.persons WHERE party_id = NEW.party_id) THEN
        RAISE EXCEPTION 'a vendor role needs a person'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS vendors_require_role ON public.vendors;
CREATE TRIGGER vendors_require_role BEFORE INSERT OR UPDATE OF party_id ON public.vendors
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_vendor_extension_role();

CREATE OR REPLACE FUNCTION public.stall_sync_vendor_display_name() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF TG_TABLE_NAME = 'vendors' THEN
        SELECT public.stall_person_display_name(person.first_name, person.last_name, person.display_name),
               person.email
        INTO NEW.name, NEW.email
        FROM public.persons AS person
        WHERE person.party_id = NEW.party_id;
        IF NEW.name IS NULL OR NEW.name = '' THEN
            RAISE EXCEPTION 'a vendor role needs a person'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;
    UPDATE public.vendors
    SET name = public.stall_person_display_name(NEW.first_name, NEW.last_name, NEW.display_name),
        email = NEW.email
    WHERE party_id = NEW.party_id;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS vendors_sync_display_name ON public.vendors;
CREATE TRIGGER vendors_sync_display_name BEFORE INSERT OR UPDATE OF party_id ON public.vendors
    FOR EACH ROW EXECUTE FUNCTION public.stall_sync_vendor_display_name();

DROP TRIGGER IF EXISTS persons_sync_vendor_display_name ON public.persons;
CREATE TRIGGER persons_sync_vendor_display_name
    AFTER INSERT OR UPDATE OF first_name, last_name, display_name, email ON public.persons
    FOR EACH ROW EXECUTE FUNCTION public.stall_sync_vendor_display_name();

-- Tickets: customer is a party with customer role.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'tickets' AND column_name = 'customer_id'
    ) THEN
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tickets_customer_id_fkey') THEN
            ALTER TABLE public.tickets DROP CONSTRAINT tickets_customer_id_fkey;
        END IF;
        ALTER TABLE public.tickets DROP COLUMN customer_id;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'tickets' AND column_name = 'customer_party_id'
    ) THEN
        ALTER TABLE public.tickets ADD COLUMN customer_party_id uuid;
        ALTER TABLE public.tickets
            ADD CONSTRAINT tickets_customer_party_id_fkey
            FOREIGN KEY (customer_party_id) REFERENCES public.parties (id) ON DELETE RESTRICT;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_ticket_customer_role() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.customer_party_id IS NULL THEN
        RETURN NEW;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.party_roles
        WHERE party_id = NEW.customer_party_id AND role_type = 'customer' AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'Choose a customer to hold a layaway.'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tickets_customer_role ON public.tickets;
CREATE TRIGGER tickets_customer_role BEFORE INSERT OR UPDATE OF customer_party_id ON public.tickets
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_ticket_customer_role();

DROP TABLE IF EXISTS public.customers CASCADE;

-- Wait list: extension on party_id (person + wait_list role).
-- Append-only truncate triggers cannot be dropped; reshape the empty table in place.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'wait_list' AND column_name = 'first_name'
    ) THEN
        -- Truncate is refused (append-only). DELETE is allowed; party cutover does not
        -- keep pre-party wait-list identity rows (name/email move to persons after).
        DELETE FROM public.wait_list;
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'wait_list_pkey') THEN
            ALTER TABLE public.wait_list DROP CONSTRAINT wait_list_pkey;
        END IF;
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'wait_list_first_name_chk') THEN
            ALTER TABLE public.wait_list DROP CONSTRAINT wait_list_first_name_chk;
        END IF;
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'wait_list_last_name_chk') THEN
            ALTER TABLE public.wait_list DROP CONSTRAINT wait_list_last_name_chk;
        END IF;
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'wait_list_email_chk') THEN
            ALTER TABLE public.wait_list DROP CONSTRAINT wait_list_email_chk;
        END IF;
        IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'wait_list_phone_chk') THEN
            ALTER TABLE public.wait_list DROP CONSTRAINT wait_list_phone_chk;
        END IF;
        DROP INDEX IF EXISTS wait_list_open_email_key;
        ALTER TABLE public.wait_list ADD COLUMN party_id uuid;
        ALTER TABLE public.wait_list DROP COLUMN IF EXISTS id;
        ALTER TABLE public.wait_list DROP COLUMN IF EXISTS first_name;
        ALTER TABLE public.wait_list DROP COLUMN IF EXISTS last_name;
        ALTER TABLE public.wait_list DROP COLUMN IF EXISTS email;
        ALTER TABLE public.wait_list DROP COLUMN IF EXISTS phone;
        ALTER TABLE public.wait_list ALTER COLUMN party_id SET NOT NULL;
        ALTER TABLE public.wait_list ADD CONSTRAINT wait_list_pkey PRIMARY KEY (party_id);
        ALTER TABLE public.wait_list
            ADD CONSTRAINT wait_list_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_role() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.party_roles
        WHERE party_id = NEW.party_id AND role_type = 'wait_list' AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'a wait list row needs an active wait list role'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.persons WHERE party_id = NEW.party_id) THEN
        RAISE EXCEPTION 'a wait list role needs a person'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wait_list_require_role ON public.wait_list;
CREATE TRIGGER wait_list_require_role BEFORE INSERT OR UPDATE OF party_id ON public.wait_list
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_wait_list_role();

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_open_email() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    wait_email text;
BEGIN
    IF NEW.status NOT IN ('waiting', 'contacted') THEN
        RETURN NEW;
    END IF;
    SELECT person.email INTO wait_email FROM public.persons AS person WHERE person.party_id = NEW.party_id;
    IF wait_email IS NULL OR btrim(wait_email) = '' THEN
        RAISE EXCEPTION 'Enter an email for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    -- Same open address waits on the other session, then one of them is refused.
    PERFORM pg_advisory_xact_lock(hashtext('wait-list-email'), hashtext(lower(wait_email)));
    IF EXISTS (
        SELECT 1
        FROM public.wait_list AS other
        JOIN public.persons AS person ON person.party_id = other.party_id
        WHERE other.party_id IS DISTINCT FROM NEW.party_id
          AND other.status = ANY (ARRAY['waiting'::text, 'contacted'::text])
          AND lower(person.email) = lower(wait_email)
    ) THEN
        RAISE EXCEPTION 'That email is already on the wait list.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wait_list_open_email ON public.wait_list;
CREATE TRIGGER wait_list_open_email BEFORE INSERT OR UPDATE ON public.wait_list
    FOR EACH ROW EXECUTE FUNCTION public.stall_assert_wait_list_open_email();

DROP INDEX IF EXISTS wait_list_open_email_key;

-- Missing FKs (conname checks must be schema-scoped; leftover tenants share names).
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint AS constraint_row
        JOIN pg_class AS relation ON relation.oid = constraint_row.conrelid
        JOIN pg_namespace AS namespace ON namespace.oid = relation.relnamespace
        WHERE constraint_row.conname = 'commission_rules_vendor_id_fkey'
          AND namespace.nspname = current_schema()
    ) THEN
        ALTER TABLE public.commission_rules
            ADD CONSTRAINT commission_rules_vendor_id_fkey
            FOREIGN KEY (vendor_id) REFERENCES public.vendors (id) ON DELETE RESTRICT;
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint AS constraint_row
        JOIN pg_class AS relation ON relation.oid = constraint_row.conrelid
        JOIN pg_namespace AS namespace ON namespace.oid = relation.relnamespace
        WHERE constraint_row.conname = 'vendor_entry_tokens_vendor_id_fkey'
          AND namespace.nspname = current_schema()
    ) THEN
        ALTER TABLE public.vendor_entry_tokens
            ADD CONSTRAINT vendor_entry_tokens_vendor_id_fkey
            FOREIGN KEY (vendor_id) REFERENCES public.vendors (id) ON DELETE RESTRICT;
    END IF;
END;
$$;

CREATE OR REPLACE VIEW public.vendor_display AS
 SELECT vendor.id AS vendor_id,
    vendor.party_id,
    vendor.code,
    vendor.name,
    person.first_name,
    person.last_name,
    person.display_name AS business_name,
    person.phone,
    person.email,
    person.address,
    vendor.active,
    vendor.email_bounced,
    vendor.commission_bps,
    vendor.agreement_starts_on,
    vendor.agreement_ends_on,
    vendor.tax_id,
    vendor.notes,
    vendor.tax_exempt,
    vendor.tax_exempt_number,
    vendor.payout_mode,
    vendor.discount_by,
    vendor.keep_days,
    vendor.expiry_action
   FROM (public.vendors vendor
     JOIN public.persons person ON ((person.party_id = vendor.party_id)));

-- stall_apply_vendor_letter_copy is bound to vendor_letter_copies_apply_no_delete;
-- CREATE OR REPLACE is refused. Party-aware body lives in 001_tenant.sql.

CREATE OR REPLACE VIEW public.payout_pack AS
WITH params AS (
         SELECT run.id AS run_id,
            run.sales_from,
            run.sales_to,
            run.rent_month,
            run.posting_date,
            vendor.id AS vendor_id,
            vendor.code,
            vendor.name AS name,
            vendor.payout_mode AS mode
           FROM (public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
             JOIN public.vendors vendor ON (((vendor.active OR (EXISTS ( SELECT 1
                   FROM public.stall_vendor_balances(vendor.id) open(rent_minor, clawback_minor, payable_minor, deposit_minor)
                  WHERE ((open.rent_minor <> 0) OR (open.clawback_minor <> 0) OR (open.payable_minor <> 0) OR (open.deposit_minor <> 0))))) AND ((public.stall_pack_vendor_id() IS NULL) OR (vendor.id = public.stall_pack_vendor_id())))))
        ), own AS (
         SELECT run.id AS run_id,
            journal.id AS journal_id
           FROM (public.stall_pack_runs() run(id, sales_from, sales_to, rent_month, posting_date)
             JOIN public.journals journal ON (((journal.posting_key ~~ (('settlement:'::text || (run.id)::text) || ':%'::text)) OR (journal.posting_key ~~ (('disbursement:'::text || (run.id)::text) || ':%'::text)))))
        UNION
         SELECT link.run_id,
            link.journal_id
           FROM public.payout_run_journals link
        ), pay AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS brought_forward_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE (journal.posting_date >= params.sales_from)), (0)::numeric) AS movement_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'item_return'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS return_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'sale'::text) AND journal.is_reversal AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS void_minor,
            COALESCE(sum(line.debit_minor) FILTER (WHERE ((journal.source_type = 'sale'::text) AND (NOT journal.is_reversal) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS draw_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = ANY (ARRAY['check_disbursement'::text, 'cash_disbursement'::text, 'safe_disbursement'::text])) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS check_paid_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'settlement'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS settlement_applied_minor
           FROM (((params
             JOIN public.journal_lines line ON (((line.subledger_type = 'vendor'::text) AND (line.subledger_ref = (params.vendor_id)::text))))
             JOIN public.journals journal ON ((journal.id = line.journal_id)))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'vendor_payable'::text))))
          WHERE (NOT (EXISTS ( SELECT 1
                   FROM own
                  WHERE ((own.run_id = params.run_id) AND (own.journal_id = journal.id)))))
          GROUP BY params.run_id, params.vendor_id
        ), sale AS (
         SELECT payout_pack_sales.run_id,
            payout_pack_sales.vendor_id,
            COALESCE(sum((payout_pack_sales.price_minor * payout_pack_sales.quantity)), (0)::numeric) AS sales_minor,
            COALESCE(sum(payout_pack_sales.discount_minor), (0)::numeric) AS discount_minor,
            COALESCE(sum(payout_pack_sales.commission_minor), (0)::numeric) AS commission_minor,
            COALESCE(sum(payout_pack_sales.tax_minor), (0)::numeric) AS tax_minor
           FROM public.payout_pack_sales
          GROUP BY payout_pack_sales.run_id, payout_pack_sales.vendor_id
        ), rent_posted AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.debit_minor - line.credit_minor)), (0)::numeric) AS total_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'rent_charge'::text) AND (public.stall_rent_period_of("substring"(journal.posting_key, '^rent-charge:[0-9a-f-]{36}:(.+)$'::text)) = params.rent_month))), (0)::numeric) AS month_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE ((journal.source_type = 'rent_payment'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS paid_minor,
            COALESCE(sum((line.credit_minor - line.debit_minor)) FILTER (WHERE ((journal.source_type = 'settlement'::text) AND ((journal.posting_date >= params.sales_from) AND (journal.posting_date <= params.sales_to)))), (0)::numeric) AS settlement_minor
           FROM (((params
             JOIN public.journal_lines line ON (((line.subledger_type = 'assignment'::text) AND (line.subledger_ref IN ( SELECT (assignment.id)::text AS id
                   FROM public.booth_assignments assignment
                  WHERE (assignment.vendor_id = params.vendor_id))))))
             JOIN public.journals journal ON ((journal.id = line.journal_id)))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'booth_rent_receivable'::text))))
          WHERE (NOT (EXISTS ( SELECT 1
                   FROM own
                  WHERE ((own.run_id = params.run_id) AND (own.journal_id = journal.id)))))
          GROUP BY params.run_id, params.vendor_id
        ), missing_month AS (
         SELECT payout_missing_rent.run_id,
            payout_missing_rent.vendor_id,
            payout_missing_rent.month_start,
            payout_missing_rent.posting_date,
            payout_missing_rent.amount
           FROM public.payout_missing_rent
        ), missing AS (
         SELECT missing_month.run_id,
            missing_month.vendor_id,
            COALESCE(sum(missing_month.amount), (0)::numeric) AS total_minor,
            COALESCE(sum(missing_month.amount) FILTER (WHERE (missing_month.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum(missing_month.amount) FILTER (WHERE (missing_month.month_start = params.rent_month)), (0)::numeric) AS month_minor
           FROM (missing_month
             JOIN params ON (((params.run_id = missing_month.run_id) AND (params.vendor_id = missing_month.vendor_id))))
          GROUP BY missing_month.run_id, missing_month.vendor_id
        ), own_rent AS (
         SELECT params.run_id,
            params.vendor_id,
            COALESCE(sum((line.debit_minor - line.credit_minor)), (0)::numeric) AS total_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE (journal.posting_date < params.sales_from)), (0)::numeric) AS before_minor,
            COALESCE(sum((line.debit_minor - line.credit_minor)) FILTER (WHERE ((journal.source_type = 'rent_charge'::text) AND (public.stall_rent_period_of("substring"(journal.posting_key, '^rent-charge:[0-9a-f-]{36}:(.+)$'::text)) = params.rent_month))), (0)::numeric) AS month_minor
           FROM ((((params
             JOIN public.payout_run_journals link ON (((link.run_id = params.run_id) AND (link.role = 'rent_charge'::text))))
             JOIN public.journals journal ON ((journal.id = link.journal_id)))
             JOIN public.journal_lines line ON (((line.journal_id = journal.id) AND (line.subledger_type = 'assignment'::text))))
             JOIN public.chart_roles role ON (((role.account_id = line.account_id) AND (role.role = 'booth_rent_receivable'::text))))
          WHERE (line.subledger_ref IN ( SELECT (assignment.id)::text AS id
                   FROM public.booth_assignments assignment
                  WHERE (assignment.vendor_id = params.vendor_id)))
          GROUP BY params.run_id, params.vendor_id
        ), figures AS (
         SELECT params.run_id,
            params.vendor_id,
            params.code,
            params.name,
            params.mode,
            params.posting_date,
            COALESCE(sale.sales_minor, (0)::numeric) AS sales_minor,
            COALESCE(sale.commission_minor, (0)::numeric) AS commission_minor,
            COALESCE(sale.tax_minor, (0)::numeric) AS tax_minor,
            COALESCE(sale.discount_minor, (0)::numeric) AS discount_minor,
            COALESCE(pay.return_minor, (0)::numeric) AS return_minor,
            COALESCE(pay.void_minor, (0)::numeric) AS void_minor,
            COALESCE(pay.draw_minor, (0)::numeric) AS draw_minor,
            COALESCE(pay.check_paid_minor, (0)::numeric) AS check_paid_minor,
            COALESCE(pay.settlement_applied_minor, (0)::numeric) AS settlement_applied_minor,
            COALESCE(pay.brought_forward_minor, (0)::numeric) AS brought_forward_minor,
            (COALESCE(pay.brought_forward_minor, (0)::numeric) + COALESCE(pay.movement_minor, (0)::numeric)) AS carried_payable_minor,
            ((COALESCE(rent_posted.before_minor, (0)::numeric) + COALESCE(missing.before_minor, (0)::numeric)) + COALESCE(own_rent.before_minor, (0)::numeric)) AS rent_brought_forward_minor,
            ((COALESCE(rent_posted.month_minor, (0)::numeric) + COALESCE(missing.month_minor, (0)::numeric)) + COALESCE(own_rent.month_minor, (0)::numeric)) AS rent_minor,
            COALESCE(rent_posted.paid_minor, (0)::numeric) AS rent_paid_since_minor,
            COALESCE(rent_posted.settlement_minor, (0)::numeric) AS rent_settlement_minor,
            ((COALESCE(rent_posted.total_minor, (0)::numeric) + COALESCE(missing.total_minor, (0)::numeric)) + COALESCE(own_rent.total_minor, (0)::numeric)) AS rent_total_minor
           FROM (((((params
             LEFT JOIN pay ON (((pay.run_id = params.run_id) AND (pay.vendor_id = params.vendor_id))))
             LEFT JOIN sale ON (((sale.run_id = params.run_id) AND (sale.vendor_id = params.vendor_id))))
             LEFT JOIN rent_posted ON (((rent_posted.run_id = params.run_id) AND (rent_posted.vendor_id = params.vendor_id))))
             LEFT JOIN missing ON (((missing.run_id = params.run_id) AND (missing.vendor_id = params.vendor_id))))
             LEFT JOIN own_rent ON (((own_rent.run_id = params.run_id) AND (own_rent.vendor_id = params.vendor_id))))
        )
 SELECT figures.run_id,
    figures.vendor_id,
    figures.code,
    figures.name,
    COALESCE(spot.booth_code, ''::text) AS booth,
    figures.mode,
    figures.sales_minor,
    figures.commission_minor,
    figures.tax_minor,
    figures.discount_minor,
    figures.return_minor,
    figures.void_minor,
    figures.draw_minor,
    figures.check_paid_minor,
    figures.settlement_applied_minor,
    figures.rent_minor,
    ((((figures.rent_total_minor - figures.rent_brought_forward_minor) - figures.rent_minor) + figures.rent_paid_since_minor) + figures.rent_settlement_minor) AS rent_charged_minor,
    figures.rent_brought_forward_minor,
    figures.rent_paid_since_minor,
    ((figures.carried_payable_minor - figures.brought_forward_minor) - (((((((figures.sales_minor - figures.discount_minor) - figures.commission_minor) - figures.return_minor) - figures.void_minor) - figures.draw_minor) - figures.check_paid_minor) - figures.settlement_applied_minor)) AS adjustment_minor,
    figures.brought_forward_minor,
    figures.carried_payable_minor,
    figures.rent_total_minor AS carried_rent_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN LEAST(GREATEST(figures.carried_payable_minor, (0)::numeric), GREATEST(figures.rent_total_minor, (0)::numeric))
            ELSE (0)::numeric
        END AS settled_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.carried_payable_minor - figures.rent_total_minor), (0)::numeric)
            ELSE GREATEST(figures.carried_payable_minor, (0)::numeric)
        END AS check_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.rent_total_minor - figures.carried_payable_minor), (0)::numeric)
            ELSE GREATEST(figures.rent_total_minor, (0)::numeric)
        END AS owes_minor,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN (figures.carried_payable_minor - figures.rent_total_minor)
            ELSE figures.carried_payable_minor
        END AS net_minor,
    figures.rent_brought_forward_minor AS prior,
    (((figures.rent_total_minor - figures.rent_brought_forward_minor) + figures.rent_paid_since_minor) + figures.rent_settlement_minor) AS charged,
    (figures.rent_paid_since_minor + figures.rent_settlement_minor) AS paid,
    figures.carried_payable_minor AS payable,
    figures.rent_total_minor AS rent,
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.carried_payable_minor - figures.rent_total_minor), (0)::numeric)
            ELSE GREATEST(figures.carried_payable_minor, (0)::numeric)
        END AS "check",
        CASE
            WHEN (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) THEN GREATEST((figures.rent_total_minor - figures.carried_payable_minor), (0)::numeric)
            ELSE GREATEST(figures.rent_total_minor, (0)::numeric)
        END AS owes,
    (mall_settings.booth_rentals_enabled AND mall_settings.rent_prepaid_from_prior_sales) AS rent_from_sales,
    spot.booth_id
   FROM ((figures
     CROSS JOIN public.mall mall_settings)
     LEFT JOIN LATERAL ( SELECT booth.id AS booth_id,
            booth.code AS booth_code
           FROM (public.booth_assignments assignment
             JOIN public.booths booth ON ((booth.id = assignment.booth_id)))
          WHERE ((assignment.vendor_id = figures.vendor_id) AND (assignment.assignment_range @> figures.posting_date))
          ORDER BY booth.code
         LIMIT 1) spot ON (true));

CREATE OR REPLACE FUNCTION public.stall_payout_pack(target_run uuid, window_from date, window_to date, window_rent date, window_posting date) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
DECLARE
    preview_id uuid := '00000000-0000-0000-0000-000000000000';
BEGIN
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_from', window_from::text, true);
    PERFORM set_config('stall.pack_to', window_to::text, true);
    PERFORM set_config('stall.pack_rent', COALESCE(window_rent::text, ''), true);
    PERFORM set_config('stall.pack_posting', window_posting::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = COALESCE(target_run, preview_id);
    PERFORM set_config('stall.pack_from', '', true);
    PERFORM set_config('stall.pack_to', '', true);
    PERFORM set_config('stall.pack_rent', '', true);
    PERFORM set_config('stall.pack_posting', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_run', '', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_payout_quote(target_vendor uuid, window_from date, window_to date, window_rent date, window_posting date) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
DECLARE
    preview_id uuid := '00000000-0000-0000-0000-000000000000';
BEGIN
    IF target_vendor IS NULL THEN
        RAISE EXCEPTION 'a payout quote needs a vendor'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', target_vendor::text, true);
    PERFORM set_config('stall.pack_from', window_from::text, true);
    PERFORM set_config('stall.pack_to', window_to::text, true);
    PERFORM set_config('stall.pack_rent', COALESCE(window_rent::text, ''), true);
    PERFORM set_config('stall.pack_posting', window_posting::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = preview_id
          AND vendor_id = target_vendor;
    PERFORM set_config('stall.pack_from', '', true);
    PERFORM set_config('stall.pack_to', '', true);
    PERFORM set_config('stall.pack_rent', '', true);
    PERFORM set_config('stall.pack_posting', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
    PERFORM set_config('stall.pack_run', '', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_payout_run_quote(target_run uuid, target_vendor uuid) RETURNS SETOF public.payout_pack
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF target_run IS NULL OR target_vendor IS NULL THEN
        RAISE EXCEPTION 'a payout run quote needs a run and a vendor'
            USING ERRCODE = '23514';
    END IF;
    PERFORM set_config('stall.pack_run', target_run::text, true);
    PERFORM set_config('stall.pack_vendor', target_vendor::text, true);
    RETURN QUERY
        SELECT *
        FROM payout_pack
        WHERE run_id = target_run
          AND vendor_id = target_vendor;
    PERFORM set_config('stall.pack_run', '', true);
    PERFORM set_config('stall.pack_vendor', '', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_propose_markdowns(on_date date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    filed integer := 0;
    piece record;
    next_step uuid;
    original bigint;
    proposed bigint;
BEGIN
    IF on_date IS NULL THEN
        RAISE EXCEPTION 'a markdown needs a day'
            USING ERRCODE = '23514';
    END IF;

    FOR piece IN
        SELECT item.id
        FROM public.items AS item
        WHERE item.placement = 'consigned'
          AND item.quantity > 0
          AND item.held IS DISTINCT FROM true
    LOOP
        SELECT step.id
        INTO next_step
        FROM public.markdown_steps AS step
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.item_price_events AS prior
            WHERE prior.item_id = piece.id
              AND prior.step_id = step.id
        )
        AND NOT EXISTS (
            SELECT 1
            FROM public.markdown_proposals AS open_row
            WHERE open_row.item_id = piece.id
              AND open_row.step_id = step.id
              AND open_row.status = 'proposed'
        )
        ORDER BY step.days_on_floor
        LIMIT 1;

        IF next_step IS NULL THEN
            CONTINUE;
        END IF;

        IF EXISTS (
            SELECT 1
            FROM public.items AS aged
            JOIN public.markdown_steps AS step ON step.id = next_step
            WHERE aged.id = piece.id
              AND aged.intake_on + step.days_on_floor > on_date
        ) THEN
            CONTINUE;
        END IF;

        SELECT event.prior_minor INTO original
        FROM public.item_price_events AS event
        WHERE event.item_id = piece.id
        ORDER BY event.applied_on, event.id
        LIMIT 1;
        IF original IS NULL THEN
            SELECT price_minor INTO original FROM public.items WHERE id = piece.id;
        END IF;

        SELECT public.stall_half_up(original, 10000 - step.percent * 100)
        INTO proposed
        FROM public.markdown_steps AS step
        WHERE step.id = next_step;

        INSERT INTO public.markdown_proposals (item_id, step_id, proposed_minor, proposed_on)
        VALUES (piece.id, next_step, proposed, on_date);
        filed := filed + 1;
    END LOOP;

    RETURN filed;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_quantity_deal(item uuid, units integer, tag bigint) RETURNS TABLE(picked_offer uuid, vendor_discount bigint, store_discount bigint)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_day date;
    vendor uuid;
    best_savings bigint := 0;
    best_rank integer := 4;
    best_offer uuid;
    best_funded text;
    row_offer uuid;
    row_funded text;
    row_kind text;
    row_threshold integer;
    row_deal bigint;
    row_rank integer;
    savings bigint;
    groups integer;
BEGIN
    IF units < 1 OR tag < 1 THEN
        RETURN;
    END IF;

    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO mall_day
    FROM public.mall;

    SELECT items.vendor_id INTO vendor
    FROM public.items AS items
    WHERE items.id = item;

    FOR row_offer, row_funded, row_kind, row_threshold, row_deal, row_rank IN
        SELECT offer.id, offer.funded_by, offer.kind, offer.threshold_qty, offer.deal_minor,
               CASE offer.scope WHEN 'item' THEN 1 WHEN 'vendor' THEN 2 ELSE 3 END
        FROM public.offers AS offer
        WHERE offer.starts_on <= mall_day
          AND (offer.ends_on IS NULL OR offer.ends_on >= mall_day)
          AND (
              (offer.scope = 'item' AND offer.scope_id = item)
              OR (offer.scope = 'vendor' AND offer.scope_id = vendor)
              OR offer.scope = 'store'
          )
    LOOP
        savings := 0;
        IF row_kind = 'bundle' THEN
            groups := units / row_threshold;
            IF groups >= 1 THEN
                savings := tag * units - (groups * row_deal + (units % row_threshold) * tag);
            END IF;
        ELSIF units >= row_threshold AND row_deal < tag THEN
            savings := units * (tag - row_deal);
        END IF;
        IF savings > best_savings
            OR (
                savings = best_savings
                AND savings > 0
                AND (row_rank < best_rank OR (row_rank = best_rank AND row_offer < best_offer))
            ) THEN
            best_savings := savings;
            best_rank := row_rank;
            best_offer := row_offer;
            best_funded := row_funded;
        END IF;
    END LOOP;

    IF best_savings < 1 OR best_offer IS NULL THEN
        RETURN;
    END IF;

    picked_offer := best_offer;
    vendor_discount := CASE WHEN best_funded = 'store' THEN 0 ELSE best_savings END;
    store_discount := CASE WHEN best_funded = 'store' THEN best_savings ELSE 0 END;
    RETURN NEXT;
END;
$$;

-- stall_refuse_booth_deposit_overdraw is bound to journal_lines_booth_deposit_append_only;
-- CREATE OR REPLACE is refused. Body is unchanged in 001_tenant.sql.

CREATE OR REPLACE FUNCTION public.stall_refuse_export_tie(from_date date, to_date date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    export_system text;
    delta bigint;
BEGIN
    FOREACH export_system IN ARRAY ARRAY['quickbooks', 'xero'] LOOP
        delta := public.stall_export_tie_delta(export_system, from_date, to_date);
        IF delta <> 0 THEN
            RAISE EXCEPTION 'the export does not tie to the books'
                USING ERRCODE = '23514';
        END IF;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_refuse_report_drift(report_minor bigint, books_minor bigint) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF report_minor IS DISTINCT FROM books_minor THEN
        RAISE EXCEPTION 'a report disagrees with the books'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE TRIGGER parties_no_truncate BEFORE TRUNCATE ON public.parties
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.parties ENABLE ALWAYS TRIGGER parties_no_truncate;

CREATE TRIGGER persons_no_truncate BEFORE TRUNCATE ON public.persons
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.persons ENABLE ALWAYS TRIGGER persons_no_truncate;

CREATE TRIGGER organizations_no_truncate BEFORE TRUNCATE ON public.organizations
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.organizations ENABLE ALWAYS TRIGGER organizations_no_truncate;

CREATE TRIGGER party_roles_no_truncate BEFORE TRUNCATE ON public.party_roles
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.party_roles ENABLE ALWAYS TRIGGER party_roles_no_truncate;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.parties TO stall_poster;
GRANT SELECT ON TABLE public.parties TO stall_backup;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.persons TO stall_poster;
GRANT SELECT ON TABLE public.persons TO stall_backup;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organizations TO stall_poster;
GRANT SELECT ON TABLE public.organizations TO stall_backup;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.party_roles TO stall_poster;
GRANT SELECT ON TABLE public.party_roles TO stall_backup;
GRANT SELECT ON TABLE public.vendor_display TO stall_poster;
GRANT SELECT ON TABLE public.vendor_display TO stall_backup;
GRANT SELECT ON TABLE public.payout_pack TO stall_poster;
GRANT SELECT ON TABLE public.payout_pack TO stall_backup;
GRANT SELECT (id, active, party_id) ON TABLE public.vendors TO stall_vendor_entry;
GRANT SELECT (party_id, email) ON TABLE public.persons TO stall_vendor_entry;
GRANT SELECT, INSERT, DELETE ON TABLE public.vendor_entry_requests TO stall_vendor_entry;
GRANT INSERT ON TABLE public.vendor_entry_tokens TO stall_vendor_entry;
GRANT SELECT, INSERT, DELETE, UPDATE ON TABLE public.wait_list TO stall_poster;
GRANT SELECT ON TABLE public.wait_list TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_person_display_name(text, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_organization_display_name(text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_party_display_name(uuid) TO stall_poster;
GRANT ALL ON FUNCTION public.stall_payout_pack(uuid, date, date, date, date) TO stall_poster;
GRANT ALL ON FUNCTION public.stall_payout_pack(uuid, date, date, date, date) TO stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_backup;

-- Cashier-facing unique/check refusals: plain English, not constraint names.
CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_item_code() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.items AS other
        WHERE lower(other.code) = lower(NEW.code) AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That tag is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS items_refuse_duplicate_code ON public.items;
CREATE TRIGGER items_refuse_duplicate_code BEFORE INSERT OR UPDATE OF code ON public.items
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_item_code();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_item_barcode() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.barcode IS NULL OR btrim(NEW.barcode) = '' THEN
        RETURN NEW;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.items AS other
        WHERE lower(other.barcode) = lower(NEW.barcode) AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That barcode is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS items_refuse_duplicate_barcode ON public.items;
CREATE TRIGGER items_refuse_duplicate_barcode BEFORE INSERT OR UPDATE OF barcode ON public.items
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_item_barcode();

CREATE OR REPLACE FUNCTION public.stall_refuse_blank_list_name() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.name IS NULL OR btrim(NEW.name) = '' THEN
        IF TG_TABLE_NAME = 'brands' THEN
            RAISE EXCEPTION 'Enter a brand name.'
                USING ERRCODE = '23514';
        END IF;
        IF TG_TABLE_NAME = 'colors' THEN
            RAISE EXCEPTION 'Enter a color name.'
                USING ERRCODE = '23514';
        END IF;
        RAISE EXCEPTION 'Enter a name.'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS brands_refuse_blank_name ON public.brands;
CREATE TRIGGER brands_refuse_blank_name BEFORE INSERT OR UPDATE OF name ON public.brands
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_blank_list_name();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_brand_name() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.brands AS other
        WHERE lower(other.name) = lower(NEW.name) AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That name is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS brands_refuse_duplicate_name ON public.brands;
CREATE TRIGGER brands_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.brands
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_brand_name();

DROP TRIGGER IF EXISTS colors_refuse_blank_name ON public.colors;
CREATE TRIGGER colors_refuse_blank_name BEFORE INSERT OR UPDATE OF name ON public.colors
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_blank_list_name();

CREATE OR REPLACE FUNCTION public.stall_refuse_booth_overlap() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    -- Two desks assigning the same booth at once wait for each other here.
    PERFORM 1 FROM public.booths WHERE id = NEW.booth_id FOR UPDATE;
    IF NEW.cancelled_on IS NULL AND EXISTS (
        SELECT 1
        FROM public.booth_assignments AS other
        WHERE other.booth_id = NEW.booth_id
          AND other.id IS DISTINCT FROM NEW.id
          AND other.cancelled_on IS NULL
          AND daterange(other.starts_on, COALESCE(other.ends_on, 'infinity'::date), '[]')
              && daterange(NEW.starts_on, COALESCE(NEW.ends_on, 'infinity'::date), '[]')
    ) THEN
        RAISE EXCEPTION 'That booth is already taken on those dates.'
            USING ERRCODE = '23P01';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS booth_assignments_refuse_overlap ON public.booth_assignments;
CREATE TRIGGER booth_assignments_refuse_overlap BEFORE INSERT OR UPDATE ON public.booth_assignments
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_booth_overlap();

-- Proof seeds. Identity lives on the person. The vendor, wait list, and customer rows are roles.
-- display_name is the old vendors.business_name. A vendor role stays active so the extension row can exist
-- while vendors.active records standing.

CREATE OR REPLACE FUNCTION public.stall_seed_vendor(
    vendor_id uuid,
    code text,
    first text,
    last text,
    commission_bps integer DEFAULT NULL,
    tax_exempt boolean DEFAULT false,
    tax_exempt_number text DEFAULT NULL,
    email text DEFAULT NULL,
    active boolean DEFAULT true,
    email_bounced boolean DEFAULT false,
    payout_mode text DEFAULT 'pay',
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    agreement_starts_on date DEFAULT NULL,
    keep_days integer DEFAULT NULL,
    discount_by text DEFAULT 'staff',
    expiry_action text DEFAULT 'return',
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    party uuid;
BEGIN
    INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party;
    INSERT INTO public.persons (party_id, first_name, last_name, display_name, phone, email, address)
    VALUES (party, first, last, display_name, phone, email, address);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party, 'vendor', 'active');
    INSERT INTO public.vendors (
        id,
        party_id,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    ) VALUES (
        vendor_id,
        party,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    );
    RETURN party;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_wait_person(
    first text,
    last text,
    email text,
    phone text,
    party_id uuid DEFAULT NULL,
    width_ft numeric DEFAULT NULL,
    depth_ft numeric DEFAULT NULL,
    status text DEFAULT 'waiting',
    notes text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF party_id IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party_id;
    ELSE
        INSERT INTO public.parties (id) VALUES (party_id);
    END IF;
    INSERT INTO public.persons (party_id, first_name, last_name, phone, email)
    VALUES (party_id, first, last, phone, email);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party_id, 'wait_list', 'active');
    INSERT INTO public.wait_list (party_id, width_ft, depth_ft, status, notes)
    VALUES (party_id, width_ft, depth_ft, status, notes);
    RETURN party_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_customer_person(
    first text,
    last text,
    target_party uuid DEFAULT NULL,
    email text DEFAULT NULL,
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    chosen uuid := target_party;
BEGIN
    IF chosen IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO chosen;
    ELSIF NOT EXISTS (SELECT 1 FROM public.parties WHERE parties.id = chosen) THEN
        INSERT INTO public.parties (id) VALUES (chosen);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.persons AS person WHERE person.party_id = chosen)
       AND NOT EXISTS (SELECT 1 FROM public.organizations AS org WHERE org.party_id = chosen) THEN
        INSERT INTO public.persons (party_id, first_name, last_name, display_name, phone, email, address)
        VALUES (chosen, first, last, display_name, phone, email, address);
    END IF;
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (chosen, 'customer', 'active')
    ON CONFLICT (party_id, role_type) DO NOTHING;
    RETURN chosen;
END;
$$;

GRANT EXECUTE ON FUNCTION public.stall_seed_vendor(uuid, text, text, text, integer, boolean, text, text, boolean, boolean, text, text, text, date, integer, text, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_seed_wait_person(text, text, text, text, uuid, numeric, numeric, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_seed_customer_person(text, text, uuid, text, text, text, text) TO stall_poster;


-- >>> folded from 081_seed_vendor_party_id.sql
-- stall_seed_vendor parameter was named id, which clashes with RETURNING id on parties.
CREATE OR REPLACE FUNCTION public.stall_seed_vendor(
    vendor_id uuid,
    code text,
    first text,
    last text,
    commission_bps integer DEFAULT NULL,
    tax_exempt boolean DEFAULT false,
    tax_exempt_number text DEFAULT NULL,
    email text DEFAULT NULL,
    active boolean DEFAULT true,
    email_bounced boolean DEFAULT false,
    payout_mode text DEFAULT 'pay',
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    agreement_starts_on date DEFAULT NULL,
    keep_days integer DEFAULT NULL,
    discount_by text DEFAULT 'staff',
    expiry_action text DEFAULT 'return',
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    party uuid;
BEGIN
    INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party;
    INSERT INTO public.persons (party_id, first_name, last_name, display_name, phone, email, address)
    VALUES (party, first, last, display_name, phone, email, address);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party, 'vendor', 'active');
    INSERT INTO public.vendors (
        id,
        party_id,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    ) VALUES (
        vendor_id,
        party,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    );
    RETURN party;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_wait_person(
    first text,
    last text,
    email text,
    phone text,
    party_id uuid DEFAULT NULL,
    width_ft numeric DEFAULT NULL,
    depth_ft numeric DEFAULT NULL,
    status text DEFAULT 'waiting',
    notes text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF party_id IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party_id;
    ELSE
        INSERT INTO public.parties (id) VALUES (party_id);
    END IF;
    INSERT INTO public.persons (party_id, first_name, last_name, phone, email)
    VALUES (party_id, first, last, phone, email);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party_id, 'wait_list', 'active');
    INSERT INTO public.wait_list (party_id, width_ft, depth_ft, status, notes)
    VALUES (party_id, width_ft, depth_ft, status, notes);
    RETURN party_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_customer_person(
    first text,
    last text,
    target_party uuid DEFAULT NULL,
    email text DEFAULT NULL,
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    chosen uuid := target_party;
BEGIN
    IF chosen IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO chosen;
    ELSIF NOT EXISTS (SELECT 1 FROM public.parties WHERE parties.id = chosen) THEN
        INSERT INTO public.parties (id) VALUES (chosen);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.persons AS person WHERE person.party_id = chosen)
       AND NOT EXISTS (SELECT 1 FROM public.organizations AS org WHERE org.party_id = chosen) THEN
        INSERT INTO public.persons (party_id, first_name, last_name, display_name, phone, email, address)
        VALUES (chosen, first, last, display_name, phone, email, address);
    END IF;
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (chosen, 'customer', 'active')
    ON CONFLICT (party_id, role_type) DO NOTHING;
    RETURN chosen;
END;
$$;


-- >>> folded from 084_payout_pack_grants.sql
-- Recreated payout_pack / quote helpers in 080 lost poster SELECT/EXECUTE grants.
-- Consignor entry joins persons via vendors.party_id; prune needs DELETE on requests.
GRANT SELECT (id, active, party_id) ON TABLE public.vendors TO stall_vendor_entry;
GRANT SELECT (party_id, email) ON TABLE public.persons TO stall_vendor_entry;
GRANT SELECT, INSERT, DELETE ON TABLE public.vendor_entry_requests TO stall_vendor_entry;
GRANT INSERT ON TABLE public.vendor_entry_tokens TO stall_vendor_entry;

GRANT SELECT ON TABLE public.payout_pack TO stall_poster;
GRANT SELECT ON TABLE public.payout_pack TO stall_backup;
GRANT SELECT ON TABLE public.vendor_display TO stall_poster;
GRANT SELECT ON TABLE public.vendor_display TO stall_backup;
GRANT ALL ON FUNCTION public.stall_payout_pack(uuid, date, date, date, date) TO stall_poster;
GRANT ALL ON FUNCTION public.stall_payout_pack(uuid, date, date, date, date) TO stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_payout_quote(uuid, date, date, date, date) TO stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_payout_run_quote(uuid, uuid) TO stall_backup;


-- >>> folded from 085_english_unique_refusals.sql
-- Cashier-facing unique refusals: plain English (no constraint-name maps in PHP).

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_list_name() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.colors AS other
        WHERE TG_TABLE_NAME = 'colors'
          AND lower(other.name) = lower(NEW.name)
          AND other.id IS DISTINCT FROM NEW.id
    ) OR EXISTS (
        SELECT 1
        FROM public.categories AS other
        WHERE TG_TABLE_NAME = 'categories'
          AND lower(other.name) = lower(NEW.name)
          AND other.id IS DISTINCT FROM NEW.id
    ) OR EXISTS (
        SELECT 1
        FROM public.sizes AS other
        WHERE TG_TABLE_NAME = 'sizes'
          AND lower(other.name) = lower(NEW.name)
          AND other.id IS DISTINCT FROM NEW.id
    ) OR EXISTS (
        SELECT 1
        FROM public.conditions AS other
        WHERE TG_TABLE_NAME = 'conditions'
          AND lower(other.name) = lower(NEW.name)
          AND other.id IS DISTINCT FROM NEW.id
    ) OR EXISTS (
        SELECT 1
        FROM public.departments AS other
        WHERE TG_TABLE_NAME = 'departments'
          AND lower(other.name) = lower(NEW.name)
          AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That name is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS colors_refuse_duplicate_name ON public.colors;
CREATE TRIGGER colors_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.colors
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_list_name();

DROP TRIGGER IF EXISTS categories_refuse_duplicate_name ON public.categories;
CREATE TRIGGER categories_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.categories
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_list_name();

DROP TRIGGER IF EXISTS sizes_refuse_duplicate_name ON public.sizes;
CREATE TRIGGER sizes_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.sizes
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_list_name();

DROP TRIGGER IF EXISTS conditions_refuse_duplicate_name ON public.conditions;
CREATE TRIGGER conditions_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.conditions
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_list_name();

DROP TRIGGER IF EXISTS departments_refuse_duplicate_name ON public.departments;
CREATE TRIGGER departments_refuse_duplicate_name BEFORE INSERT OR UPDATE OF name ON public.departments
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_list_name();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_booth_code() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.booths AS other
        WHERE other.code = NEW.code AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That booth is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS booths_refuse_duplicate_code ON public.booths;
CREATE TRIGGER booths_refuse_duplicate_code BEFORE INSERT OR UPDATE OF code ON public.booths
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_booth_code();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_staff_username() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.staff AS other
        WHERE lower(other.username) = lower(NEW.username)
          AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That sign-in name is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS staff_refuse_duplicate_username ON public.staff;
CREATE TRIGGER staff_refuse_duplicate_username BEFORE INSERT OR UPDATE OF username ON public.staff
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_staff_username();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_assignment_rent_rate() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.assignment_rent_rates AS other
        WHERE other.assignment_id = NEW.assignment_id
          AND other.starts_on = NEW.starts_on
          AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That stay already has a rent rate on that date.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS assignment_rent_rates_refuse_duplicate_day ON public.assignment_rent_rates;
CREATE TRIGGER assignment_rent_rates_refuse_duplicate_day
    BEFORE INSERT OR UPDATE OF assignment_id, starts_on ON public.assignment_rent_rates
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_assignment_rent_rate();

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_stored_value_number() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.stored_values AS other
        WHERE other.kind = NEW.kind
          AND lower(other.number) = lower(NEW.number)
          AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That certificate number is already used.'
            USING ERRCODE = '23505';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS stored_values_refuse_duplicate_number ON public.stored_values;
CREATE TRIGGER stored_values_refuse_duplicate_number
    BEFORE INSERT OR UPDATE OF kind, number ON public.stored_values
    FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_duplicate_stored_value_number();


-- >>> folded from 087_person_place.sql
-- City / state / ZIP on the person (street stays in address).

ALTER TABLE public.persons
    ADD COLUMN IF NOT EXISTS city text,
    ADD COLUMN IF NOT EXISTS state text,
    ADD COLUMN IF NOT EXISTS postal text;

ALTER TABLE public.persons
    DROP CONSTRAINT IF EXISTS persons_city_chk,
    DROP CONSTRAINT IF EXISTS persons_state_chk,
    DROP CONSTRAINT IF EXISTS persons_postal_chk;

ALTER TABLE public.persons
    ADD CONSTRAINT persons_city_chk CHECK (
        (city IS NULL) OR ((city = btrim(city)) AND (city <> ''::text) AND (char_length(city) <= 80))
    ),
    ADD CONSTRAINT persons_state_chk CHECK (
        (state IS NULL) OR ((state = btrim(state)) AND (state <> ''::text) AND (char_length(state) <= 40))
    ),
    ADD CONSTRAINT persons_postal_chk CHECK (
        (postal IS NULL) OR ((postal = btrim(postal)) AND (postal <> ''::text) AND (char_length(postal) <= 20))
    );


-- >>> folded from 088_party_contact.sql
-- Party-owned contacts and addresses. Subtypes keep names only.

CREATE TABLE IF NOT EXISTS public.party_contacts (
    id uuid DEFAULT uuidv7() NOT NULL,
    party_id uuid NOT NULL,
    method text NOT NULL,
    label text DEFAULT 'primary'::text NOT NULL,
    value text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT party_contacts_pkey PRIMARY KEY (id),
    CONSTRAINT party_contacts_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT,
    CONSTRAINT party_contacts_method_chk CHECK ((method = ANY (ARRAY['phone'::text, 'email'::text]))),
    CONSTRAINT party_contacts_label_chk CHECK ((label = ANY (ARRAY['primary'::text, 'mobile'::text, 'home'::text, 'work'::text, 'other'::text]))),
    CONSTRAINT party_contacts_value_chk CHECK (((value = btrim(value)) AND (value <> ''::text))),
    CONSTRAINT party_contacts_phone_chk CHECK (((method <> 'phone'::text) OR (char_length(value) <= 40))),
    CONSTRAINT party_contacts_email_chk CHECK (((method <> 'email'::text) OR ((char_length(value) <= 200) AND (value ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text))))
);

CREATE UNIQUE INDEX IF NOT EXISTS party_contacts_primary_method_uidx
    ON public.party_contacts (party_id, method)
    WHERE (is_primary = true);

CREATE INDEX IF NOT EXISTS party_contacts_party_idx ON public.party_contacts USING btree (party_id);
CREATE INDEX IF NOT EXISTS party_contacts_email_lower_idx
    ON public.party_contacts USING btree (lower(value))
    WHERE (method = 'email'::text);

CREATE TABLE IF NOT EXISTS public.party_addresses (
    id uuid DEFAULT uuidv7() NOT NULL,
    party_id uuid NOT NULL,
    kind text NOT NULL,
    street text,
    street2 text,
    city text,
    state text,
    postal text,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT party_addresses_pkey PRIMARY KEY (id),
    CONSTRAINT party_addresses_party_fkey FOREIGN KEY (party_id) REFERENCES public.parties (id) ON DELETE RESTRICT,
    CONSTRAINT party_addresses_kind_chk CHECK ((kind = ANY (ARRAY['physical'::text, 'mailing'::text]))),
    CONSTRAINT party_addresses_kind_uidx UNIQUE (party_id, kind),
    CONSTRAINT party_addresses_street_chk CHECK (((street IS NULL) OR ((street = btrim(street)) AND (street <> ''::text) AND (char_length(street) <= 200)))),
    CONSTRAINT party_addresses_street2_chk CHECK (((street2 IS NULL) OR ((street2 = btrim(street2)) AND (street2 <> ''::text) AND (char_length(street2) <= 200)))),
    CONSTRAINT party_addresses_city_chk CHECK (((city IS NULL) OR ((city = btrim(city)) AND (city <> ''::text) AND (char_length(city) <= 80)))),
    CONSTRAINT party_addresses_state_chk CHECK (((state IS NULL) OR ((state = btrim(state)) AND (state <> ''::text) AND (char_length(state) <= 40)))),
    CONSTRAINT party_addresses_postal_chk CHECK (((postal IS NULL) OR ((postal = btrim(postal)) AND (postal <> ''::text) AND (char_length(postal) <= 20)))),
    CONSTRAINT party_addresses_has_line_chk CHECK (
        (street IS NOT NULL) OR (street2 IS NOT NULL) OR (city IS NOT NULL) OR (state IS NOT NULL) OR (postal IS NOT NULL)
    )
);

CREATE INDEX IF NOT EXISTS party_addresses_party_idx ON public.party_addresses USING btree (party_id);

CREATE OR REPLACE FUNCTION public.stall_party_primary_email(target_party uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    SELECT contact.value
    FROM public.party_contacts AS contact
    WHERE contact.party_id = target_party
      AND contact.method = 'email'
      AND contact.is_primary
    LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.stall_party_primary_phone(target_party uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    SELECT contact.value
    FROM public.party_contacts AS contact
    WHERE contact.party_id = target_party
      AND contact.method = 'phone'
      AND contact.is_primary
    LIMIT 1;
$$;

-- Backfill from subtypes before drop.
INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
SELECT person.party_id, 'phone', 'primary', person.phone, true
FROM public.persons AS person
WHERE person.phone IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM public.party_contacts AS contact
      WHERE contact.party_id = person.party_id AND contact.method = 'phone' AND contact.is_primary
  );

INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
SELECT person.party_id, 'email', 'primary', person.email, true
FROM public.persons AS person
WHERE person.email IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM public.party_contacts AS contact
      WHERE contact.party_id = person.party_id AND contact.method = 'email' AND contact.is_primary
  );

INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
SELECT org.party_id, 'phone', 'primary', org.phone, true
FROM public.organizations AS org
WHERE org.phone IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM public.party_contacts AS contact
      WHERE contact.party_id = org.party_id AND contact.method = 'phone' AND contact.is_primary
  );

INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
SELECT org.party_id, 'email', 'primary', org.email, true
FROM public.organizations AS org
WHERE org.email IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM public.party_contacts AS contact
      WHERE contact.party_id = org.party_id AND contact.method = 'email' AND contact.is_primary
  );

INSERT INTO public.party_addresses (party_id, kind, street, street2, city, state, postal, is_primary)
SELECT person.party_id, 'physical', person.address, NULL, person.city, person.state, person.postal, true
FROM public.persons AS person
WHERE person.address IS NOT NULL OR person.city IS NOT NULL OR person.state IS NOT NULL OR person.postal IS NOT NULL
ON CONFLICT (party_id, kind) DO NOTHING;

INSERT INTO public.party_addresses (party_id, kind, street, street2, city, state, postal, is_primary)
SELECT org.party_id, 'physical', org.address, NULL, NULL, NULL, NULL, true
FROM public.organizations AS org
WHERE org.address IS NOT NULL
ON CONFLICT (party_id, kind) DO NOTHING;

CREATE OR REPLACE FUNCTION public.stall_sync_vendor_display_name() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    party uuid;
    display text;
    mail text;
BEGIN
    IF TG_TABLE_NAME = 'vendors' THEN
        SELECT public.stall_person_display_name(person.first_name, person.last_name, person.display_name),
               public.stall_party_primary_email(NEW.party_id)
        INTO NEW.name, NEW.email
        FROM public.persons AS person
        WHERE person.party_id = NEW.party_id;
        IF NEW.name IS NULL OR NEW.name = '' THEN
            RAISE EXCEPTION 'a vendor role needs a person'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;
    IF TG_TABLE_NAME = 'persons' THEN
        UPDATE public.vendors
        SET name = public.stall_person_display_name(NEW.first_name, NEW.last_name, NEW.display_name)
        WHERE party_id = NEW.party_id;
        RETURN NEW;
    END IF;
    IF TG_TABLE_NAME = 'party_contacts' THEN
        party := COALESCE(NEW.party_id, OLD.party_id);
        IF TG_OP = 'DELETE' OR (NEW.method = 'email') OR (OLD.method = 'email') THEN
            mail := public.stall_party_primary_email(party);
            UPDATE public.vendors
            SET email = mail
            WHERE party_id = party;
        END IF;
        RETURN COALESCE(NEW, OLD);
    END IF;
    RETURN COALESCE(NEW, OLD);
END;
$$;

-- Keep persons_sync_vendor_display_name (tenant DROP TRIGGER is refused).
-- Dropping persons.email later removes that column from its UPDATE OF list.
CREATE TRIGGER party_contacts_sync_vendor_email
    AFTER INSERT OR UPDATE OR DELETE ON public.party_contacts
    FOR EACH ROW EXECUTE FUNCTION public.stall_sync_vendor_display_name();

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party_required(p_party_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    wait_email text;
    wait_phone text;
BEGIN
    wait_phone := public.stall_party_primary_phone(p_party_id);
    IF wait_phone IS NULL OR btrim(wait_phone) = '' THEN
        RAISE EXCEPTION 'Enter a phone for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    wait_email := public.stall_party_primary_email(p_party_id);
    IF wait_email IS NULL OR btrim(wait_email) = '' THEN
        RAISE EXCEPTION 'Enter an email for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('wait-list-email'), hashtext(lower(wait_email)));
    IF EXISTS (
        SELECT 1
        FROM public.wait_list AS other
        WHERE other.party_id IS DISTINCT FROM p_party_id
          AND other.status = ANY (ARRAY['waiting'::text, 'contacted'::text])
          AND lower(public.stall_party_primary_email(other.party_id)) = lower(wait_email)
    ) THEN
        RAISE EXCEPTION 'That email is already on the wait list.'
            USING ERRCODE = '23505';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party(p_party_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.wait_list AS entry
        WHERE entry.party_id = p_party_id
          AND entry.status = ANY (ARRAY['waiting'::text, 'contacted'::text])
    ) THEN
        RETURN;
    END IF;
    PERFORM public.stall_assert_wait_list_party_required(p_party_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_open_email() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.status NOT IN ('waiting', 'contacted') THEN
        RETURN NEW;
    END IF;
    -- BEFORE INSERT the new row is not visible; require contacts for NEW.party_id.
    PERFORM public.stall_assert_wait_list_party_required(NEW.party_id);
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party_contacts() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    PERFORM public.stall_assert_wait_list_party(COALESCE(NEW.party_id, OLD.party_id));
    RETURN NULL;
END;
$$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger AS trig
        JOIN pg_class AS rel ON rel.oid = trig.tgrelid
        JOIN pg_namespace AS nsp ON nsp.oid = rel.relnamespace
        WHERE nsp.nspname = current_schema()
          AND rel.relname = 'party_contacts'
          AND trig.tgname = 'party_contacts_wait_list_assert'
    ) THEN
        CREATE CONSTRAINT TRIGGER party_contacts_wait_list_assert
            AFTER INSERT OR UPDATE OR DELETE ON public.party_contacts
            DEFERRABLE INITIALLY DEFERRED
            FOR EACH ROW
            EXECUTE FUNCTION public.stall_assert_wait_list_party_contacts();
        ALTER TABLE public.party_contacts ENABLE ALWAYS TRIGGER party_contacts_wait_list_assert;
    END IF;
END;
$$;

DROP VIEW IF EXISTS public.vendor_display;
CREATE VIEW public.vendor_display AS
 SELECT vendor.id AS vendor_id,
    vendor.party_id,
    vendor.code,
    vendor.name,
    person.first_name,
    person.last_name,
    person.display_name AS business_name,
    public.stall_party_primary_phone(vendor.party_id) AS phone,
    public.stall_party_primary_email(vendor.party_id) AS email,
    (
        SELECT addr.street
        FROM public.party_addresses AS addr
        WHERE addr.party_id = vendor.party_id AND addr.kind = 'physical'
        LIMIT 1
    ) AS address,
    (
        SELECT addr.city
        FROM public.party_addresses AS addr
        WHERE addr.party_id = vendor.party_id AND addr.kind = 'physical'
        LIMIT 1
    ) AS city,
    (
        SELECT addr.state
        FROM public.party_addresses AS addr
        WHERE addr.party_id = vendor.party_id AND addr.kind = 'physical'
        LIMIT 1
    ) AS state,
    (
        SELECT addr.postal
        FROM public.party_addresses AS addr
        WHERE addr.party_id = vendor.party_id AND addr.kind = 'physical'
        LIMIT 1
    ) AS postal,
    vendor.active,
    vendor.email_bounced,
    vendor.commission_bps,
    vendor.agreement_starts_on,
    vendor.agreement_ends_on,
    vendor.tax_id,
    vendor.notes,
    vendor.tax_exempt,
    vendor.tax_exempt_number,
    vendor.payout_mode,
    vendor.discount_by,
    vendor.keep_days,
    vendor.expiry_action
   FROM (public.vendors vendor
     JOIN public.persons person ON ((person.party_id = vendor.party_id)));

GRANT SELECT ON TABLE public.vendor_display TO stall_poster;
GRANT SELECT ON TABLE public.vendor_display TO stall_backup;

CREATE OR REPLACE FUNCTION public.stall_seed_vendor(
    vendor_id uuid,
    code text,
    first text,
    last text,
    commission_bps integer DEFAULT NULL,
    tax_exempt boolean DEFAULT false,
    tax_exempt_number text DEFAULT NULL,
    email text DEFAULT NULL,
    active boolean DEFAULT true,
    email_bounced boolean DEFAULT false,
    payout_mode text DEFAULT 'pay',
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    agreement_starts_on date DEFAULT NULL,
    keep_days integer DEFAULT NULL,
    discount_by text DEFAULT 'staff',
    expiry_action text DEFAULT 'return',
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    party uuid;
BEGIN
    INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party;
    INSERT INTO public.persons (party_id, first_name, last_name, display_name)
    VALUES (party, first, last, display_name);
    IF phone IS NOT NULL AND btrim(phone) <> '' THEN
        INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
        VALUES (party, 'phone', 'primary', btrim(phone), true);
    END IF;
    IF email IS NOT NULL AND btrim(email) <> '' THEN
        INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
        VALUES (party, 'email', 'primary', btrim(email), true);
    END IF;
    IF address IS NOT NULL AND btrim(address) <> '' THEN
        INSERT INTO public.party_addresses (party_id, kind, street, is_primary)
        VALUES (party, 'physical', btrim(address), true);
    END IF;
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party, 'vendor', 'active');
    INSERT INTO public.vendors (
        id,
        party_id,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    ) VALUES (
        vendor_id,
        party,
        code,
        active,
        commission_bps,
        tax_exempt,
        tax_exempt_number,
        email_bounced,
        payout_mode,
        agreement_starts_on,
        keep_days,
        discount_by,
        expiry_action
    );
    RETURN party;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_wait_person(
    first text,
    last text,
    email text,
    phone text,
    party_id uuid DEFAULT NULL,
    width_ft numeric DEFAULT NULL,
    depth_ft numeric DEFAULT NULL,
    status text DEFAULT 'waiting',
    notes text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF phone IS NULL OR phone = '' THEN
        RAISE EXCEPTION 'Enter a phone for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    IF email IS NULL OR email = '' THEN
        RAISE EXCEPTION 'Enter an email for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    IF party_id IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party_id;
    ELSE
        INSERT INTO public.parties (id) VALUES (party_id);
    END IF;
    INSERT INTO public.persons (party_id, first_name, last_name)
    VALUES (party_id, first, last);
    INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
    VALUES (party_id, 'phone', 'primary', phone, true);
    INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
    VALUES (party_id, 'email', 'primary', email, true);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party_id, 'wait_list', 'active');
    INSERT INTO public.wait_list (party_id, width_ft, depth_ft, status, notes)
    VALUES (party_id, width_ft, depth_ft, status, notes);
    RETURN party_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_customer_person(
    first text,
    last text,
    target_party uuid DEFAULT NULL,
    email text DEFAULT NULL,
    phone text DEFAULT NULL,
    address text DEFAULT NULL,
    display_name text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    chosen uuid := target_party;
BEGIN
    IF chosen IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO chosen;
    ELSIF NOT EXISTS (SELECT 1 FROM public.parties WHERE parties.id = chosen) THEN
        INSERT INTO public.parties (id) VALUES (chosen);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.persons AS person WHERE person.party_id = chosen)
       AND NOT EXISTS (SELECT 1 FROM public.organizations AS org WHERE org.party_id = chosen) THEN
        INSERT INTO public.persons (party_id, first_name, last_name, display_name)
        VALUES (chosen, first, last, display_name);
        IF phone IS NOT NULL AND btrim(phone) <> '' THEN
            INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
            VALUES (chosen, 'phone', 'primary', btrim(phone), true);
        END IF;
        IF email IS NOT NULL AND btrim(email) <> '' THEN
            INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
            VALUES (chosen, 'email', 'primary', btrim(email), true);
        END IF;
        IF address IS NOT NULL AND btrim(address) <> '' THEN
            INSERT INTO public.party_addresses (party_id, kind, street, is_primary)
            VALUES (chosen, 'physical', btrim(address), true);
        END IF;
    END IF;
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (chosen, 'customer', 'active')
    ON CONFLICT (party_id, role_type) DO NOTHING;
    RETURN chosen;
END;
$$;

CREATE TRIGGER party_contacts_no_truncate BEFORE TRUNCATE ON public.party_contacts
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.party_contacts ENABLE ALWAYS TRIGGER party_contacts_no_truncate;

CREATE TRIGGER party_addresses_no_truncate BEFORE TRUNCATE ON public.party_addresses
    FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.party_addresses ENABLE ALWAYS TRIGGER party_addresses_no_truncate;

REVOKE SELECT (party_id, email) ON TABLE public.persons FROM stall_vendor_entry;
GRANT SELECT (party_id, method, value, is_primary) ON TABLE public.party_contacts TO stall_vendor_entry;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.party_contacts TO stall_poster;
GRANT SELECT ON TABLE public.party_contacts TO stall_backup;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.party_addresses TO stall_poster;
GRANT SELECT ON TABLE public.party_addresses TO stall_backup;
GRANT EXECUTE ON FUNCTION public.stall_party_primary_email(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_party_primary_email(uuid) TO stall_vendor_entry;
GRANT EXECUTE ON FUNCTION public.stall_party_primary_phone(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_seed_vendor(uuid, text, text, text, integer, boolean, text, text, boolean, boolean, text, text, text, date, integer, text, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_seed_wait_person(text, text, text, text, uuid, numeric, numeric, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_seed_customer_person(text, text, uuid, text, text, text, text) TO stall_poster;

ALTER TABLE public.persons DROP COLUMN IF EXISTS phone;
-- CASCADE removes persons_sync_vendor_display_name (UPDATE OF email); recreate without email.
ALTER TABLE public.persons DROP COLUMN IF EXISTS email CASCADE;
CREATE TRIGGER persons_sync_vendor_display_name
    AFTER INSERT OR UPDATE OF first_name, last_name, display_name ON public.persons
    FOR EACH ROW EXECUTE FUNCTION public.stall_sync_vendor_display_name();
ALTER TABLE public.persons DROP COLUMN IF EXISTS address;
ALTER TABLE public.persons DROP COLUMN IF EXISTS city;
ALTER TABLE public.persons DROP COLUMN IF EXISTS state;
ALTER TABLE public.persons DROP COLUMN IF EXISTS postal;

ALTER TABLE public.organizations DROP COLUMN IF EXISTS phone;
ALTER TABLE public.organizations DROP COLUMN IF EXISTS email;
ALTER TABLE public.organizations DROP COLUMN IF EXISTS address;


-- >>> folded from 089_wait_list_contact_assert.sql
-- Folded wait-list contact assert (was 082/083/089–091). Idempotent for stamped 088 malls.

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party_required(p_party_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    wait_email text;
    wait_phone text;
BEGIN
    wait_phone := public.stall_party_primary_phone(p_party_id);
    IF wait_phone IS NULL OR btrim(wait_phone) = '' THEN
        RAISE EXCEPTION 'Enter a phone for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    wait_email := public.stall_party_primary_email(p_party_id);
    IF wait_email IS NULL OR btrim(wait_email) = '' THEN
        RAISE EXCEPTION 'Enter an email for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('wait-list-email'), hashtext(lower(wait_email)));
    IF EXISTS (
        SELECT 1
        FROM public.wait_list AS other
        WHERE other.party_id IS DISTINCT FROM p_party_id
          AND other.status = ANY (ARRAY['waiting'::text, 'contacted'::text])
          AND lower(public.stall_party_primary_email(other.party_id)) = lower(wait_email)
    ) THEN
        RAISE EXCEPTION 'That email is already on the wait list.'
            USING ERRCODE = '23505';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party(p_party_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.wait_list AS entry
        WHERE entry.party_id = p_party_id
          AND entry.status = ANY (ARRAY['waiting'::text, 'contacted'::text])
    ) THEN
        RETURN;
    END IF;
    PERFORM public.stall_assert_wait_list_party_required(p_party_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_open_email() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.status NOT IN ('waiting', 'contacted') THEN
        RETURN NEW;
    END IF;
    PERFORM public.stall_assert_wait_list_party_required(NEW.party_id);
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_assert_wait_list_party_contacts() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    PERFORM public.stall_assert_wait_list_party(COALESCE(NEW.party_id, OLD.party_id));
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_seed_wait_person(
    first text,
    last text,
    email text,
    phone text,
    party_id uuid DEFAULT NULL,
    width_ft numeric DEFAULT NULL,
    depth_ft numeric DEFAULT NULL,
    status text DEFAULT 'waiting',
    notes text DEFAULT NULL
) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF phone IS NULL OR phone = '' THEN
        RAISE EXCEPTION 'Enter a phone for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    IF email IS NULL OR email = '' THEN
        RAISE EXCEPTION 'Enter an email for the wait list.'
            USING ERRCODE = '23514';
    END IF;
    IF party_id IS NULL THEN
        INSERT INTO public.parties DEFAULT VALUES RETURNING parties.id INTO party_id;
    ELSE
        INSERT INTO public.parties (id) VALUES (party_id);
    END IF;
    INSERT INTO public.persons (party_id, first_name, last_name)
    VALUES (party_id, first, last);
    INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
    VALUES (party_id, 'phone', 'primary', phone, true);
    INSERT INTO public.party_contacts (party_id, method, label, value, is_primary)
    VALUES (party_id, 'email', 'primary', email, true);
    INSERT INTO public.party_roles (party_id, role_type, status)
    VALUES (party_id, 'wait_list', 'active');
    INSERT INTO public.wait_list (party_id, width_ft, depth_ft, status, notes)
    VALUES (party_id, width_ft, depth_ft, status, notes);
    RETURN party_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.stall_seed_wait_person(text, text, text, text, uuid, numeric, numeric, text, text) TO stall_poster;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger AS trig
        JOIN pg_class AS rel ON rel.oid = trig.tgrelid
        JOIN pg_namespace AS nsp ON nsp.oid = rel.relnamespace
        WHERE nsp.nspname = current_schema()
          AND rel.relname = 'party_contacts'
          AND trig.tgname = 'party_contacts_wait_list_assert'
    ) THEN
        CREATE CONSTRAINT TRIGGER party_contacts_wait_list_assert
            AFTER INSERT OR UPDATE OR DELETE ON public.party_contacts
            DEFERRABLE INITIALLY DEFERRED
            FOR EACH ROW
            EXECUTE FUNCTION public.stall_assert_wait_list_party_contacts();
        ALTER TABLE public.party_contacts ENABLE ALWAYS TRIGGER party_contacts_wait_list_assert;
    END IF;
END;
$$;


-- >>> folded from 090_item_tax_exempt.sql
-- Item tax exempt: a piece marked exempt posts with no sales tax.
-- Vendor resale and ticket waiver still zero tax. Existing items stay taxable.
-- stall_assert_sale_shape is a sale_lines_append_only guard and cannot be replaced.
-- A BEFORE ROW trigger named earlier than sale_lines_append_only sets
-- stall.line_tax_exempt so stall_tax_minor returns 0 for that line.

ALTER TABLE public.items
    ADD COLUMN tax_exempt boolean DEFAULT false NOT NULL;

CREATE FUNCTION public.stall_item_tax_exempt(p_item_id uuid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $fn$
    SELECT COALESCE(item.tax_exempt, false) OR COALESCE(vendor.tax_exempt, false)
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE item.id = p_item_id
$fn$;

GRANT ALL ON FUNCTION public.stall_item_tax_exempt(uuid) TO stall_poster;

CREATE OR REPLACE FUNCTION public.stall_tax_minor(net bigint, tax_bps bigint) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $fn$
    SELECT CASE
        WHEN current_setting('stall.line_tax_exempt', true) = '1' THEN 0
        ELSE (net * tax_bps + 50000) / 100000
    END;
$fn$;

CREATE FUNCTION public.stall_apply_item_tax_exempt() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $fn$
DECLARE
    waiver boolean := false;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    IF TG_OP <> 'INSERT' THEN
        RETURN NEW;
    END IF;
    SELECT ticket.tax_waiver_reason IS NOT NULL
    INTO waiver
    FROM public.tickets AS ticket
    JOIN public.ticket_lines AS line ON line.ticket_id = ticket.id
    WHERE line.item_id = NEW.item_id
      AND ticket.status = 'open';
    IF NOT FOUND THEN
        waiver := false;
    END IF;
    IF waiver OR COALESCE(public.stall_item_tax_exempt(NEW.item_id), false) THEN
        PERFORM set_config('stall.line_tax_exempt', '1', true);
    ELSE
        PERFORM set_config('stall.line_tax_exempt', '0', true);
    END IF;
    RETURN NEW;
END;
$fn$;

CREATE TRIGGER sale_lines_aa_item_tax
    BEFORE INSERT OR DELETE OR UPDATE ON public.sale_lines
    FOR EACH ROW EXECUTE FUNCTION public.stall_apply_item_tax_exempt();

GRANT ALL ON FUNCTION public.stall_apply_item_tax_exempt() TO stall_poster;

CREATE OR REPLACE FUNCTION public.stall_mint_register_snaps(
    p_session_id uuid,
    p_ticket_id uuid
) RETURNS SETOF text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    business date;
    waiver text;
    ticket_line RECORD;
    snap_key text;
    line_tax bigint;
    line_discount bigint;
    line_store bigint;
    line_count integer;
    waiting_count integer;
    mismatch boolean;
BEGIN
    IF p_session_id IS NULL OR p_ticket_id IS NULL THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = p_session_id
          AND session.closed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'a register session is required'
            USING ERRCODE = '23514';
    END IF;

    SELECT ticket.tax_waiver_reason
    INTO waiver
    FROM public.tickets AS ticket
    WHERE ticket.id = p_ticket_id
      AND ticket.session_id = p_session_id
      AND ticket.status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT count(*)::integer INTO line_count
    FROM public.ticket_lines AS tl
    WHERE tl.ticket_id = p_ticket_id;

    IF line_count < 1 THEN
        RAISE EXCEPTION 'there is no open ticket'
            USING ERRCODE = '23514';
    END IF;

    SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date
    INTO business
    FROM public.mall AS mall;

    SELECT count(*)::integer INTO waiting_count
    FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    -- The snaps stand while they still say what the register quotes now.
    mismatch := waiting_count IS DISTINCT FROM line_count
        OR EXISTS (
            SELECT 1
            FROM public.stall_ticket_quote(p_ticket_id) AS quote
            WHERE NOT EXISTS (
                  SELECT 1
                  FROM public.register_snaps AS snap
                  WHERE snap.ticket_id = p_ticket_id
                    AND snap.status = 'waiting'
                    AND snap.line_no = quote.line_no
                    AND snap.item_id = quote.item_id
                    AND snap.price_minor = quote.price_minor
                    AND snap.quantity = quote.quantity
                    AND snap.tax_waiver_reason IS NOT DISTINCT FROM waiver
                    AND snap.discount_minor = quote.discount_minor
                    AND snap.store_discount_minor = quote.store_discount_minor
                    AND snap.tax_minor = quote.tax_minor
              )
        );

    IF NOT mismatch THEN
        RETURN QUERY
        SELECT snap.posting_key
        FROM public.register_snaps AS snap
        WHERE snap.ticket_id = p_ticket_id
          AND snap.status = 'waiting'
        ORDER BY snap.line_no;
        RETURN;
    END IF;

    DELETE FROM public.register_snaps AS snap
    WHERE snap.ticket_id = p_ticket_id
      AND snap.status = 'waiting';

    FOR ticket_line IN
        SELECT quote.line_no,
               quote.item_id,
               quote.price_minor,
               quote.quantity,
               quote.discount_minor,
               quote.store_discount_minor,
               quote.tax_minor
        FROM public.stall_ticket_quote(p_ticket_id) AS quote
        ORDER BY quote.line_no
    LOOP
        line_discount := ticket_line.discount_minor;
        line_store := ticket_line.store_discount_minor;
        IF line_discount + line_store > ticket_line.price_minor * ticket_line.quantity THEN
            RAISE EXCEPTION 'a sale discount does not match the ticket'
                USING ERRCODE = '23514';
        END IF;
        line_tax := ticket_line.tax_minor;

        snap_key := uuidv7()::text;
        INSERT INTO public.register_snaps (
            posting_key,
            session_id,
            business_date,
            item_id,
            price_minor,
            tax_minor,
            commission_minor,
            commission_bps,
            tax_bps,
            quantity,
            ticket_id,
            line_no,
            tax_waiver_reason,
            discount_minor,
            store_discount_minor
        ) VALUES (
            snap_key,
            p_session_id,
            business,
            ticket_line.item_id,
            ticket_line.price_minor,
            line_tax,
            0,
            0,
            0,
            ticket_line.quantity,
            p_ticket_id,
            ticket_line.line_no,
            waiver,
            line_discount,
            line_store
        );
        RETURN NEXT snap_key;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_sync_snap(snap_key text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    snap public.register_snaps%ROWTYPE;
    on_hand integer;
    vendor uuid;
    vendor_exempt boolean;
    cash_id uuid;
    commission_id uuid;
    payable_id uuid;
    tax_id uuid;
    promo_id uuid;
    posted_id uuid;
    payable bigint;
    posted_no bigint;
    book uuid;
    period uuid;
    commission_bps integer;
    commission_minor bigint;
    tax_expected bigint;
    mall_tax integer;
    net bigint;
    line_no integer := 1;
BEGIN
    SELECT * INTO snap
    FROM public.register_snaps AS row
    WHERE row.posting_key = snap_key
    FOR UPDATE;

    IF snap.id IS NULL THEN
        RAISE EXCEPTION 'that snap is not on this register'
            USING ERRCODE = '23514';
    END IF;

    IF snap.status = 'posted' AND snap.journal_no IS NOT NULL THEN
        RETURN snap.journal_no;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.register_sessions AS session
        WHERE session.id = snap.session_id
          AND session.closed_at IS NULL
    ) THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a register session is required'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.journals AS journal WHERE journal.posting_key = snap.posting_key
    ) THEN
        SELECT journal.id, journal.journal_no
        INTO posted_id, posted_no
        FROM public.journals AS journal
        WHERE journal.posting_key = snap.posting_key;
        UPDATE public.register_snaps
        SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
        WHERE id = snap.id;
        RETURN posted_no;
    END IF;

    SELECT role.account_id INTO cash_id FROM public.chart_roles AS role WHERE role.role = 'cash';
    SELECT role.account_id INTO commission_id FROM public.chart_roles AS role WHERE role.role = 'commission_revenue';
    SELECT role.account_id INTO payable_id FROM public.chart_roles AS role WHERE role.role = 'vendor_payable';
    SELECT role.account_id INTO tax_id FROM public.chart_roles AS role WHERE role.role = 'sales_tax_payable';
    SELECT role.account_id INTO promo_id FROM public.chart_roles AS role WHERE role.role = 'promotion_expense';
    SELECT id INTO book FROM public.ledger_books WHERE is_default;
    SELECT open_period.id INTO period
    FROM public.accounting_periods AS open_period
    WHERE open_period.book_id = book
      AND open_period.starts_on <= snap.business_date
      AND open_period.ends_on >= snap.business_date
      AND open_period.status = 'open';

    IF period IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a closed period refuses a new journal'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    SELECT item.quantity, item.vendor_id, public.stall_item_tax_exempt(item.id)
    INTO on_hand, vendor, vendor_exempt
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE item.id = snap.item_id
      AND item.placement = 'consigned'
    FOR UPDATE OF item;

    IF vendor IS NULL THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'a sale line needs an item'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    IF on_hand < snap.quantity THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = 'there are not enough on hand'
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    net := snap.price_minor * snap.quantity - snap.discount_minor - snap.store_discount_minor;
    commission_bps := public.stall_commission_for(snap.item_id, snap.price_minor, snap.business_date);
    commission_minor := public.stall_half_up(
        snap.price_minor * snap.quantity - snap.discount_minor,
        commission_bps
    );
    SELECT mall.tax_bps INTO mall_tax FROM public.mall AS mall;
    IF snap.tax_waiver_reason IS NOT NULL OR vendor_exempt THEN
        tax_expected := 0;
    ELSE
        tax_expected := public.stall_tax_minor(net, mall_tax);
    END IF;

    IF snap.tax_minor IS DISTINCT FROM tax_expected THEN
        UPDATE public.register_snaps
        SET status = 'refused',
            refusal = 'a sale tax does not match the mall rate',
            tax_expected_minor = tax_expected,
            tax_variance_minor = snap.tax_minor - tax_expected
        WHERE id = snap.id;
        RETURN NULL;
    END IF;

    UPDATE public.register_snaps
    SET tax_expected_minor = tax_expected,
        tax_variance_minor = 0
    WHERE id = snap.id;

    payable := snap.price_minor * snap.quantity - snap.discount_minor - commission_minor;
    posted_id := uuidv7();

    BEGIN
        INSERT INTO public.journals (
            id, book_id, posting_key, posting_date, occurred_at, period_id,
            currency, source_type, source_reference, description, debit_total_minor, credit_total_minor
        ) VALUES (
            posted_id, book, snap.posting_key, snap.business_date, clock_timestamp(), period,
            'USD', 'sale', snap.posting_key, 'Snapped sale',
            net + snap.tax_minor + snap.store_discount_minor,
            net + snap.tax_minor + snap.store_discount_minor
        );
        INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
        VALUES (posted_id, book, line_no, cash_id, net + snap.tax_minor, 0);
        line_no := line_no + 1;
        IF snap.store_discount_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, promo_id, snap.store_discount_minor, 0);
            line_no := line_no + 1;
        END IF;
        IF commission_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, commission_id, 0, commission_minor);
            line_no := line_no + 1;
        END IF;
        IF payable > 0 THEN
            INSERT INTO public.journal_lines (
                journal_id, book_id, line_no, account_id, debit_minor, credit_minor, subledger_type, subledger_ref
            ) VALUES (
                posted_id, book, line_no, payable_id, 0, payable, 'vendor', vendor::text
            );
            line_no := line_no + 1;
        END IF;
        IF snap.tax_minor > 0 THEN
            INSERT INTO public.journal_lines (journal_id, book_id, line_no, account_id, debit_minor, credit_minor)
            VALUES (posted_id, book, line_no, tax_id, 0, snap.tax_minor);
        END IF;
        INSERT INTO public.sale_lines (
            journal_id, line_no, item_id, price_minor, quantity, commission_minor, tax_minor,
            discount_minor, store_discount_minor
        ) VALUES (
            posted_id, 1, snap.item_id, snap.price_minor, snap.quantity, commission_minor, snap.tax_minor,
            snap.discount_minor, snap.store_discount_minor
        );
        INSERT INTO public.register_session_posts (session_id, journal_id)
        VALUES (snap.session_id, posted_id);
        IF snap.ticket_id IS NOT NULL THEN
            DELETE FROM public.ticket_lines AS tl
            WHERE tl.ticket_id = snap.ticket_id
              AND tl.item_id = snap.item_id
              AND (snap.line_no IS NULL OR tl.line_no = snap.line_no);
            DELETE FROM public.tickets AS ticket
            WHERE ticket.id = snap.ticket_id
              AND ticket.status = 'open'
              AND NOT EXISTS (
                  SELECT 1 FROM public.ticket_lines AS left_line WHERE left_line.ticket_id = ticket.id
              );
        END IF;
        SET CONSTRAINTS ALL IMMEDIATE;
        SELECT journal.journal_no INTO posted_no FROM public.journals AS journal WHERE journal.id = posted_id;
    EXCEPTION WHEN OTHERS THEN
        UPDATE public.register_snaps
        SET status = 'refused', refusal = SQLERRM
        WHERE id = snap.id;
        RETURN NULL;
    END;

    SET CONSTRAINTS ALL DEFERRED;

    UPDATE public.register_snaps
    SET status = 'posted', journal_id = posted_id, journal_no = posted_no, refusal = NULL
    WHERE id = snap.id;

    RETURN posted_no;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_sales_tax_sheet(starts_on date, ends_on date) RETURNS TABLE(section text, label text, sale_count bigint, items_sold bigint, subtotal_minor bigint, discount_minor bigint, tax_minor bigint, total_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH sale AS (
        SELECT
            journal.id,
            sale_line.quantity,
            sale_line.price_minor * sale_line.quantity AS gross_minor,
            sale_line.discount_minor + sale_line.store_discount_minor AS discount_minor,
            sale_line.tax_minor,
            CASE
                WHEN ticket.tax_waiver_reason IS NOT NULL THEN ticket.tax_waiver_reason
                WHEN vendor.tax_exempt THEN 'vendor resale'
                WHEN item.tax_exempt THEN 'item exempt'
                ELSE ''
            END AS exempt_reason,
            CASE
                WHEN (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) > 0
                    THEN (
                        (sale_line.tax_minor * 100000)
                        + ((sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) / 2)
                    ) / (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor)
                ELSE 0
            END AS rate_bps
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.tickets AS ticket ON ticket.posted_journal_id = journal.id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    returned AS (
        SELECT
            item_return.quantity,
            item_return.price_minor * item_return.quantity AS gross_minor,
            item_return.discount_minor + item_return.store_discount_minor AS discount_minor,
            item_return.tax_minor
        FROM public.item_returns AS item_return
        JOIN public.journals AS journal ON journal.id = item_return.journal_id
        WHERE journal.source_type = 'item_return'
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    )
    SELECT 'taxable', 'Taxable sales', count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason = ''
    UNION ALL
    SELECT 'exempt', sale.exempt_reason, count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason <> ''
    GROUP BY sale.exempt_reason
    UNION ALL
    SELECT 'return', 'Returns', count(*)::bigint, COALESCE(sum(returned.quantity), 0)::bigint,
           (-COALESCE(sum(returned.gross_minor), 0))::bigint, (-COALESCE(sum(returned.discount_minor), 0))::bigint,
           (-COALESCE(sum(returned.tax_minor), 0))::bigint,
           (-COALESCE(sum(returned.gross_minor - returned.discount_minor + returned.tax_minor), 0))::bigint
    FROM returned
    UNION ALL
    SELECT 'void', 'Voids', count(DISTINCT journal.id)::bigint, 0,
           0, 0,
           (-COALESCE(sum(line.debit_minor - line.credit_minor), 0))::bigint,
           (-COALESCE(sum(line.debit_minor - line.credit_minor), 0))::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.source_type = 'sale'
      AND journal.is_reversal
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'rate', sale.rate_bps::text, count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor), 0)::bigint, 0,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason = ''
    GROUP BY sale.rate_bps
    UNION ALL
    SELECT 'nontaxable', 'Booth rent collected', count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE journal.source_type = 'rent_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'nontaxable', kind.label, count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM (VALUES
        ('gift_certificate_issue', 'gift_certificate', 'Gift certificates issued'),
        ('gift_card_issue', 'gift_card', 'Gift cards issued'),
        ('store_credit_issue', 'store_credit', 'Store credit issued')
    ) AS kind(source_type, role_name, label)
    JOIN public.journals AS journal ON journal.source_type = kind.source_type
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = kind.role_name
    WHERE journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND NOT journal.is_reversal
    GROUP BY kind.label
    UNION ALL
    SELECT 'liability', 'Opening', 0, 0, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.posting_date < starts_on
    UNION ALL
    SELECT 'liability', 'Collected', 0, 0, 0, 0, public.stall_sales_tax_collected(starts_on, ends_on), 0
    UNION ALL
    SELECT 'liability', 'Paid', 0, 0, 0, 0,
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint, 0
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.source_type = 'tax_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'liability', 'Closing', 0, 0, 0, 0,
           (
               COALESCE((
                   SELECT sum(line.credit_minor - line.debit_minor)
                   FROM public.journal_lines AS line
                   JOIN public.journals AS journal ON journal.id = line.journal_id
                   JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
                   WHERE journal.posting_date <= ends_on
               ), 0)
           )::bigint,
           0;
$$;


-- >>> folded from 091_item_duplicate_sqlstate.sql
-- Duplicate tag, barcode, and certificate refusals keep the cashier sentence
-- and use a dedicated SQLSTATE so the app retries on the code, not the text.
-- P1001 tag, P1002 barcode, P1003 stored-value number.

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_item_code() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.items AS other
        WHERE lower(other.code) = lower(NEW.code) AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That tag is already used.'
            USING ERRCODE = 'P1001';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_item_barcode() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF NEW.barcode IS NULL OR btrim(NEW.barcode) = '' THEN
        RETURN NEW;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.items AS other
        WHERE lower(other.barcode) = lower(NEW.barcode) AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That barcode is already used.'
            USING ERRCODE = 'P1002';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.stall_refuse_duplicate_stored_value_number() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.stored_values AS other
        WHERE other.kind = NEW.kind
          AND lower(other.number) = lower(NEW.number)
          AND other.id IS DISTINCT FROM NEW.id
    ) THEN
        RAISE EXCEPTION 'That certificate number is already used.'
            USING ERRCODE = 'P1003';
    END IF;
    RETURN NEW;
END;
$$;


-- >>> folded from 092_item_buy_expired.sql
-- A store purchase buys only a consigned piece whose expire date is already past
-- in the mall time zone. The typed amount stays the cost. A piece that expires
-- today is still on the floor. Return and donate already use the same day test.

CREATE OR REPLACE FUNCTION public.stall_apply_item_buy() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    expense bigint;
    payable bigint;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.journals
        WHERE id = NEW.journal_id AND source_type = 'store_purchase' AND is_reversal = false
    ) THEN
        RAISE EXCEPTION 'a buy belongs on a store purchase'
            USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(sum(line.debit_minor), 0)
    INTO expense
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id AND role.role = 'store_purchases' AND line.debit_minor > 0;
    SELECT COALESCE(sum(line.credit_minor), 0)
    INTO payable
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.journal_id
      AND role.role = 'vendor_payable'
      AND line.credit_minor > 0
      AND line.subledger_type = 'vendor'
      AND line.subledger_ref = NEW.vendor_id::text;
    IF expense <> NEW.amount_minor OR payable <> NEW.amount_minor THEN
        RAISE EXCEPTION 'a buy pays the consignor'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.sale_lines WHERE item_id = NEW.item_id) THEN
        RAISE EXCEPTION 'a sold piece cannot be bought'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.items
        WHERE id = NEW.item_id
          AND placement = 'consigned'
          AND quantity > 0
          AND expires_on IS NOT NULL
          AND expires_on < (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall)
    ) THEN
        RAISE EXCEPTION 'only an expired consigned piece can be bought'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.items
    SET placement = 'store',
        vendor_id = NULL,
        expires_on = NULL,
        commission_bps = NULL,
        cost_minor = NEW.amount_minor
    WHERE id = NEW.item_id
      AND placement = 'consigned'
      AND vendor_id = NEW.vendor_id
      AND quantity > 0;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'a buy takes a consigned piece'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;


-- >>> folded from 093_backup_readonly.sql
-- stall_backup reads tenant tables. It does not execute tenant functions.
-- PUBLIC execute is revoked in this schema. Later functions in this schema
-- must GRANT EXECUTE to stall_poster (and to stall_vendor / stall_vendor_entry
-- only when that role calls them). The migrator role's default privileges
-- no longer hand EXECUTE to PUBLIC.

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM stall_backup;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_vendor_prefer(text) TO stall_vendor;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open(text) TO stall_vendor_entry;

GRANT EXECUTE ON FUNCTION public.stall_party_primary_email(uuid) TO stall_vendor_entry;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;


-- >>> folded from 095_vendor_portal.sql
-- Vendor portal and vendor inventory are store switches.
-- Portal on keeps the check, sales, and deals a vendor already sees.
-- Inventory starts off. The owner turns it on before a vendor can add,
-- edit, delete, or print labels.

ALTER TABLE public.mall
    ADD COLUMN vendor_portal_enabled boolean DEFAULT true NOT NULL,
    ADD COLUMN vendor_inventory_enabled boolean DEFAULT false NOT NULL;


-- >>> folded from 096_vendor_weekly_mail.sql
-- The Sunday vendor letter is a store switch. It starts off.
-- Sale-day notices and the rent reminder are separate and stay on.

ALTER TABLE public.mall
    ADD COLUMN vendor_weekly_mail_enabled boolean DEFAULT false NOT NULL;


-- >>> folded from 097_catalog_active.sql
-- A brand, color, category, size, condition, or department can be hidden
-- from the next item without taking the name off items that already use it.

ALTER TABLE public.brands
    ADD COLUMN active boolean DEFAULT true NOT NULL;

ALTER TABLE public.categories
    ADD COLUMN active boolean DEFAULT true NOT NULL;

ALTER TABLE public.colors
    ADD COLUMN active boolean DEFAULT true NOT NULL;

ALTER TABLE public.sizes
    ADD COLUMN active boolean DEFAULT true NOT NULL;

ALTER TABLE public.conditions
    ADD COLUMN active boolean DEFAULT true NOT NULL;

ALTER TABLE public.departments
    ADD COLUMN active boolean DEFAULT true NOT NULL;


-- >>> folded from 098_booth_active.sql
-- A booth can be hidden from the default list, the assignment choices,
-- and the map without deleting it. A current or scheduled assignment
-- still refuses Inactive.

ALTER TABLE public.booths
    ADD COLUMN active boolean DEFAULT true NOT NULL;


-- >>> folded from 099_vendor_delete.sql
-- An owner can delete a vendor that no journal line names.
-- vendors_referenced_no_delete still refuses a vendor on a posted line.

GRANT DELETE ON TABLE public.vendors TO stall_poster;


-- >>> folded from 101_booth_location.sql
-- Where a booth sits in the mall. Empty stays null. A value is one
-- trimmed line of at most 200 characters.

ALTER TABLE public.booths
    ADD COLUMN location text;

ALTER TABLE public.booths
    ADD CONSTRAINT booths_location_chk CHECK ((
        (location IS NULL)
        OR (
            (location = btrim(location))
            AND (location <> ''::text)
            AND (char_length(location) <= 200)
            AND (location !~ '[\n\r]'::text)
        )
    ));


-- >>> folded from 103_audit_subject.sql
-- Store activity names the signed-in account. Old rows stay unlabeled.
-- A new row without that account is refused. Append-only guards stay.

ALTER TABLE public.audit_events
    ADD COLUMN account_id uuid,
    ADD COLUMN account_kind text,
    ADD COLUMN username text,
    ADD COLUMN authority_account_id uuid,
    ADD COLUMN authority_username text,
    ADD COLUMN entered_by_admin_id uuid,
    ADD COLUMN entered_by_email text,
    ADD COLUMN client_address text;

ALTER TABLE public.audit_events
    ADD CONSTRAINT audit_events_subject_chk CHECK ((
        (account_id IS NULL AND account_kind IS NULL AND username IS NULL)
        OR (
            account_id IS NOT NULL
            AND account_kind = ANY (ARRAY['owner'::text, 'staff'::text])
            AND username = btrim(username)
            AND username ~ '^[a-z][a-z0-9-]{0,62}$'
        )
    ));

ALTER TABLE public.audit_events
    ADD CONSTRAINT audit_events_authority_chk CHECK ((
        (authority_account_id IS NULL AND authority_username IS NULL)
        OR (
            authority_account_id IS NOT NULL
            AND authority_username = btrim(authority_username)
            AND authority_username ~ '^[a-z][a-z0-9-]{0,62}$'
        )
    ));

ALTER TABLE public.audit_events
    ADD CONSTRAINT audit_events_entered_by_chk CHECK ((
        (entered_by_admin_id IS NULL AND entered_by_email IS NULL)
        OR (
            entered_by_admin_id IS NOT NULL
            AND entered_by_email = btrim(entered_by_email)
            AND char_length(entered_by_email) <= 200
            AND entered_by_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
        )
    ));

ALTER TABLE public.audit_events
    ADD CONSTRAINT audit_events_address_chk CHECK ((
        client_address IS NULL OR char_length(client_address) <= 64
    ));

CREATE FUNCTION public.stall_require_audit_subject() RETURNS trigger
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path TO pg_catalog
    AS $$
DECLARE
    mall_id uuid;
    staff_name text;
    owner_name text;
    authority_name text;
    admin_email text;
BEGIN
    IF NEW.account_id IS NULL
        OR NEW.account_kind IS NULL
        OR NEW.username IS NULL
        OR NEW.actor IS NULL
        OR btrim(NEW.actor) = ''
        OR NEW.role IS NULL
        OR btrim(NEW.role) = ''
        OR NEW.client_address IS NULL
    THEN
        RAISE EXCEPTION 'an audit row needs the signed-in account'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.account_kind = 'staff' THEN
        EXECUTE format(
            'SELECT display_name FROM %I.staff WHERE id = $1 AND username = $2 AND role = $3',
            TG_TABLE_SCHEMA
        ) INTO staff_name USING NEW.account_id, NEW.username, NEW.role;
        IF staff_name IS NULL OR staff_name IS DISTINCT FROM NEW.actor THEN
            RAISE EXCEPTION 'an audit row needs the signed-in account'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.account_kind = 'owner' THEN
        IF NEW.role IS DISTINCT FROM 'owner' OR NEW.actor IS DISTINCT FROM NEW.username THEN
            RAISE EXCEPTION 'an audit row needs the signed-in account'
                USING ERRCODE = '23514';
        END IF;
        SELECT tenants.id INTO mall_id
        FROM platform.tenants AS tenants
        WHERE tenants.schema_name = TG_TABLE_SCHEMA;
        IF mall_id IS NULL THEN
            RAISE EXCEPTION 'an audit row needs the signed-in account'
                USING ERRCODE = '23514';
        END IF;
        SELECT owners.username INTO owner_name
        FROM platform.owners AS owners
        WHERE owners.id = NEW.account_id
          AND owners.tenant_id = mall_id
          AND owners.username = NEW.username;
        IF owner_name IS NULL THEN
            RAISE EXCEPTION 'an audit row needs the signed-in account'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'an audit row needs the signed-in account'
            USING ERRCODE = '23514';
    END IF;

    IF (NEW.authority_account_id IS NULL) IS DISTINCT FROM (NEW.authority_username IS NULL) THEN
        RAISE EXCEPTION 'an audit row needs the signed-in account'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.authority_account_id IS NOT NULL THEN
        IF NEW.authority_account_id IS NOT DISTINCT FROM NEW.account_id THEN
            RAISE EXCEPTION 'a second signer is a different person'
                USING ERRCODE = '23514';
        END IF;
        EXECUTE format(
            'SELECT username FROM %I.staff WHERE id = $1 AND username = $2',
            TG_TABLE_SCHEMA
        ) INTO authority_name USING NEW.authority_account_id, NEW.authority_username;
        IF authority_name IS NULL THEN
            RAISE EXCEPTION 'a second signer is a different person'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF (NEW.entered_by_admin_id IS NULL) IS DISTINCT FROM (NEW.entered_by_email IS NULL) THEN
        RAISE EXCEPTION 'an audit row needs the operator'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.entered_by_admin_id IS NOT NULL THEN
        SELECT admins.email INTO admin_email
        FROM platform.admins AS admins
        WHERE admins.id = NEW.entered_by_admin_id;
        IF admin_email IS NULL OR lower(admin_email) IS DISTINCT FROM lower(NEW.entered_by_email) THEN
            RAISE EXCEPTION 'an audit row needs the operator'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF char_length(NEW.client_address) > 64 THEN
        RAISE EXCEPTION 'an audit row needs the signed-in account'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER audit_events_subject_append_only
    BEFORE INSERT ON public.audit_events
    FOR EACH ROW
    EXECUTE FUNCTION public.stall_require_audit_subject();

ALTER TABLE public.audit_events ENABLE ALWAYS TRIGGER audit_events_subject_append_only;

REVOKE ALL ON FUNCTION public.stall_require_audit_subject() FROM PUBLIC;
GRANT ALL ON FUNCTION public.stall_require_audit_subject() TO stall_poster;

DROP FUNCTION IF EXISTS public.stall_confirm_markdown(uuid, text, boolean);

CREATE FUNCTION public.stall_confirm_markdown(
    proposal uuid,
    account_id uuid,
    account_kind text,
    account_username text,
    actor_name text,
    override_floor boolean
) RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
DECLARE
    piece uuid;
    step uuid;
    proposed bigint;
    current_price bigint;
    floor_minor bigint;
    stored_role text;
    stored_name text;
    mall_schema text;
BEGIN
    SELECT row.item_id, row.step_id, row.proposed_minor
    INTO piece, step, proposed
    FROM public.markdown_proposals AS row
    WHERE row.id = proposal
      AND row.status = 'proposed'
    FOR UPDATE;

    IF piece IS NULL THEN
        RAISE EXCEPTION 'that markdown is not waiting'
            USING ERRCODE = '23514';
    END IF;

    SELECT item.price_minor INTO current_price
    FROM public.items AS item
    WHERE item.id = piece
    FOR UPDATE;

    SELECT floor.floor_minor INTO floor_minor
    FROM public.item_floors AS floor
    WHERE floor.item_id = piece;

    IF floor_minor IS NOT NULL AND proposed < floor_minor AND override_floor IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'a markdown stays at or above the floor'
            USING ERRCODE = '23514';
    END IF;

    IF floor_minor IS NOT NULL AND proposed < floor_minor THEN
        IF account_kind = 'staff' THEN
            SELECT staff.display_name, staff.role
            INTO stored_name, stored_role
            FROM public.staff AS staff
            WHERE staff.id = account_id
              AND staff.username = account_username;
        ELSIF account_kind = 'owner' THEN
            SELECT namespace.nspname INTO mall_schema
            FROM pg_catalog.pg_class AS relation
            JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
            WHERE relation.oid = 'public.mall'::regclass;
            SELECT owners.username INTO stored_name
            FROM platform.owners AS owners
            JOIN platform.tenants AS tenants ON tenants.id = owners.tenant_id
            WHERE owners.id = account_id
              AND owners.username = account_username
              AND tenants.schema_name = mall_schema;
            stored_role := 'owner';
        END IF;
        IF stored_name IS NULL
            OR stored_role IS NULL
            OR stored_name IS DISTINCT FROM actor_name
            OR (account_kind = 'owner' AND actor_name IS DISTINCT FROM account_username)
        THEN
            RAISE EXCEPTION 'a floor override names its actor'
                USING ERRCODE = '23514';
        END IF;
        INSERT INTO public.audit_events (
            actor, role, action, entity_type, entity_id, request_id,
            account_id, account_kind, username, client_address
        ) VALUES (
            actor_name, stored_role, 'markdown-floor', 'item', piece::text, proposal::text,
            account_id, account_kind, account_username, ''
        );
    END IF;

    INSERT INTO public.item_price_events (item_id, step_id, prior_minor, price_minor, applied_on)
    VALUES (
        piece,
        step,
        current_price,
        proposed,
        (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall AS mall)
    );

    UPDATE public.markdown_proposals
    SET status = 'confirmed'
    WHERE id = proposal;
END;
$$;

REVOKE ALL ON FUNCTION public.stall_confirm_markdown(uuid, uuid, text, text, text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_confirm_markdown(uuid, uuid, text, text, text, boolean) TO stall_poster;


-- >>> folded from 108_audit_events_listed.sql
-- The activity list reads newest-first, and by one account.

CREATE INDEX audit_events_listed_idx
    ON public.audit_events (at DESC, id DESC);

CREATE INDEX audit_events_account_listed_idx
    ON public.audit_events (account_id, at DESC, id DESC)
    WHERE account_id IS NOT NULL;


-- >>> folded from 109_report_sheets.sql
-- Report sheets read one honest query each.
-- A void leaves the sale month and comes out of the month the reversal posts.
-- A donation keeps the vendor and the quantity after the item becomes store stock.

ALTER TABLE public.item_dispositions
    ADD COLUMN code text,
    ADD COLUMN description text,
    ADD COLUMN vendor_id uuid,
    ADD COLUMN vendor_name text,
    ADD COLUMN quantity integer;

UPDATE public.item_dispositions AS disposition
SET code = item.code,
    description = item.description
FROM public.items AS item
WHERE item.id = disposition.item_id
  AND disposition.code IS NULL;

ALTER TABLE public.item_dispositions
    ALTER COLUMN code SET NOT NULL,
    ALTER COLUMN description SET NOT NULL;

ALTER TABLE public.item_dispositions
    ADD CONSTRAINT item_dispositions_code_chk CHECK ((code = btrim(code)) AND (code <> '') AND (char_length(code) <= 40)),
    ADD CONSTRAINT item_dispositions_description_chk CHECK ((description = btrim(description)) AND (description <> '') AND (char_length(description) <= 200)),
    ADD CONSTRAINT item_dispositions_quantity_chk CHECK ((quantity IS NULL) OR (quantity > 0)),
    ADD CONSTRAINT item_dispositions_vendor_name_chk CHECK ((vendor_name IS NULL) OR ((vendor_name = btrim(vendor_name)) AND (vendor_name <> '') AND (char_length(vendor_name) <= 240)));

CREATE OR REPLACE FUNCTION public.stall_apply_disposition() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    piece_placement text;
    piece_vendor uuid;
    piece_quantity integer;
    piece_code text;
    piece_description text;
    piece_expires date;
    piece_vendor_name text;
BEGIN
    SELECT item.placement, item.vendor_id, item.quantity, item.code, item.description, item.expires_on, vendor.name
    INTO piece_placement, piece_vendor, piece_quantity, piece_code, piece_description, piece_expires, piece_vendor_name
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    WHERE item.id = NEW.item_id;

    IF NOT FOUND OR piece_vendor IS NULL OR piece_vendor_name IS NULL OR btrim(piece_vendor_name) = '' THEN
        RAISE EXCEPTION 'a disposition must name the vendor'
            USING ERRCODE = '23514';
    END IF;

    IF piece_quantity IS NULL OR piece_quantity < 1 THEN
        RAISE EXCEPTION 'a disposition must name the quantity'
            USING ERRCODE = '23514';
    END IF;

    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
    IF NEW.kind = 'abandoned' THEN
        PERFORM public.stall_refuse_keeping_left_behind(NEW.item_id, piece_vendor, piece_vendor_name, today);
    ELSIF piece_placement IS DISTINCT FROM 'consigned'
       OR piece_expires IS NULL
       OR piece_expires >= today THEN
        RAISE EXCEPTION 'only an expired consigned piece can leave the floor'
            USING ERRCODE = '23514';
    END IF;

    NEW.code := piece_code;
    NEW.description := piece_description;
    NEW.vendor_id := piece_vendor;
    NEW.vendor_name := piece_vendor_name;
    NEW.quantity := piece_quantity;

    IF NEW.kind = 'return' THEN
        PERFORM public.stall_count_item(NEW.item_id, -piece_quantity, 'returned_to_consignor', NULL);
    ELSIF NEW.kind IN ('donate', 'abandoned') THEN
        UPDATE public.items
        SET placement = 'store', vendor_id = NULL, expires_on = NULL, commission_bps = NULL, cost_minor = NULL
        WHERE id = NEW.item_id;
    END IF;
    RETURN NEW;
END;
$$;

DROP FUNCTION IF EXISTS public.stall_report_sales(date, date, text);
DROP FUNCTION IF EXISTS public.stall_report_payouts(date, date);
DROP FUNCTION IF EXISTS public.stall_report_rent();
DROP FUNCTION IF EXISTS public.stall_report_stored_value();
DROP FUNCTION IF EXISTS public.stall_report_expiring();
DROP FUNCTION IF EXISTS public.stall_report_donated(date, date);
DROP FUNCTION IF EXISTS public.stall_report_sell_through(date, date);

CREATE FUNCTION public.stall_report_sales(starts_on date, ends_on date, grouped text)
RETURNS TABLE(label text, merchandise_minor bigint, tax_minor bigint, receipt_count bigint, taken_minor bigint)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF starts_on IS NULL OR ends_on IS NULL OR ends_on < starts_on THEN
        RAISE EXCEPTION 'To is before From.'
            USING ERRCODE = '23514';
    END IF;
    IF grouped = 'hour' AND starts_on <> ends_on THEN
        RAISE EXCEPTION 'An hourly report is one day.'
            USING ERRCODE = '23514';
    END IF;
    IF grouped = 'tender' THEN
        RETURN QUERY
        SELECT role.role,
               0::bigint,
               0::bigint,
               0::bigint,
               COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
        FROM public.journals AS journal
        JOIN public.journal_lines AS line ON line.journal_id = journal.id
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
          AND journal.source_type IN ('sale', 'item_return')
          AND role.role IN ('cash', 'card', 'checks', 'gift_card', 'gift_certificate', 'store_credit')
        GROUP BY role.role
        ORDER BY CASE role.role
            WHEN 'cash' THEN 1
            WHEN 'card' THEN 2
            WHEN 'checks' THEN 3
            WHEN 'gift_card' THEN 4
            WHEN 'gift_certificate' THEN 5
            WHEN 'store_credit' THEN 6
            ELSE 7
        END;
        RETURN;
    END IF;
    IF grouped NOT IN ('day', 'vendor', 'cashier', 'hour', 'category') THEN
        RAISE EXCEPTION 'That grouping is not on this page.'
            USING ERRCODE = '23514';
    END IF;

    RETURN QUERY
    WITH event AS (
        SELECT journal.posting_date AS posted_on,
               journal.occurred_at,
               journal.id AS receipt_id,
               1 AS receipt_sign,
               COALESCE(vendor.name, 'Store') AS vendor_name,
               COALESCE(NULLIF(btrim(session.cashier), ''), 'Not recorded') AS cashier_name,
               COALESCE(category.name, 'Uncategorized') AS category_name,
               (sale_line.price_minor * sale_line.quantity
                   - sale_line.discount_minor
                   - sale_line.store_discount_minor)::bigint AS merchandise_minor,
               sale_line.tax_minor::bigint AS tax_minor
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        LEFT JOIN public.register_session_posts AS posted ON posted.journal_id = journal.id
        LEFT JOIN public.register_sessions AS session ON session.id = posted.session_id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
        UNION ALL
        SELECT reversal.posting_date,
               reversal.occurred_at,
               original.id,
               -1,
               COALESCE(vendor.name, 'Store'),
               COALESCE(NULLIF(btrim(session.cashier), ''), 'Not recorded'),
               COALESCE(category.name, 'Uncategorized'),
               (-(sale_line.price_minor * sale_line.quantity
                   - sale_line.discount_minor
                   - sale_line.store_discount_minor))::bigint,
               (-sale_line.tax_minor)::bigint
        FROM public.journals AS reversal
        JOIN public.journals AS original ON original.id = reversal.reverses_journal_id
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = original.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        LEFT JOIN public.register_session_posts AS posted ON posted.journal_id = original.id
        LEFT JOIN public.register_sessions AS session ON session.id = posted.session_id
        WHERE reversal.source_type = 'sale'
          AND reversal.is_reversal
          AND reversal.posting_date >= starts_on
          AND reversal.posting_date <= ends_on
        UNION ALL
        SELECT journal.posting_date,
               journal.occurred_at,
               NULL::uuid,
               0,
               COALESCE(vendor.name, 'Store'),
               COALESCE(NULLIF(btrim(session.cashier), ''), 'Not recorded'),
               COALESCE(category.name, 'Uncategorized'),
               (-(item_return.price_minor - item_return.discount_minor - item_return.store_discount_minor))::bigint,
               (-item_return.tax_minor)::bigint
        FROM public.item_returns AS item_return
        JOIN public.journals AS journal ON journal.id = item_return.journal_id
        JOIN public.journals AS sale ON sale.id = item_return.sale_journal_id
        JOIN public.items AS item ON item.id = item_return.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        LEFT JOIN public.register_session_posts AS posted ON posted.journal_id = sale.id
        LEFT JOIN public.register_sessions AS session ON session.id = posted.session_id
        WHERE journal.source_type = 'item_return'
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    bucketed AS (
        SELECT CASE grouped
                   WHEN 'day' THEN event.posted_on::text
                   WHEN 'vendor' THEN event.vendor_name
                   WHEN 'cashier' THEN event.cashier_name
                   WHEN 'category' THEN event.category_name
                   ELSE to_char(event.occurred_at AT TIME ZONE (SELECT mall.time_zone FROM public.mall), 'HH24') || ':00'
               END AS bucket,
               event.receipt_id,
               event.receipt_sign,
               event.merchandise_minor,
               event.tax_minor
        FROM event
    )
    SELECT bucketed.bucket,
           COALESCE(sum(bucketed.merchandise_minor), 0)::bigint,
           COALESCE(sum(bucketed.tax_minor), 0)::bigint,
           (
               count(DISTINCT bucketed.receipt_id) FILTER (WHERE bucketed.receipt_sign = 1)
               - count(DISTINCT bucketed.receipt_id) FILTER (WHERE bucketed.receipt_sign = -1)
           )::bigint,
           0::bigint
    FROM bucketed
    GROUP BY bucketed.bucket
    ORDER BY CASE WHEN grouped IN ('day', 'hour') THEN bucketed.bucket END,
             lower(bucketed.bucket),
             bucketed.bucket;
END;
$$;

CREATE FUNCTION public.stall_report_payouts(starts_on date, ends_on date)
RETURNS TABLE(paid_on date, vendor text, amount_minor bigint, source_type text)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT journal.posting_date,
           COALESCE(vendor.name, ''),
           COALESCE(sum(line.debit_minor), 0)::bigint,
           journal.source_type
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
    LEFT JOIN public.vendors AS vendor ON vendor.id = line.subledger_ref::uuid
    WHERE journal.source_type IN ('check_disbursement', 'cash_disbursement', 'safe_disbursement', 'settlement')
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND line.debit_minor > 0
    GROUP BY journal.id, journal.posting_date, vendor.name, journal.source_type
    ORDER BY journal.posting_date, lower(COALESCE(vendor.name, '')), journal.id;
$$;

CREATE FUNCTION public.stall_report_rent()
RETURNS TABLE(booth text, vendor text, open_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    -- One row per booth assignment, named for the vendor who held that stay,
    -- so rent a vendor left owing never moves to the next vendor in the booth.
    SELECT booth.code,
           vendor.name,
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    JOIN public.booth_assignments AS assignment ON assignment.id::text = line.subledger_ref
    JOIN public.booths AS booth ON booth.id = assignment.booth_id
    JOIN public.vendors AS vendor ON vendor.id = assignment.vendor_id
    WHERE line.subledger_type = 'assignment'
    GROUP BY assignment.id, booth.code, vendor.name, assignment.starts_on
    HAVING COALESCE(sum(line.debit_minor - line.credit_minor), 0) <> 0
    ORDER BY booth.code, assignment.starts_on;
$$;

CREATE FUNCTION public.stall_refuse_rent_roll() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    stray integer;
    roll_minor bigint;
    books_minor bigint;
BEGIN
    SELECT count(*) INTO stray
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE line.subledger_type IS DISTINCT FROM 'assignment'
       OR line.subledger_ref IS NULL
       OR NOT EXISTS (
           SELECT 1 FROM public.booth_assignments AS assignment WHERE assignment.id::text = line.subledger_ref
       );
    IF stray > 0 THEN
        RAISE EXCEPTION 'The rent roll does not match the books.'
            USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(sum(open_minor), 0) INTO roll_minor FROM public.stall_report_rent();
    SELECT COALESCE(sum(line.debit_minor - line.credit_minor), 0) INTO books_minor
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable';
    IF roll_minor IS DISTINCT FROM books_minor THEN
        RAISE EXCEPTION 'The rent roll does not match the books.'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE FUNCTION public.stall_report_stored_value()
RETURNS TABLE(kind text, balance_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT role.role, COALESCE(balance.balance_minor, 0)::bigint
    FROM public.chart_roles AS role
    LEFT JOIN public.account_balances AS balance ON balance.account_id = role.account_id
    WHERE role.role IN ('gift_card', 'gift_certificate', 'store_credit')
    ORDER BY CASE role.role
        WHEN 'gift_card' THEN 1
        WHEN 'gift_certificate' THEN 2
        WHEN 'store_credit' THEN 3
        ELSE 4
    END;
$$;

CREATE FUNCTION public.stall_refuse_stored_value() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    listed record;
    from_lines bigint;
    normal text;
BEGIN
    FOR listed IN
        SELECT kind, balance_minor FROM public.stall_report_stored_value()
    LOOP
        SELECT account.normal_balance INTO normal
        FROM public.chart_roles AS role
        JOIN public.accounts AS account ON account.id = role.account_id
        WHERE role.role = listed.kind;
        SELECT COALESCE(sum(
            CASE normal
                WHEN 'debit' THEN line.debit_minor - line.credit_minor
                ELSE line.credit_minor - line.debit_minor
            END
        ), 0) INTO from_lines
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE role.role = listed.kind;
        IF listed.balance_minor IS DISTINCT FROM from_lines THEN
            RAISE EXCEPTION 'Stored value does not match the books.'
                USING ERRCODE = '23514';
        END IF;
    END LOOP;
END;
$$;

CREATE FUNCTION public.stall_report_expiring()
RETURNS TABLE(code text, description text, vendor text, expires_on date, days_left integer, quantity bigint, price_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT item.code,
           item.description,
           COALESCE(vendor.name, vendor.code, ''),
           item.expires_on,
           (item.expires_on - (clock_timestamp() AT TIME ZONE mall.time_zone)::date)::integer,
           item.quantity::bigint,
           item.price_minor
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    CROSS JOIN public.mall
    WHERE item.placement = 'consigned'
      AND item.quantity > 0
      AND item.expires_on IS NOT NULL
      AND item.expires_on <= ((clock_timestamp() AT TIME ZONE mall.time_zone)::date + 14)
      AND NOT EXISTS (SELECT 1 FROM public.item_dispositions AS disposition WHERE disposition.item_id = item.id)
      AND NOT EXISTS (SELECT 1 FROM public.item_buys AS buy WHERE buy.item_id = item.id)
    ORDER BY item.expires_on, lower(item.code), item.code;
$$;

CREATE FUNCTION public.stall_report_donated(starts_on date, ends_on date)
RETURNS TABLE(posted_on date, code text, description text, vendor_name text, quantity integer)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT disposition.posted_on,
           disposition.code,
           disposition.description,
           disposition.vendor_name,
           disposition.quantity
    FROM public.item_dispositions AS disposition
    WHERE disposition.kind = 'donate'
      AND disposition.posted_on >= starts_on
      AND disposition.posted_on <= ends_on
    ORDER BY disposition.posted_on, lower(disposition.code), disposition.code;
$$;

CREATE FUNCTION public.stall_report_sell_through(starts_on date, ends_on date)
RETURNS TABLE(category text, sold_qty bigint, on_hand_qty bigint, sales_minor bigint, sold_percent integer)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH moved AS (
        SELECT COALESCE(category.name, 'Uncategorized') AS category,
               sale_line.quantity::bigint AS sold_qty,
               (sale_line.price_minor * sale_line.quantity
                   - sale_line.discount_minor
                   - sale_line.store_discount_minor)::bigint AS sales_minor
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
        UNION ALL
        SELECT COALESCE(category.name, 'Uncategorized'),
               (-sale_line.quantity)::bigint,
               (-(sale_line.price_minor * sale_line.quantity
                   - sale_line.discount_minor
                   - sale_line.store_discount_minor))::bigint
        FROM public.journals AS reversal
        JOIN public.journals AS original ON original.id = reversal.reverses_journal_id
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = original.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE reversal.source_type = 'sale'
          AND reversal.is_reversal
          AND reversal.posting_date >= starts_on
          AND reversal.posting_date <= ends_on
        UNION ALL
        SELECT COALESCE(category.name, 'Uncategorized'),
               (-item_return.quantity)::bigint,
               (-(item_return.price_minor - item_return.discount_minor - item_return.store_discount_minor))::bigint
        FROM public.item_returns AS item_return
        JOIN public.journals AS journal ON journal.id = item_return.journal_id
        JOIN public.items AS item ON item.id = item_return.item_id
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE journal.source_type = 'item_return'
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    sold AS (
        SELECT moved.category,
               COALESCE(sum(moved.sold_qty), 0)::bigint AS sold_qty,
               COALESCE(sum(moved.sales_minor), 0)::bigint AS sales_minor
        FROM moved
        GROUP BY moved.category
    ),
    on_hand AS (
        SELECT COALESCE(category.name, 'Uncategorized') AS category,
               COALESCE(sum(item.quantity), 0)::bigint AS on_hand_qty
        FROM public.items AS item
        LEFT JOIN public.categories AS category ON category.id = item.category_id
        WHERE item.quantity > 0
        GROUP BY category.name
    ),
    joined AS (
        SELECT COALESCE(sold.category, on_hand.category) AS category,
               COALESCE(sold.sold_qty, 0)::bigint AS sold_qty,
               COALESCE(on_hand.on_hand_qty, 0)::bigint AS on_hand_qty,
               COALESCE(sold.sales_minor, 0)::bigint AS sales_minor
        FROM sold
        FULL OUTER JOIN on_hand ON on_hand.category = sold.category
    )
    SELECT joined.category,
           joined.sold_qty,
           joined.on_hand_qty,
           joined.sales_minor,
           CASE
               WHEN joined.sold_qty + joined.on_hand_qty = 0 THEN NULL
               ELSE round((joined.sold_qty::numeric * 100) / (joined.sold_qty + joined.on_hand_qty))::integer
           END
    FROM joined
    WHERE joined.sold_qty <> 0 OR joined.on_hand_qty <> 0
    ORDER BY lower(joined.category), joined.category;
$$;

CREATE OR REPLACE FUNCTION public.stall_sales_tax_sheet(starts_on date, ends_on date)
RETURNS TABLE(section text, label text, sale_count bigint, items_sold bigint, subtotal_minor bigint, discount_minor bigint, tax_minor bigint, total_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH sale AS (
        SELECT
            journal.id,
            sale_line.quantity,
            sale_line.price_minor * sale_line.quantity AS gross_minor,
            sale_line.discount_minor + sale_line.store_discount_minor AS discount_minor,
            sale_line.tax_minor,
            CASE
                WHEN ticket.tax_waiver_reason IS NOT NULL THEN ticket.tax_waiver_reason
                WHEN vendor.tax_exempt THEN 'vendor resale'
                WHEN item.tax_exempt THEN 'item exempt'
                ELSE ''
            END AS exempt_reason,
            CASE
                WHEN (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) > 0
                    THEN (
                        (sale_line.tax_minor * 100000)
                        + ((sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) / 2)
                    ) / (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor)
                ELSE 0
            END AS rate_bps
        FROM public.journals AS journal
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = journal.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.tickets AS ticket ON ticket.posted_journal_id = journal.id
        WHERE journal.source_type = 'sale'
          AND NOT journal.is_reversal
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    returned AS (
        SELECT
            item_return.quantity,
            item_return.price_minor AS gross_minor,
            item_return.discount_minor + item_return.store_discount_minor AS discount_minor,
            item_return.tax_minor
        FROM public.item_returns AS item_return
        JOIN public.journals AS journal ON journal.id = item_return.journal_id
        WHERE journal.source_type = 'item_return'
          AND journal.posting_date >= starts_on
          AND journal.posting_date <= ends_on
    ),
    voided AS (
        SELECT
            reversal.id,
            sale_line.quantity,
            sale_line.price_minor * sale_line.quantity AS gross_minor,
            sale_line.discount_minor + sale_line.store_discount_minor AS discount_minor,
            sale_line.tax_minor,
            CASE
                WHEN ticket.tax_waiver_reason IS NOT NULL THEN ticket.tax_waiver_reason
                WHEN vendor.tax_exempt THEN 'vendor resale'
                WHEN item.tax_exempt THEN 'item exempt'
                ELSE ''
            END AS exempt_reason,
            CASE
                WHEN (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) > 0
                    THEN (
                        (sale_line.tax_minor * 100000)
                        + ((sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor) / 2)
                    ) / (sale_line.price_minor * sale_line.quantity - sale_line.discount_minor - sale_line.store_discount_minor)
                ELSE 0
            END AS rate_bps
        FROM public.journals AS reversal
        JOIN public.journals AS original ON original.id = reversal.reverses_journal_id
        JOIN public.sale_lines AS sale_line ON sale_line.journal_id = original.id
        JOIN public.items AS item ON item.id = sale_line.item_id
        LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        LEFT JOIN public.tickets AS ticket ON ticket.posted_journal_id = original.id
        WHERE reversal.source_type = 'sale'
          AND reversal.is_reversal
          AND reversal.posting_date >= starts_on
          AND reversal.posting_date <= ends_on
    )
    SELECT 'taxable', 'Taxable sales', count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason = ''
    UNION ALL
    SELECT 'exempt', sale.exempt_reason, count(DISTINCT sale.id)::bigint, COALESCE(sum(sale.quantity), 0)::bigint,
           COALESCE(sum(sale.gross_minor), 0)::bigint, COALESCE(sum(sale.discount_minor), 0)::bigint,
           COALESCE(sum(sale.tax_minor), 0)::bigint,
           COALESCE(sum(sale.gross_minor - sale.discount_minor + sale.tax_minor), 0)::bigint
    FROM sale
    WHERE sale.exempt_reason <> ''
    GROUP BY sale.exempt_reason
    UNION ALL
    SELECT 'return', 'Returns', count(*)::bigint, COALESCE(sum(returned.quantity), 0)::bigint,
           (-COALESCE(sum(returned.gross_minor), 0))::bigint, (-COALESCE(sum(returned.discount_minor), 0))::bigint,
           (-COALESCE(sum(returned.tax_minor), 0))::bigint,
           (-COALESCE(sum(returned.gross_minor - returned.discount_minor + returned.tax_minor), 0))::bigint
    FROM returned
    UNION ALL
    SELECT 'void', 'Voids', count(DISTINCT voided.id)::bigint,
           (-COALESCE(sum(voided.quantity), 0))::bigint,
           (-COALESCE(sum(voided.gross_minor), 0))::bigint,
           (-COALESCE(sum(voided.discount_minor), 0))::bigint,
           (-COALESCE(sum(voided.tax_minor), 0))::bigint,
           (-COALESCE(sum(voided.gross_minor - voided.discount_minor + voided.tax_minor), 0))::bigint
    FROM voided
    WHERE voided.exempt_reason = ''
    UNION ALL
    SELECT 'void_exempt', 'Exempt voids', count(DISTINCT voided.id)::bigint,
           (-COALESCE(sum(voided.quantity), 0))::bigint,
           (-COALESCE(sum(voided.gross_minor), 0))::bigint,
           (-COALESCE(sum(voided.discount_minor), 0))::bigint,
           (-COALESCE(sum(voided.tax_minor), 0))::bigint,
           (-COALESCE(sum(voided.gross_minor - voided.discount_minor + voided.tax_minor), 0))::bigint
    FROM voided
    WHERE voided.exempt_reason <> ''
    UNION ALL
    SELECT 'rate', rated.rate_bps::text, count(DISTINCT rated.id)::bigint, COALESCE(sum(rated.quantity), 0)::bigint,
           COALESCE(sum(rated.gross_minor - rated.discount_minor), 0)::bigint, 0,
           COALESCE(sum(rated.tax_minor), 0)::bigint,
           COALESCE(sum(rated.gross_minor - rated.discount_minor + rated.tax_minor), 0)::bigint
    FROM (
        SELECT sale.id, sale.quantity::bigint AS quantity, sale.gross_minor, sale.discount_minor, sale.tax_minor, sale.rate_bps
        FROM sale
        WHERE sale.exempt_reason = ''
        UNION ALL
        SELECT voided.id, (-voided.quantity)::bigint, -voided.gross_minor, -voided.discount_minor, -voided.tax_minor, voided.rate_bps
        FROM voided
        WHERE voided.exempt_reason = ''
    ) AS rated
    GROUP BY rated.rate_bps
    HAVING COALESCE(sum(rated.gross_minor - rated.discount_minor), 0) <> 0
    UNION ALL
    SELECT 'nontaxable', 'Booth rent collected', count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journals AS journal
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
    WHERE journal.source_type = 'rent_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'nontaxable', kind.label, count(DISTINCT journal.id)::bigint, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM (VALUES
        ('gift_certificate_issue', 'gift_certificate', 'Gift certificates issued'),
        ('gift_card_issue', 'gift_card', 'Gift cards issued'),
        ('store_credit_issue', 'store_credit', 'Store credit issued')
    ) AS kind(source_type, role_name, label)
    JOIN public.journals AS journal ON journal.source_type = kind.source_type
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = kind.role_name
    WHERE journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
      AND NOT journal.is_reversal
    GROUP BY kind.label
    UNION ALL
    SELECT 'liability', 'Opening', 0, 0, 0, 0, 0,
           COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.posting_date < starts_on
    UNION ALL
    SELECT 'liability', 'Collected', 0, 0, 0, 0, 0, public.stall_sales_tax_collected(starts_on, ends_on)
    UNION ALL
    SELECT 'liability', 'Paid', 0, 0, 0, 0, 0,
           COALESCE(sum(line.debit_minor - line.credit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.journals AS journal ON journal.id = line.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
    WHERE journal.source_type = 'tax_payment'
      AND journal.posting_date >= starts_on
      AND journal.posting_date <= ends_on
    UNION ALL
    SELECT 'liability', 'Closing', 0, 0, 0, 0, 0,
           (
               COALESCE((
                   SELECT sum(line.credit_minor - line.debit_minor)
                   FROM public.journal_lines AS line
                   JOIN public.journals AS journal ON journal.id = line.journal_id
                   JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'sales_tax_payable'
                   WHERE journal.posting_date <= ends_on
               ), 0)
           )::bigint;
$$;

CREATE OR REPLACE FUNCTION public.stall_refuse_tax_drift(starts_on date, ends_on date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    sheet_minor bigint;
    books_minor bigint;
BEGIN
    SELECT COALESCE(sum(row.tax_minor), 0) INTO sheet_minor
    FROM public.stall_sales_tax_sheet(starts_on, ends_on) AS row
    WHERE row.section IN ('taxable', 'exempt', 'return', 'void', 'void_exempt');
    books_minor := public.stall_sales_tax_collected(starts_on, ends_on);
    PERFORM public.stall_refuse_tax_pair(sheet_minor, books_minor);
END;
$$;

ALTER TABLE public.saved_reports ADD COLUMN sheet text;
ALTER TABLE public.saved_reports ADD COLUMN range_key text;

UPDATE public.saved_reports
SET sheet = source,
    range_key = CASE
        WHEN source = 'sales' AND grouped = 'hour' THEN 'today'
        WHEN source IN ('rent', 'stored_value') THEN 'now'
        ELSE 'this_month'
    END,
    grouped = CASE
        WHEN source = 'sales' AND grouped = 'none' THEN 'day'
        WHEN source = 'sales' THEN grouped
        ELSE 'none'
    END;

ALTER TABLE public.saved_reports DROP CONSTRAINT saved_reports_grouped_chk;
ALTER TABLE public.saved_reports DROP CONSTRAINT saved_reports_source_chk;
ALTER TABLE public.saved_reports DROP COLUMN source;
ALTER TABLE public.saved_reports DROP COLUMN filter_text;
ALTER TABLE public.saved_reports ALTER COLUMN sheet SET NOT NULL;
ALTER TABLE public.saved_reports ALTER COLUMN range_key SET NOT NULL;

ALTER TABLE public.saved_reports
    ADD CONSTRAINT saved_reports_pair_chk CHECK (
        (sheet = 'sales'
            AND grouped = ANY (ARRAY['day', 'tender', 'vendor', 'cashier', 'category'])
            AND range_key = ANY (ARRAY['today', 'yesterday', 'this_week', 'this_month', 'last_month']))
        OR (sheet = 'sales' AND grouped = 'hour' AND range_key = 'today')
        OR (sheet = ANY (ARRAY['rent', 'stored_value', 'expiring']) AND grouped = 'none' AND range_key = 'now')
        OR (sheet = ANY (ARRAY['payouts', 'donated', 'sell_through'])
            AND grouped = 'none'
            AND range_key = ANY (ARRAY['today', 'yesterday', 'this_week', 'this_month', 'last_month']))
    );


-- >>> vendor balances, phase 1: guards

CREATE FUNCTION public.stall_lock_vendor_of_line() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    owner uuid;
BEGIN
    IF NEW.subledger_type = 'vendor' THEN
        owner := NEW.subledger_ref::uuid;
    ELSIF NEW.subledger_type = 'assignment' THEN
        SELECT assignment.vendor_id INTO owner
        FROM public.booth_assignments AS assignment
        WHERE assignment.id = NEW.subledger_ref::uuid;
    END IF;
    IF owner IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock_shared(87401, hashtext(owner::text));
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER journal_lines_vendor_lock_sealed BEFORE INSERT ON public.journal_lines FOR EACH ROW EXECUTE FUNCTION public.stall_lock_vendor_of_line();

ALTER TABLE public.journal_lines ENABLE ALWAYS TRIGGER journal_lines_vendor_lock_sealed;

CREATE FUNCTION public.stall_reject_inactive_with_open_balance() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    told text;
BEGIN
    IF NEW.active OR NOT OLD.active THEN
        RETURN NEW;
    END IF;
    PERFORM pg_advisory_xact_lock(87401, hashtext(OLD.id::text));
    SELECT string_agg(listed.sentence, ' ' ORDER BY listed.ordinality)
    INTO told
    FROM public.stall_vendor_open_reasons(OLD.id) WITH ORDINALITY AS listed;
    IF told IS NOT NULL THEN
        RAISE EXCEPTION '% can''t be made inactive yet. %', OLD.name, told
            USING ERRCODE = '23514',
                  DETAIL = (SELECT string_agg(listed.reason, ',') FROM public.stall_vendor_open_reasons(OLD.id) AS listed);
    END IF;
    RETURN NEW;
END;
$$;

-- Booth deposits are a store switch. Turning it off is refused while a deposit is held.
CREATE FUNCTION public.stall_reject_deposit_switch_off() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    held_booth text;
BEGIN
    IF NEW.booth_deposits_enabled OR NOT OLD.booth_deposits_enabled THEN
        RETURN NEW;
    END IF;
    SELECT booth.code INTO held_booth
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_deposit_held'
    JOIN public.booth_assignments AS assignment ON assignment.id::text = line.subledger_ref
    JOIN public.booths AS booth ON booth.id = assignment.booth_id
    WHERE line.subledger_type = 'assignment'
    GROUP BY line.subledger_ref, booth.code
    HAVING sum(line.credit_minor - line.debit_minor) <> 0
    ORDER BY booth.code
    LIMIT 1;
    IF held_booth IS NOT NULL THEN
        RAISE EXCEPTION 'A deposit is still being held for Booth %. Return or apply it first.', held_booth
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER mall_deposit_switch_transition BEFORE UPDATE OF booth_deposits_enabled ON public.mall FOR EACH ROW EXECUTE FUNCTION public.stall_reject_deposit_switch_off();

ALTER TABLE public.mall ENABLE ALWAYS TRIGGER mall_deposit_switch_transition;

CREATE TRIGGER vendors_active_transition BEFORE UPDATE OF active ON public.vendors FOR EACH ROW EXECUTE FUNCTION public.stall_reject_inactive_with_open_balance();

ALTER TABLE public.vendors ENABLE ALWAYS TRIGGER vendors_active_transition;

-- A late fee is the stored amount for its ordinal, on the day grace makes it
-- due, for a period whose rent was charged and is still unpaid.
CREATE FUNCTION public.stall_assert_late_fee() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    policy record;
    parts text[];
    stay uuid;
    period date;
    ordinal integer;
    expected bigint;
    due_on date;
    lines_ok integer;
    line_count integer;
BEGIN
    IF NEW.source_type <> 'late_fee' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    SELECT * INTO policy FROM public.mall;
    IF NOT (policy.booth_rentals_enabled AND policy.late_fees_enabled) THEN
        RAISE EXCEPTION 'late fees are turned off'
            USING ERRCODE = '23514';
    END IF;
    parts := regexp_match(NEW.posting_key, '^late-fee:([0-9a-f-]{36}):([0-9-]+):([1-9][0-9]{0,3})$');
    IF parts IS NULL THEN
        RAISE EXCEPTION 'a late fee posting key is one booth assignment, one rent period and one fee number'
            USING ERRCODE = '23514';
    END IF;
    stay := parts[1]::uuid;
    period := public.stall_rent_period_of(parts[2]);
    ordinal := parts[3]::integer;
    IF period IS NULL OR NEW.source_reference <> parts[1] || ':' || parts[2] || ':' || parts[3] THEN
        RAISE EXCEPTION 'a late fee posting key is one booth assignment, one rent period and one fee number'
            USING ERRCODE = '23514';
    END IF;
    IF period < COALESCE(policy.late_fee_effective_on, period) THEN
        RAISE EXCEPTION 'a late fee starts with the period the fee rule took effect'
            USING ERRCODE = '23514';
    END IF;
    due_on := period + policy.late_fee_grace_days + (ordinal - 1) * GREATEST(policy.late_fee_grace_days, 1);
    IF NEW.posting_date <> due_on OR due_on > public.stall_rent_period_end(period) THEN
        RAISE EXCEPTION 'a late fee is posted on the day grace makes it due'
            USING ERRCODE = '23514';
    END IF;
    -- The live-key rule frees a key once its journal is reversed. A waived fee
    -- stays waived: its key is never posted again.
    IF EXISTS (
        SELECT 1
        FROM public.journals AS prior
        WHERE prior.posting_key = NEW.posting_key
          AND NOT prior.is_reversal
          AND prior.id <> NEW.id
    ) THEN
        RAISE EXCEPTION 'a waived late fee is not charged again'
            USING ERRCODE = '23514';
    END IF;
    IF public.stall_live_journal('rent-charge:' || parts[1] || ':' || parts[2]) IS NULL THEN
        RAISE EXCEPTION 'a late fee needs that period''s rent charge'
            USING ERRCODE = '23514';
    END IF;
    -- The fee before it was posted, whether or not it was later waived.
    IF ordinal > 1 AND NOT EXISTS (
        SELECT 1
        FROM public.journals AS prior
        WHERE prior.posting_key = 'late-fee:' || parts[1] || ':' || parts[2] || ':' || (ordinal - 1)::text
          AND NOT prior.is_reversal
          AND prior.id <> NEW.id
    ) THEN
        RAISE EXCEPTION 'late fees in a period are posted in order'
            USING ERRCODE = '23514';
    END IF;
    IF (
        SELECT COALESCE(sum(line.debit_minor - line.credit_minor), 0)
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'booth_rent_receivable'
        WHERE line.subledger_type = 'assignment'
          AND line.subledger_ref = parts[1]
          AND line.journal_id <> NEW.id
    ) < 1 THEN
        RAISE EXCEPTION 'a late fee is only for rent still unpaid'
            USING ERRCODE = '23514';
    END IF;
    expected := CASE WHEN ordinal = 1 THEN policy.late_fee_first_minor ELSE policy.late_fee_next_minor END;
    SELECT count(*) INTO line_count FROM public.journal_lines WHERE journal_id = NEW.id;
    SELECT count(*) INTO lines_ok
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND (
          (role.role = 'booth_rent_receivable' AND line.debit_minor = expected
           AND line.subledger_type = 'assignment' AND line.subledger_ref = parts[1])
          OR (role.role = 'late_fee_income' AND line.credit_minor = expected AND line.subledger_type IS NULL)
      );
    IF line_count <> 2 OR lines_ok <> 2 THEN
        RAISE EXCEPTION 'a late fee debits that assignment receivable and credits late fee income for the stored amount'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER journals_late_fee_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_late_fee();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_late_fee_sealed;

CREATE CONSTRAINT TRIGGER journals_rent_advance_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_rent_advance();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_rent_advance_sealed;

REVOKE ALL ON FUNCTION public.stall_assignment_rated(uuid, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_assignment_rated(uuid, date) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_assignment_rated(uuid, date) TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_money_text(bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_money_text(bigint) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_rent_quote(uuid, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_rent_quote(uuid, date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_rent_period_of(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_rent_period_of(text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_open_rent(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_rent(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_open_clawback(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_clawback(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_open_payable(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_payable(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_deposit_held(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_deposit_held(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_balances(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_balances(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_assignment_open_rent(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_assignment_open_rent(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_vendor_open_reasons(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_reasons(uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_rent_move_in_days(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_move_in_days(uuid, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_move_in_days(uuid, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_charge_date(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_charge_date(uuid, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_charge_date(uuid, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_charge_rent(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_charge_rent(uuid, date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_rent_paid_ahead(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_paid_ahead(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_paid_ahead(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_vendor_rent_paid_ahead(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_paid_ahead(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_paid_ahead(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_tender_lines(bigint, bigint, bigint, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_tender_lines(bigint, bigint, bigint, boolean) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_assign_booth(uuid, uuid, date, date, bigint, bigint, bigint, bigint, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_assign_booth(uuid, uuid, date, date, bigint, bigint, bigint, bigint, date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_apply_rent_paid_ahead(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_apply_rent_paid_ahead(uuid, date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_recognize_rent_paid_in_advance(date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_recognize_rent_paid_in_advance(date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_end_booth(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_end_booth(uuid, date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_cancel_reservation(uuid, text, bigint, bigint, bigint, date, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_cancel_reservation(uuid, text, bigint, bigint, bigint, date, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_assert_rent_advance() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_rent_prorated(bigint, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_prorated(bigint, date, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_prorated(bigint, date, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_booth_due(uuid, date, date, bigint, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_booth_due(uuid, date, date, bigint, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_booth_due(uuid, date, date, bigint, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_paid_ahead_due(date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_paid_ahead_due(date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_paid_ahead_due(date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_book(date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_book(date, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_book(date, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_move_period(text, text, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_move_period(text, text, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_move_period(text, text, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_vendor_rent_moves(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_moves(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_moves(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_allocation(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_allocation(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_allocation(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_credit_source(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_credit_source(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_credit_source(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_vendor_rent_history(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_history(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_rent_history(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_payments(date, date, uuid, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_payments(date, date, uuid, uuid, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_payments(date, date, uuid, uuid, text, text) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_rent_payment_totals(date, date, uuid, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_rent_payment_totals(date, date, uuid, uuid, text, text) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_rent_payment_totals(date, date, uuid, uuid, text, text) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_vendor_register(uuid, date, date, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_register(uuid, date, date, uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_register(uuid, date, date, uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_live_journal(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_live_journal(text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_rent_payment_split(uuid, bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_rent_payment_split(uuid, bigint) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_late_fees_due(date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_late_fees_due(date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_lines(text, date, text, text, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_lines(text, date, text, text, text, jsonb) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_line(text, bigint, bigint, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_line(text, bigint, bigint, text, text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_rent_charge(uuid, date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_rent_charge(uuid, date, date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_rent_payment(uuid, bigint, bigint, bigint, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_rent_payment(uuid, bigint, bigint, bigint, date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_late_fees(date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_late_fees(date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_waive_late_fee(uuid, date, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_waive_late_fee(uuid, date, text) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_booth_charge(uuid, bigint, text, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_booth_charge(uuid, bigint, text, date) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_post_booth_deposit(uuid, bigint, text, date, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_post_booth_deposit(uuid, bigint, text, date, boolean) TO stall_poster;

GRANT EXECUTE ON FUNCTION public.stall_money_text(bigint) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_rent_quote(uuid, date) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_rent_period_of(text) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_rent(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_clawback(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_payable(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_deposit_held(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_balances(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_assignment_open_rent(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_vendor_open_reasons(uuid) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_live_journal(text) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_rent_payment_split(uuid, bigint) TO stall_backup;

GRANT EXECUTE ON FUNCTION public.stall_late_fees_due(date) TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_lock_vendor_of_line() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_reject_inactive_with_open_balance() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_reject_deposit_switch_off() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_assert_late_fee() FROM PUBLIC;

-- >>> vendor balances, phase 1b: item counts and move-out (D10, D11)
-- Every change of an item's count is recorded with why, who and when, in the
-- same transaction. The items trigger refuses a count change without its row,
-- and only the database's own functions write those rows: the endings (sale,
-- return, void, missed sale, store use, return to consignor) and
-- stall_change_item_quantity for a change by hand.

ALTER TABLE public.mall
    ADD COLUMN abandon_wait_days smallint,
    ADD CONSTRAINT mall_abandon_wait_days_chk CHECK (((abandon_wait_days IS NULL) OR ((abandon_wait_days >= 1) AND (abandon_wait_days <= 365))));

CREATE TABLE public.quantity_reasons (
    id uuid DEFAULT uuidv7() NOT NULL,
    code text,
    label text NOT NULL,
    kind text NOT NULL,
    vendor_may boolean NOT NULL,
    staff_may boolean DEFAULT true NOT NULL,
    active boolean DEFAULT true NOT NULL,
    position integer NOT NULL,
    CONSTRAINT quantity_reasons_code_chk CHECK (((code IS NULL) OR (code ~ '^[a-z][a-z_]{0,39}$'::text))),
    CONSTRAINT quantity_reasons_kind_chk CHECK ((kind = ANY (ARRAY['leaving'::text, 'correction'::text]))),
    CONSTRAINT quantity_reasons_label_chk CHECK (((label = btrim(label)) AND (label <> ''::text) AND (char_length(label) <= 60))),
    CONSTRAINT quantity_reasons_someone_chk CHECK ((vendor_may OR staff_may)),
    CONSTRAINT quantity_reasons_position_chk CHECK ((position >= 0))
);

ALTER TABLE ONLY public.quantity_reasons
    ADD CONSTRAINT quantity_reasons_pkey PRIMARY KEY (id);

CREATE UNIQUE INDEX quantity_reasons_code_key ON public.quantity_reasons USING btree (code) WHERE (code IS NOT NULL);

CREATE UNIQUE INDEX quantity_reasons_label_key ON public.quantity_reasons USING btree (lower(label));

INSERT INTO public.quantity_reasons (id, code, label, kind, vendor_may, staff_may, active, position) VALUES
    ('01900000-0000-7000-8000-0000000000f1', 'took_home', 'Took it home', 'leaving', true, true, true, 1),
    ('01900000-0000-7000-8000-0000000000f2', 'lost', 'Lost or stolen', 'leaving', true, true, true, 2),
    ('01900000-0000-7000-8000-0000000000f3', 'damaged', 'Damaged', 'leaving', true, true, true, 3),
    ('01900000-0000-7000-8000-0000000000f4', 'entered_wrong', 'It was entered wrong', 'correction', true, true, true, 4);

CREATE TABLE public.item_quantity_changes (
    id uuid DEFAULT uuidv7() NOT NULL,
    item_id uuid NOT NULL,
    vendor_id uuid,
    old_quantity integer NOT NULL,
    new_quantity integer NOT NULL,
    ending text NOT NULL,
    reason_id uuid,
    journal_id uuid,
    actor_kind text NOT NULL,
    actor text,
    changed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    applied boolean DEFAULT false NOT NULL,
    CONSTRAINT item_quantity_changes_actor_chk CHECK ((((actor_kind = 'system'::text) AND (actor IS NULL)) OR ((actor_kind = ANY (ARRAY['staff'::text, 'vendor'::text])) AND (actor = btrim(actor)) AND (actor <> ''::text) AND (char_length(actor) <= 80)))),
    CONSTRAINT item_quantity_changes_counts_chk CHECK (((old_quantity >= 0) AND (new_quantity >= 0) AND (old_quantity <> new_quantity))),
    CONSTRAINT item_quantity_changes_ending_chk CHECK ((ending = ANY (ARRAY['sold'::text, 'sale_undone'::text, 'customer_return'::text, 'customer_return_undone'::text, 'missed_sale'::text, 'missed_sale_undone'::text, 'store_use'::text, 'store_use_undone'::text, 'returned_to_consignor'::text, 'by_hand'::text, 'added'::text, 'found'::text]))),
    CONSTRAINT item_quantity_changes_reason_chk CHECK ((((ending = 'by_hand'::text) AND (reason_id IS NOT NULL) AND (new_quantity < old_quantity) AND (actor_kind <> 'system'::text))
        OR ((ending = ANY (ARRAY['added'::text, 'found'::text])) AND (reason_id IS NULL) AND (new_quantity > old_quantity) AND (actor_kind <> 'system'::text))
        OR ((ending <> ALL (ARRAY['by_hand'::text, 'added'::text, 'found'::text])) AND (reason_id IS NULL) AND (actor_kind = 'system'::text))))
);

ALTER TABLE ONLY public.item_quantity_changes
    ADD CONSTRAINT item_quantity_changes_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.item_quantity_changes
    ADD CONSTRAINT item_quantity_changes_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id);

ALTER TABLE ONLY public.item_quantity_changes
    ADD CONSTRAINT item_quantity_changes_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.item_quantity_changes
    ADD CONSTRAINT item_quantity_changes_reason_id_fkey FOREIGN KEY (reason_id) REFERENCES public.quantity_reasons(id);

ALTER TABLE ONLY public.item_quantity_changes
    ADD CONSTRAINT item_quantity_changes_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

CREATE INDEX item_quantity_changes_item_idx ON public.item_quantity_changes USING btree (item_id, changed_at);

CREATE INDEX item_quantity_changes_vendor_idx ON public.item_quantity_changes USING btree (vendor_id, changed_at);

CREATE INDEX item_quantity_changes_pending_idx ON public.item_quantity_changes USING btree (item_id, written_xid) WHERE (NOT applied);

-- Writes the change row and the new count together. Not granted to the app:
-- only the database's ending functions and stall_change_item_quantity call it.
CREATE FUNCTION public.stall_count_item(target uuid, change integer, why text, journal uuid, reason uuid DEFAULT NULL::uuid, who_kind text DEFAULT 'system'::text, who text DEFAULT NULL::text) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    was integer;
    owner uuid;
BEGIN
    IF change IS NULL OR change = 0 THEN
        RAISE EXCEPTION 'an item count change needs an amount'
            USING ERRCODE = '23514';
    END IF;
    SELECT item.quantity, item.vendor_id INTO was, owner
    FROM public.items AS item
    WHERE item.id = target
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'an item count change needs an item'
            USING ERRCODE = '23514';
    END IF;
    IF was + change < 0 THEN
        RAISE EXCEPTION 'there are not enough on hand'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.item_quantity_changes (item_id, vendor_id, old_quantity, new_quantity, ending, reason_id, journal_id, actor_kind, actor)
    VALUES (target, owner, was, was + change, why, reason, journal, who_kind, who);
    UPDATE public.items SET quantity = was + change WHERE id = target;
    RETURN was + change;
END;
$$;

-- The count changes only when this transaction wrote a matching row. Each row
-- is used once, so one row can never stand for two changes.
CREATE FUNCTION public.stall_require_count_row() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    matched uuid;
BEGIN
    IF NEW.quantity IS NOT DISTINCT FROM OLD.quantity THEN
        RETURN NEW;
    END IF;
    SELECT change.id INTO matched
    FROM public.item_quantity_changes AS change
    WHERE change.item_id = NEW.id
      AND change.old_quantity = OLD.quantity
      AND change.new_quantity = NEW.quantity
      AND change.written_xid = pg_current_xact_id()
      AND NOT change.applied
    ORDER BY change.id
    LIMIT 1
    FOR UPDATE;
    IF matched IS NULL THEN
        RAISE EXCEPTION 'an item count changes only with its recorded reason'
            USING ERRCODE = '23514';
    END IF;
    UPDATE public.item_quantity_changes SET applied = true WHERE id = matched;
    RETURN NEW;
END;
$$;

CREATE TRIGGER items_quantity_sealed BEFORE UPDATE OF quantity ON public.items FOR EACH ROW EXECUTE FUNCTION public.stall_require_count_row();

ALTER TABLE public.items ENABLE ALWAYS TRIGGER items_quantity_sealed;

-- A change row is history. The one update allowed is the count trigger marking
-- it used, in the transaction that wrote it.
CREATE FUNCTION public.stall_reject_count_row_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'UPDATE'
       AND NOT OLD.applied AND NEW.applied
       AND OLD.written_xid = pg_current_xact_id()
       AND (NEW.id, NEW.item_id, NEW.vendor_id, NEW.old_quantity, NEW.new_quantity, NEW.ending, NEW.reason_id, NEW.journal_id, NEW.actor_kind, NEW.actor, NEW.changed_at, NEW.written_xid)
           IS NOT DISTINCT FROM
           (OLD.id, OLD.item_id, OLD.vendor_id, OLD.old_quantity, OLD.new_quantity, OLD.ending, OLD.reason_id, OLD.journal_id, OLD.actor_kind, OLD.actor, OLD.changed_at, OLD.written_xid) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'an item count change is history and cannot change'
        USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER item_quantity_changes_rewrite_sealed BEFORE UPDATE OR DELETE ON public.item_quantity_changes FOR EACH ROW EXECUTE FUNCTION public.stall_reject_count_row_rewrite();

ALTER TABLE public.item_quantity_changes ENABLE ALWAYS TRIGGER item_quantity_changes_rewrite_sealed;

CREATE TRIGGER item_quantity_changes_no_truncate BEFORE TRUNCATE ON public.item_quantity_changes FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.item_quantity_changes ENABLE ALWAYS TRIGGER item_quantity_changes_no_truncate;

-- A row that no count change used is refused at commit, so the history never
-- shows a change that did not happen.
CREATE FUNCTION public.stall_assert_count_row_used() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.item_quantity_changes WHERE id = NEW.id AND applied) THEN
        RAISE EXCEPTION 'an item count change was written but the count did not change'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER item_quantity_changes_used_sealed AFTER INSERT ON public.item_quantity_changes DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_count_row_used();

ALTER TABLE public.item_quantity_changes ENABLE ALWAYS TRIGGER item_quantity_changes_used_sealed;

-- The store's reasons are data. At least one stays switched on, and a reason
-- the history uses is never deleted.
CREATE FUNCTION public.stall_guard_quantity_reason() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.code IS DISTINCT FROM OLD.code THEN
        RAISE EXCEPTION 'a reason keeps its code'
            USING ERRCODE = '23514';
    END IF;
    IF TG_OP = 'DELETE' AND EXISTS (SELECT 1 FROM public.item_quantity_changes WHERE reason_id = OLD.id) THEN
        RAISE EXCEPTION 'That reason is in the count history. Switch it off instead.'
            USING ERRCODE = '23514';
    END IF;
    IF (TG_OP = 'DELETE' AND OLD.active) OR (TG_OP = 'UPDATE' AND OLD.active AND NOT NEW.active) THEN
        PERFORM 1 FROM public.quantity_reasons FOR UPDATE;
        IF NOT EXISTS (SELECT 1 FROM public.quantity_reasons WHERE active AND id <> OLD.id) THEN
            RAISE EXCEPTION 'Keep at least one reason switched on.'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER quantity_reasons_keep_sealed BEFORE UPDATE OR DELETE ON public.quantity_reasons FOR EACH ROW EXECUTE FUNCTION public.stall_guard_quantity_reason();

ALTER TABLE public.quantity_reasons ENABLE ALWAYS TRIGGER quantity_reasons_keep_sealed;

CREATE TRIGGER quantity_reasons_no_truncate BEFORE TRUNCATE ON public.quantity_reasons FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.quantity_reasons ENABLE ALWAYS TRIGGER quantity_reasons_no_truncate;

-- A count change by hand: staff on the item page, a vendor in the portal, or
-- the Close out vendor page. A lower count names one of the store's reasons
-- that this person may use. A higher count records Added more, or Found when
-- the piece had been marked missing or counted out by hand.
CREATE FUNCTION public.stall_change_item_quantity(target uuid, new_count integer, reason uuid, who_kind text, who text, acting_vendor uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    piece record;
    locked_seller uuid;
    chosen record;
    held integer;
    seller_active boolean;
    why text;
BEGIN
    IF who_kind IS NULL OR who_kind NOT IN ('staff', 'vendor') THEN
        RAISE EXCEPTION 'a count change names staff or a vendor'
            USING ERRCODE = '23514';
    END IF;
    IF who IS NULL OR btrim(who) = '' THEN
        RAISE EXCEPTION 'a count change names who made it'
            USING ERRCODE = '23514';
    END IF;
    IF new_count IS NULL OR new_count < 0 THEN
        RAISE EXCEPTION 'Enter a count of 0 or more.'
            USING ERRCODE = '23514';
    END IF;
    SELECT item.id, item.quantity, item.vendor_id INTO piece
    FROM public.items AS item
    WHERE item.id = target;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That item was not found.'
            USING ERRCODE = '23514';
    END IF;
    IF who_kind = 'vendor' AND (acting_vendor IS NULL OR piece.vendor_id IS DISTINCT FROM acting_vendor) THEN
        RAISE EXCEPTION 'That item is not yours.'
            USING ERRCODE = '23514';
    END IF;
    IF piece.vendor_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock_shared(87401, hashtext(piece.vendor_id::text));
    END IF;
    SELECT item.vendor_id INTO locked_seller
    FROM public.items AS item
    WHERE item.id = target
    FOR UPDATE;
    IF locked_seller IS DISTINCT FROM piece.vendor_id THEN
        RAISE EXCEPTION 'That item just changed. Try again.'
            USING ERRCODE = '40001';
    END IF;
    SELECT item.id, item.quantity, item.vendor_id INTO piece
    FROM public.items AS item
    WHERE item.id = target;
    IF new_count = piece.quantity THEN
        RETURN new_count;
    END IF;
    SELECT vendor.active INTO seller_active FROM public.vendors AS vendor WHERE vendor.id = piece.vendor_id;
    IF new_count > piece.quantity THEN
        IF reason IS NOT NULL THEN
            RAISE EXCEPTION 'a higher count takes no reason'
                USING ERRCODE = '23514';
        END IF;
        IF seller_active IS NOT DISTINCT FROM false THEN
            RAISE EXCEPTION '% has left the store. Choose another vendor.',
                (SELECT vendor.name FROM public.vendors AS vendor WHERE vendor.id = piece.vendor_id)
                USING ERRCODE = '23514';
        END IF;
        why := 'added';
        IF piece.quantity = 0 AND (
            EXISTS (SELECT 1 FROM public.floor_findings WHERE item_id = target AND kind = 'missing')
            OR EXISTS (SELECT 1 FROM public.item_quantity_changes WHERE item_id = target AND ending = 'by_hand')
        ) THEN
            why := 'found';
        END IF;
        RETURN public.stall_count_item(target, new_count - piece.quantity, why, NULL, NULL, who_kind, btrim(who));
    END IF;
    SELECT quantity_reason.id, quantity_reason.active, quantity_reason.vendor_may, quantity_reason.staff_may INTO chosen
    FROM public.quantity_reasons AS quantity_reason
    WHERE quantity_reason.id = reason;
    IF NOT FOUND OR NOT chosen.active
       OR (who_kind = 'vendor' AND NOT chosen.vendor_may)
       OR (who_kind = 'staff' AND NOT chosen.staff_may) THEN
        RAISE EXCEPTION 'Choose why there are fewer.'
            USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(sum(line.quantity), 0)::integer INTO held
    FROM public.ticket_lines AS line
    JOIN public.tickets AS ticket ON ticket.id = line.ticket_id
    WHERE line.item_id = target
      AND ticket.status IN ('open', 'parked', 'layaway');
    IF new_count < held THEN
        RAISE EXCEPTION '% of these % on an open, parked or layaway sale. Finish or remove that sale first.',
            held, CASE WHEN held = 1 THEN 'is' ELSE 'are' END
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_count_item(target, new_count - piece.quantity, 'by_hand', NULL, chosen.id, who_kind, btrim(who));
END;
$$;

-- D11: a piece left behind after a booth ends becomes store stock, only when the
-- owner has set a waiting time and it has passed.
CREATE FUNCTION public.stall_refuse_keeping_left_behind(target uuid, seller uuid, seller_name text, today date) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    wait smallint;
    last_end date;
BEGIN
    SELECT mall.abandon_wait_days INTO wait FROM public.mall;
    IF wait IS NULL THEN
        RAISE EXCEPTION 'Keeping left-behind items is off. Set the waiting days in Settings → Item counts first.'
            USING ERRCODE = '23514';
    END IF;
    IF NOT (SELECT store_stock_enabled FROM public.mall) THEN
        RAISE EXCEPTION 'Turn on store stock first.'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.booth_assignments AS assignment
        WHERE assignment.vendor_id = seller
          AND assignment.cancelled_on IS NULL
          AND (assignment.ends_on IS NULL OR assignment.ends_on >= today)
    ) THEN
        RAISE EXCEPTION '% still has a booth.', seller_name
            USING ERRCODE = '23514';
    END IF;
    SELECT max(assignment.ends_on) INTO last_end
    FROM public.booth_assignments AS assignment
    WHERE assignment.vendor_id = seller
      AND assignment.cancelled_on IS NULL;
    IF last_end IS NULL THEN
        RAISE EXCEPTION 'Only items left after a booth ends can be kept.'
            USING ERRCODE = '23514';
    END IF;
    IF last_end + wait > today THEN
        RAISE EXCEPTION 'The store can keep %''s items from %.', seller_name, to_char(last_end + wait, 'MM-DD-YYYY')
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.ticket_lines AS line
        JOIN public.tickets AS ticket ON ticket.id = line.ticket_id
        WHERE line.item_id = target
          AND ticket.status IN ('open', 'parked', 'layaway')
    ) THEN
        RAISE EXCEPTION 'That piece is on an open, parked or layaway sale.'
            USING ERRCODE = '23514';
    END IF;
END;
$$;

-- The seller lookup at the desk, in Instant Add and in the tag import.
CREATE VIEW public.active_sellers AS
    SELECT vendor.id, vendor.code, vendor.name
    FROM public.vendors AS vendor
    WHERE vendor.active;

REVOKE UPDATE ON TABLE public.items FROM stall_poster;

GRANT UPDATE (code, vendor_id, brand_id, description, price_minor, barcode, commission_bps, intake_on, expires_on, color_id, category_id, size_id, condition_id, department_id, has_photo, placement, cost_minor, held, sticker_printed_at, tax_exempt) ON TABLE public.items TO stall_poster;

GRANT SELECT ON TABLE public.item_quantity_changes TO stall_poster;

GRANT SELECT ON TABLE public.item_quantity_changes TO stall_backup;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.quantity_reasons TO stall_poster;

GRANT SELECT ON TABLE public.quantity_reasons TO stall_backup;

GRANT SELECT ON TABLE public.active_sellers TO stall_poster;

GRANT SELECT ON TABLE public.active_sellers TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_count_item(uuid, integer, text, uuid, uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_require_count_row() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_reject_count_row_rewrite() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_assert_count_row_used() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_guard_quantity_reason() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_refuse_keeping_left_behind(uuid, uuid, text, date) FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_change_item_quantity(uuid, integer, uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.stall_change_item_quantity(uuid, integer, uuid, text, text, uuid) TO stall_poster;

REVOKE ALL ON FUNCTION public.stall_apply_missed_sale() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_apply_store_use() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_assert_item_return() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_assert_sale_shape() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_restore_missed_sale() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_restore_on_hand() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_restore_store_use() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.stall_apply_disposition() FROM PUBLIC;

-- The count history in plain words, newest first on screens:
-- "Mary Smith: 3 → 2, Took it home, Nov 27, 2026 2:14 pm".
CREATE VIEW public.item_count_history AS
    SELECT change.id,
           change.item_id,
           change.vendor_id,
           change.changed_at,
           change.old_quantity,
           change.new_quantity,
           COALESCE(change.actor || ': ', '')
               || change.old_quantity || ' → ' || change.new_quantity || ', '
               || CASE change.ending
                      WHEN 'by_hand' THEN quantity_reason.label
                      WHEN 'sold' THEN 'Sold'
                      WHEN 'sale_undone' THEN 'Sale voided'
                      WHEN 'customer_return' THEN 'Customer brought it back'
                      WHEN 'customer_return_undone' THEN 'Return voided'
                      WHEN 'missed_sale' THEN 'Missed sale'
                      WHEN 'missed_sale_undone' THEN 'Missed sale voided'
                      WHEN 'store_use' THEN 'Store used it'
                      WHEN 'store_use_undone' THEN 'Store use voided'
                      WHEN 'returned_to_consignor' THEN 'Given back to the consignor'
                      WHEN 'added' THEN 'Added more'
                      WHEN 'found' THEN 'Found'
                  END
               || ', ' || to_char(change.changed_at AT TIME ZONE mall.time_zone, 'Mon FMDD, YYYY FMHH12:MI am') AS said
    FROM public.item_quantity_changes AS change
    LEFT JOIN public.quantity_reasons AS quantity_reason ON quantity_reason.id = change.reason_id
    CROSS JOIN public.mall;

GRANT SELECT ON TABLE public.item_count_history TO stall_poster;

GRANT SELECT ON TABLE public.item_count_history TO stall_backup;

-- A piece that turns up after its vendor has left is set aside and held for
-- them (decision 19). It is already at a count of zero, so nothing sells it.
CREATE FUNCTION public.stall_guard_held_piece() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    IF NEW.kind <> 'held' THEN
        RETURN NEW;
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM public.items AS item
        JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
        WHERE item.id = NEW.item_id
          AND NOT vendor.active
    ) THEN
        RAISE EXCEPTION 'Only a piece from a vendor who has left is held for them.'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.floor_findings AS finding
        WHERE finding.item_id = NEW.item_id
          AND finding.kind = 'held'
          AND NOT EXISTS (
              SELECT 1 FROM public.pickups AS pickup
              WHERE pickup.item_id = finding.item_id
                AND pickup.picked_up_on >= finding.noted_on
          )
    ) THEN
        RAISE EXCEPTION 'That piece is already held.'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER floor_findings_held_sealed BEFORE INSERT ON public.floor_findings FOR EACH ROW EXECUTE FUNCTION public.stall_guard_held_piece();

ALTER TABLE public.floor_findings ENABLE ALWAYS TRIGGER floor_findings_held_sealed;

-- Held pieces live in floor findings and pickups, so neither can be emptied.
CREATE TRIGGER floor_findings_no_truncate BEFORE TRUNCATE ON public.floor_findings FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.floor_findings ENABLE ALWAYS TRIGGER floor_findings_no_truncate;

CREATE TRIGGER pickups_no_truncate BEFORE TRUNCATE ON public.pickups FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.pickups ENABLE ALWAYS TRIGGER pickups_no_truncate;

REVOKE ALL ON FUNCTION public.stall_guard_held_piece() FROM PUBLIC;

-- Pieces held for vendors who have left, until the vendor collects them.
CREATE VIEW public.held_pieces AS
    SELECT finding.id AS finding_id,
           finding.item_id,
           item.vendor_id,
           item.code,
           item.description,
           finding.noted_on,
           finding.noted_by
    FROM public.floor_findings AS finding
    JOIN public.items AS item ON item.id = finding.item_id
    WHERE finding.kind = 'held'
      AND NOT EXISTS (
          SELECT 1 FROM public.pickups AS pickup
          WHERE pickup.item_id = finding.item_id
            AND pickup.picked_up_on >= finding.noted_on
      );

GRANT SELECT ON TABLE public.held_pieces TO stall_poster;

GRANT SELECT ON TABLE public.held_pieces TO stall_backup;

-- >>> vendor balances, phase 2: bad debt write-off and recovery (D4-D9)
-- A vendor's unpaid rent or returns become a loss only through the owner, with
-- a reason, after the store has applied what it owes them, once every debt is
-- old enough. It writes off exactly what is open. If they pay later, the owner
-- takes back up to what that write-off took, and the payment posts as usual.

ALTER TABLE public.mall
    ADD COLUMN write_off_wait_days integer DEFAULT 90 NOT NULL,
    ADD COLUMN deposit_covers_rent boolean DEFAULT false NOT NULL,
    ADD CONSTRAINT mall_write_off_wait_days_chk CHECK (((write_off_wait_days >= 0) AND (write_off_wait_days <= 3650)));

-- Who wrote off or took back, and why. Written only by stall_write_off and
-- stall_write_off_recover, in the journal's own transaction.
CREATE TABLE public.bad_debt_events (
    journal_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    kind text NOT NULL,
    written_off_journal uuid,
    reason text NOT NULL,
    owner_account uuid NOT NULL,
    owner_username text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    CONSTRAINT bad_debt_events_kind_chk CHECK (((kind = 'write_off'::text AND written_off_journal IS NULL) OR (kind = 'recovery'::text AND written_off_journal IS NOT NULL))),
    CONSTRAINT bad_debt_events_reason_chk CHECK (((reason = btrim(reason)) AND (reason <> ''::text) AND (char_length(reason) <= 500)))
);

ALTER TABLE ONLY public.bad_debt_events
    ADD CONSTRAINT bad_debt_events_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.bad_debt_events
    ADD CONSTRAINT bad_debt_events_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.bad_debt_events
    ADD CONSTRAINT bad_debt_events_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

ALTER TABLE ONLY public.bad_debt_events
    ADD CONSTRAINT bad_debt_events_written_off_journal_fkey FOREIGN KEY (written_off_journal) REFERENCES public.journals(id);

CREATE INDEX bad_debt_events_vendor_idx ON public.bad_debt_events USING btree (vendor_id, recorded_at);

CREATE FUNCTION public.stall_reject_bad_debt_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a write-off record is history and cannot change'
        USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER bad_debt_events_append_only_sealed BEFORE UPDATE OR DELETE ON public.bad_debt_events FOR EACH ROW EXECUTE FUNCTION public.stall_reject_bad_debt_rewrite();

ALTER TABLE public.bad_debt_events ENABLE ALWAYS TRIGGER bad_debt_events_append_only_sealed;

CREATE TRIGGER bad_debt_events_no_truncate BEFORE TRUNCATE ON public.bad_debt_events FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.bad_debt_events ENABLE ALWAYS TRIGGER bad_debt_events_no_truncate;

-- What a vendor owes the store, debt by debt: each stay's open rent (with its
-- late fees and extras) and the open returns. A debt is past due from the due
-- date of its newest live charge (oldest charges are paid first, so while any
-- of it is open, the newest charge is); it can be written off
-- write_off_wait_days after that.
CREATE FUNCTION public.stall_vendor_debts(target uuid, today date)
RETURNS TABLE(kind text, ref uuid, booth text, open_minor bigint, since date, eligible_on date)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT 'rent'::text,
           stay.id,
           booth.code,
           public.stall_assignment_open_rent(stay.id),
           moves.since,
           moves.since + mall.write_off_wait_days
    FROM public.booth_assignments AS stay
    JOIN public.booths AS booth ON booth.id = stay.booth_id
    CROSS JOIN public.mall
    CROSS JOIN LATERAL (
        -- Rent and late fees are due on their period's first day; anything
        -- else (an extra, money taken back after a write-off) on its own date.
        SELECT max(CASE WHEN move.source_type IN ('rent_charge', 'late_fee')
                        THEN public.stall_rent_move_period(move.source_type, move.posting_key, move.posting_date)
                        ELSE move.posting_date END) AS since
        FROM public.stall_vendor_rent_moves(target) AS move
        WHERE move.assignment_id = stay.id
          AND move.debit_minor > 0
          AND NOT move.undone
    ) AS moves
    WHERE stay.vendor_id = target
      AND public.stall_assignment_open_rent(stay.id) > 0
    UNION ALL
    SELECT 'clawback'::text,
           target,
           NULL::text,
           public.stall_vendor_open_clawback(target),
           (
               SELECT max(posted.posting_date)
               FROM public.journal_lines AS line
               JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_receivable'
               JOIN public.journals AS posted ON posted.id = line.journal_id
               WHERE line.subledger_type = 'vendor'
                 AND line.subledger_ref = target::text
                 AND line.debit_minor > 0
                 AND NOT posted.is_reversal
                 AND NOT EXISTS (SELECT 1 FROM public.journals AS reversal WHERE reversal.reverses_journal_id = posted.id)
           ),
           NULL::date
    FROM public.mall
    WHERE public.stall_vendor_open_clawback(target) > 0
$$;

-- The signed-in owner of this store, as platform.owners knows them.
CREATE FUNCTION public.stall_refuse_unless_owner(owner_account uuid, owner_username text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_schema text;
BEGIN
    SELECT namespace.nspname INTO mall_schema
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
    WHERE relation.oid = 'public.mall'::regclass;
    IF owner_account IS NULL OR owner_username IS NULL OR NOT EXISTS (
        SELECT 1
        FROM platform.owners AS owners
        JOIN platform.tenants AS tenants ON tenants.id = owners.tenant_id
        WHERE owners.id = owner_account
          AND owners.username = owner_username
          AND tenants.schema_name = mall_schema
    ) THEN
        RAISE EXCEPTION 'Only the owner can do that.'
            USING ERRCODE = '42501';
    END IF;
END;
$$;

-- D4. Writes off every debt the vendor owes, each in full, as bad debt. Owner
-- only, with a reason, after the store has applied what it owes them, once
-- every debt is old enough. Returns how many journals it posted.
CREATE FUNCTION public.stall_write_off(target_vendor uuid, reason text, owner_account uuid, owner_username text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    said text := btrim(COALESCE(reason, ''));
    seller text;
    owed_them bigint;
    deposit bigint;
    debt record;
    last_eligible date;
    ordinal bigint;
    posted uuid;
    done integer := 0;
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    IF said = '' THEN
        RAISE EXCEPTION 'Say why it is written off.'
            USING ERRCODE = '23514';
    END IF;
    IF char_length(said) > 500 THEN
        RAISE EXCEPTION 'Keep the reason to 500 letters or fewer.'
            USING ERRCODE = '23514';
    END IF;
    SELECT name INTO seller FROM public.vendors WHERE id = target_vendor;
    IF seller IS NULL THEN
        RAISE EXCEPTION 'That vendor was not found.'
            USING ERRCODE = '23514';
    END IF;
    -- Exclusive: no sale, payment or Make inactive for this vendor meanwhile.
    PERFORM pg_advisory_xact_lock(87401, hashtext(target_vendor::text));
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);

    owed_them := public.stall_vendor_open_payable(target_vendor);
    IF owed_them > 0 THEN
        RAISE EXCEPTION 'The store owes % %. Apply that first.', seller, public.stall_money_text(owed_them)
            USING ERRCODE = '23514';
    END IF;
    deposit := public.stall_vendor_deposit_held(target_vendor);
    IF deposit > 0 AND (SELECT booth_deposits_enabled AND deposit_covers_rent FROM public.mall) THEN
        RAISE EXCEPTION 'The store holds a % booth deposit for %. Apply it to the rent first.', public.stall_money_text(deposit), seller
            USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.stall_vendor_debts(target_vendor, today)) THEN
        RAISE EXCEPTION '% owes nothing to write off.', seller
            USING ERRCODE = '23514';
    END IF;
    SELECT max(listed.eligible_on) INTO last_eligible
    FROM public.stall_vendor_debts(target_vendor, today) AS listed;
    IF last_eligible > today THEN
        RAISE EXCEPTION '%''s debts can be written off from %.', seller, to_char(last_eligible, 'MM-DD-YYYY')
            USING ERRCODE = '23514';
    END IF;

    FOR debt IN SELECT * FROM public.stall_vendor_debts(target_vendor, today) ORDER BY kind DESC, booth LOOP
        SELECT count(*) INTO ordinal
        FROM public.journals AS earlier
        WHERE earlier.source_type = debt.kind || '_write_off'
          AND earlier.source_reference = debt.ref::text
          AND NOT earlier.is_reversal;
        IF debt.kind = 'rent' THEN
            posted := public.stall_post_lines(
                'rent_write_off:' || debt.ref::text || ':' || ordinal, today, 'rent_write_off', debt.ref::text,
                'Written off: ' || said,
                jsonb_build_array(
                    public.stall_line('bad_debt_expense', debt.open_minor, 0),
                    public.stall_line('booth_rent_receivable', 0, debt.open_minor, 'assignment', debt.ref::text)
                )
            );
        ELSE
            posted := public.stall_post_lines(
                'clawback_write_off:' || debt.ref::text || ':' || ordinal, today, 'clawback_write_off', debt.ref::text,
                'Written off: ' || said,
                jsonb_build_array(
                    public.stall_line('bad_debt_expense', debt.open_minor, 0),
                    public.stall_line('vendor_receivable', 0, debt.open_minor, 'vendor', debt.ref::text)
                )
            );
        END IF;
        INSERT INTO public.bad_debt_events (journal_id, vendor_id, kind, reason, owner_account, owner_username)
        VALUES (posted, target_vendor, 'write_off', said, owner_account, owner_username);
        done := done + 1;
    END LOOP;
    RETURN done;
END;
$$;

-- D5. The vendor pays after a write-off: the owner takes back up to what that
-- write-off took, less what was already taken back, dated today. The payment
-- then posts as an ordinary rent payment or returns repayment.
CREATE FUNCTION public.stall_write_off_recover(written_off uuid, amount_minor bigint, owner_account uuid, owner_username text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    original record;
    seller uuid;
    took bigint;
    back bigint;
    ordinal bigint;
    posted uuid;
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    SELECT posted_journal.id, posted_journal.source_type, posted_journal.source_reference, event.vendor_id
    INTO original
    FROM public.journals AS posted_journal
    JOIN public.bad_debt_events AS event ON event.journal_id = posted_journal.id AND event.kind = 'write_off'
    WHERE posted_journal.id = written_off;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That write-off was not found.'
            USING ERRCODE = '23514';
    END IF;
    seller := original.vendor_id;
    PERFORM pg_advisory_xact_lock(87401, hashtext(seller::text));
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);

    SELECT COALESCE(sum(line.debit_minor), 0) INTO took
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'bad_debt_expense'
    WHERE line.journal_id = written_off;
    SELECT COALESCE(sum(line.credit_minor), 0) INTO back
    FROM public.bad_debt_events AS event
    JOIN public.journal_lines AS line ON line.journal_id = event.journal_id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'bad_debt_recovered'
    WHERE event.written_off_journal = written_off;
    IF amount_minor IS NULL OR amount_minor < 1 THEN
        RAISE EXCEPTION 'Enter the amount they paid.'
            USING ERRCODE = '23514';
    END IF;
    IF amount_minor > took - back THEN
        RAISE EXCEPTION 'You can take back up to % for this write-off.', public.stall_money_text(took - back)
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*) INTO ordinal
    FROM public.bad_debt_events AS event
    WHERE event.written_off_journal = written_off;
    IF original.source_type = 'rent_write_off' THEN
        posted := public.stall_post_lines(
            'rent_write_off_recovery:' || written_off::text || ':' || ordinal, today, 'rent_write_off_recovery', original.source_reference,
            'Taken back after a write-off',
            jsonb_build_array(
                public.stall_line('booth_rent_receivable', amount_minor, 0, 'assignment', original.source_reference),
                public.stall_line('bad_debt_recovered', 0, amount_minor)
            )
        );
    ELSE
        posted := public.stall_post_lines(
            'clawback_write_off_recovery:' || written_off::text || ':' || ordinal, today, 'clawback_write_off_recovery', original.source_reference,
            'Taken back after a write-off',
            jsonb_build_array(
                public.stall_line('vendor_receivable', amount_minor, 0, 'vendor', original.source_reference),
                public.stall_line('bad_debt_recovered', 0, amount_minor)
            )
        );
    END IF;
    INSERT INTO public.bad_debt_events (journal_id, vendor_id, kind, written_off_journal, reason, owner_account, owner_username)
    VALUES (posted, seller, 'recovery', written_off, 'Paid after the write-off', owner_account, owner_username);
    RETURN posted;
END;
$$;

-- The four journal kinds have one shape each, come only from the two
-- functions above (their event row is written in the same transaction), and
-- are never voided: a recovery is the only way back.
CREATE FUNCTION public.stall_assert_bad_debt() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    event record;
    parts text[];
    receivable text;
    kind text;
    total bigint;
    shaped integer;
    line_count integer;
    took bigint;
    back bigint;
BEGIN
    IF NEW.source_type NOT IN ('rent_write_off', 'clawback_write_off', 'rent_write_off_recovery', 'clawback_write_off_recovery') THEN
        RETURN NULL;
    END IF;
    IF NEW.is_reversal THEN
        RAISE EXCEPTION 'a write-off is not voided; take the money back instead'
            USING ERRCODE = '23514';
    END IF;
    SELECT * INTO event FROM public.bad_debt_events WHERE journal_id = NEW.id;
    IF NOT FOUND OR event.written_xid <> pg_current_xact_id() THEN
        RAISE EXCEPTION 'a write-off posts only through the owner''s write-off'
            USING ERRCODE = '23514';
    END IF;
    receivable := CASE WHEN NEW.source_type LIKE 'rent_%' THEN 'booth_rent_receivable' ELSE 'vendor_receivable' END;
    kind := CASE WHEN NEW.source_type LIKE 'rent_%' THEN 'assignment' ELSE 'vendor' END;
    parts := string_to_array(NEW.posting_key, ':');
    SELECT count(*) INTO line_count FROM public.journal_lines WHERE journal_id = NEW.id;
    IF NEW.source_type LIKE '%_recovery' THEN
        IF event.kind <> 'recovery' OR cardinality(parts) <> 3 OR parts[1] <> NEW.source_type
           OR parts[2] <> event.written_off_journal::text
           OR parts[3] <> (SELECT count(*)::text FROM public.bad_debt_events AS earlier
                           WHERE earlier.written_off_journal = event.written_off_journal AND earlier.journal_id <> NEW.id
                             AND earlier.recorded_at < event.recorded_at) THEN
            RAISE EXCEPTION 'a recovery posting key names its write-off and count'
                USING ERRCODE = '23514';
        END IF;
        total := NEW.debit_total_minor;
        SELECT count(*) INTO shaped
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND ((role.role = receivable AND line.debit_minor = total AND line.credit_minor = 0
                AND line.subledger_type = kind AND line.subledger_ref = NEW.source_reference)
               OR (role.role = 'bad_debt_recovered' AND line.credit_minor = total AND line.debit_minor = 0 AND line.subledger_type IS NULL));
        SELECT COALESCE(sum(line.debit_minor), 0) INTO took
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'bad_debt_expense'
        JOIN public.journals AS original ON original.id = line.journal_id
        WHERE line.journal_id = event.written_off_journal
          AND original.source_reference = NEW.source_reference
          AND original.source_type || '_recovery' = NEW.source_type;
        SELECT COALESCE(sum(line.credit_minor), 0) INTO back
        FROM public.bad_debt_events AS earlier
        JOIN public.journal_lines AS line ON line.journal_id = earlier.journal_id
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'bad_debt_recovered'
        WHERE earlier.written_off_journal = event.written_off_journal;
        IF line_count <> 2 OR shaped <> 2 OR total < 1 OR back > took THEN
            RAISE EXCEPTION 'a recovery takes back no more than its write-off took'
                USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
    END IF;
    IF event.kind <> 'write_off' OR cardinality(parts) <> 3 OR parts[1] <> NEW.source_type
       OR parts[2] <> NEW.source_reference
       OR parts[3] <> (SELECT count(*)::text FROM public.journals AS earlier
                       WHERE earlier.source_type = NEW.source_type AND earlier.source_reference = NEW.source_reference
                         AND NOT earlier.is_reversal AND earlier.id <> NEW.id AND earlier.journal_no < NEW.journal_no) THEN
        RAISE EXCEPTION 'a write-off posting key names its debt and count'
            USING ERRCODE = '23514';
    END IF;
    total := NEW.debit_total_minor;
    SELECT count(*) INTO shaped
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND ((role.role = 'bad_debt_expense' AND line.debit_minor = total AND line.credit_minor = 0 AND line.subledger_type IS NULL)
           OR (role.role = receivable AND line.credit_minor = total AND line.debit_minor = 0
               AND line.subledger_type = kind AND line.subledger_ref = NEW.source_reference));
    IF line_count <> 2 OR shaped <> 2 OR total < 1 THEN
        RAISE EXCEPTION 'a write-off debits bad debt and credits that one receivable'
            USING ERRCODE = '23514';
    END IF;
    IF (CASE WHEN kind = 'assignment' THEN public.stall_assignment_open_rent(NEW.source_reference::uuid)
             ELSE public.stall_vendor_open_clawback(NEW.source_reference::uuid) END) <> 0 THEN
        RAISE EXCEPTION 'a write-off takes exactly what is open'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER journals_bad_debt_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_bad_debt();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_bad_debt_sealed;

-- D7. Each write-off for a vendor, with what was taken back so far.
CREATE FUNCTION public.stall_vendor_write_offs(target uuid)
RETURNS TABLE(journal_id uuid, posting_date date, kind text, booth text, amount_minor bigint, recovered_minor bigint, reason text, who text, said text)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT listed.journal_id, listed.posting_date, listed.kind, listed.booth, listed.amount_minor,
           listed.recovered_minor, listed.reason, listed.who,
           'Written off ' || public.stall_money_text(listed.amount_minor) || ' on '
               || to_char(listed.posting_date, 'Mon FMDD, YYYY') || ': ' || listed.reason
               || CASE WHEN listed.reason ~ '[.!?]$' THEN '' ELSE '.' END
               || CASE WHEN listed.recovered_minor > 0
                       THEN ' Taken back so far: ' || public.stall_money_text(listed.recovered_minor) || '.'
                       ELSE '' END
    FROM (
    SELECT posted.id,
           posted.posting_date,
           CASE posted.source_type WHEN 'rent_write_off' THEN 'rent' ELSE 'clawback' END,
           booth.code,
           posted.debit_total_minor,
           COALESCE((
               SELECT sum(back.debit_total_minor)::bigint
               FROM public.bad_debt_events AS recovery
               JOIN public.journals AS back ON back.id = recovery.journal_id
               WHERE recovery.written_off_journal = posted.id
           ), 0),
           event.reason,
           event.owner_username,
           posted.journal_no
    FROM public.bad_debt_events AS event
    JOIN public.journals AS posted ON posted.id = event.journal_id
    LEFT JOIN public.booth_assignments AS stay ON posted.source_type = 'rent_write_off' AND stay.id::text = posted.source_reference
    LEFT JOIN public.booths AS booth ON booth.id = stay.booth_id
    WHERE event.vendor_id = target
      AND event.kind = 'write_off'
    ) AS listed (journal_id, posting_date, kind, booth, amount_minor, recovered_minor, reason, who, journal_no)
    ORDER BY listed.posting_date, listed.journal_no
$$;

-- D9. The Bad debts report: every write-off in the range, with who, why, and
-- what has been taken back since.
CREATE FUNCTION public.stall_bad_debts(from_date date, to_date date)
RETURNS TABLE(journal_id uuid, posting_date date, vendor_id uuid, vendor text, booth text, kind text, amount_minor bigint, recovered_minor bigint, reason text, who text)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT listed.journal_id, listed.posting_date, vendor.id, vendor.name, listed.booth, listed.kind,
           listed.amount_minor, listed.recovered_minor, listed.reason, listed.who
    FROM public.vendors AS vendor
    CROSS JOIN LATERAL public.stall_vendor_write_offs(vendor.id) AS listed
    WHERE listed.posting_date BETWEEN from_date AND to_date
    ORDER BY listed.posting_date, vendor.name, listed.booth NULLS LAST
$$;

GRANT SELECT ON TABLE public.bad_debt_events TO stall_poster;

GRANT SELECT ON TABLE public.bad_debt_events TO stall_backup;

REVOKE ALL ON FUNCTION public.stall_vendor_debts(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_debts(uuid, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_debts(uuid, date) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_refuse_unless_owner(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_write_off(uuid, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_write_off(uuid, text, uuid, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_write_off_recover(uuid, bigint, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_write_off_recover(uuid, bigint, uuid, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_assert_bad_debt() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_reject_bad_debt_rewrite() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_vendor_write_offs(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_write_offs(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_write_offs(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_bad_debts(date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_bad_debts(date, date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_bad_debts(date, date) TO stall_backup;

-- >>> vendor balances, phase 3: unclaimed vendor money
-- Money the store owes a vendor it cannot reach is not store income. After the
-- dormancy days with no movement, the owner moves it to a liability that still
-- names the vendor; the vendor can then be made inactive. Later the vendor is
-- paid from it, or it is sent to the state with the state's reference.

ALTER TABLE public.mall
    ADD COLUMN unclaimed_dormancy_days integer DEFAULT 1095 NOT NULL,
    ADD CONSTRAINT mall_unclaimed_dormancy_days_chk CHECK (((unclaimed_dormancy_days >= 0) AND (unclaimed_dormancy_days <= 3650)));

CREATE TABLE public.unclaimed_events (
    journal_id uuid NOT NULL,
    vendor_id uuid NOT NULL,
    kind text NOT NULL,
    reason text NOT NULL,
    reference text,
    owner_account uuid NOT NULL,
    owner_username text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    CONSTRAINT unclaimed_events_kind_chk CHECK ((kind = ANY (ARRAY['move'::text, 'payout'::text, 'remittance'::text]))),
    CONSTRAINT unclaimed_events_reason_chk CHECK (((reason = btrim(reason)) AND (reason <> ''::text) AND (char_length(reason) <= 500))),
    CONSTRAINT unclaimed_events_reference_chk CHECK (((reference IS NULL) OR ((reference = btrim(reference)) AND (reference <> ''::text) AND (char_length(reference) <= 80)))),
    CONSTRAINT unclaimed_events_remittance_chk CHECK (((kind <> 'remittance'::text) OR (reference IS NOT NULL)))
);

ALTER TABLE ONLY public.unclaimed_events
    ADD CONSTRAINT unclaimed_events_pkey PRIMARY KEY (journal_id);

ALTER TABLE ONLY public.unclaimed_events
    ADD CONSTRAINT unclaimed_events_journal_id_fkey FOREIGN KEY (journal_id) REFERENCES public.journals(id);

ALTER TABLE ONLY public.unclaimed_events
    ADD CONSTRAINT unclaimed_events_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);

CREATE INDEX unclaimed_events_vendor_idx ON public.unclaimed_events USING btree (vendor_id, recorded_at);

CREATE FUNCTION public.stall_reject_unclaimed_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'an unclaimed money record is history and cannot change'
        USING ERRCODE = '23514';
END;
$$;

CREATE TRIGGER unclaimed_events_append_only_sealed BEFORE UPDATE OR DELETE ON public.unclaimed_events FOR EACH ROW EXECUTE FUNCTION public.stall_reject_unclaimed_rewrite();

ALTER TABLE public.unclaimed_events ENABLE ALWAYS TRIGGER unclaimed_events_append_only_sealed;

CREATE TRIGGER unclaimed_events_no_truncate BEFORE TRUNCATE ON public.unclaimed_events FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();

ALTER TABLE public.unclaimed_events ENABLE ALWAYS TRIGGER unclaimed_events_no_truncate;

-- What the store holds as unclaimed money for a vendor.
CREATE FUNCTION public.stall_vendor_unclaimed(target uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT COALESCE(sum(line.credit_minor - line.debit_minor), 0)::bigint
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'unclaimed_property_payable'
    WHERE line.subledger_type = 'vendor'
      AND line.subledger_ref = target::text
$$;

-- What the store owes a vendor, since when nothing has moved on it, and when
-- it can be moved to unclaimed money.
CREATE FUNCTION public.stall_vendor_unpaid(target uuid)
RETURNS TABLE(owed_minor bigint, since date, movable_on date, held_minor bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT public.stall_vendor_open_payable(target),
           last_move.since,
           last_move.since + mall.unclaimed_dormancy_days,
           public.stall_vendor_unclaimed(target)
    FROM public.mall
    CROSS JOIN LATERAL (
        SELECT max(posted.posting_date) AS since
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
        JOIN public.journals AS posted ON posted.id = line.journal_id
        WHERE line.subledger_type = 'vendor'
          AND line.subledger_ref = target::text
    ) AS last_move
$$;

-- Moves everything the store owes the vendor to unclaimed money. Owner only,
-- with a reason, once nothing has moved on it for the dormancy days.
CREATE FUNCTION public.stall_move_to_unclaimed(target_vendor uuid, reason text, owner_account uuid, owner_username text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    said text := btrim(COALESCE(reason, ''));
    seller text;
    unpaid record;
    ordinal bigint;
    posted uuid;
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    IF said = '' THEN
        RAISE EXCEPTION 'Say why the store cannot pay them.'
            USING ERRCODE = '23514';
    END IF;
    IF char_length(said) > 500 THEN
        RAISE EXCEPTION 'Keep the reason to 500 letters or fewer.'
            USING ERRCODE = '23514';
    END IF;
    SELECT name INTO seller FROM public.vendors WHERE id = target_vendor;
    IF seller IS NULL THEN
        RAISE EXCEPTION 'That vendor was not found.'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(87401, hashtext(target_vendor::text));
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
    SELECT * INTO unpaid FROM public.stall_vendor_unpaid(target_vendor);
    IF unpaid.owed_minor <= 0 THEN
        RAISE EXCEPTION 'The store owes % nothing.', seller
            USING ERRCODE = '23514';
    END IF;
    IF unpaid.movable_on > today THEN
        RAISE EXCEPTION 'What the store owes % can be moved to unclaimed money from %.', seller, to_char(unpaid.movable_on, 'MM-DD-YYYY')
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*) INTO ordinal FROM public.journals WHERE source_type = 'payable_to_unclaimed' AND source_reference = target_vendor::text;
    posted := public.stall_post_lines(
        'payable_to_unclaimed:' || target_vendor::text || ':' || ordinal, today, 'payable_to_unclaimed', target_vendor::text,
        'Moved to unclaimed money: ' || said,
        jsonb_build_array(
            public.stall_line('vendor_payable', unpaid.owed_minor, 0, 'vendor', target_vendor::text),
            public.stall_line('unclaimed_property_payable', 0, unpaid.owed_minor, 'vendor', target_vendor::text)
        )
    );
    INSERT INTO public.unclaimed_events (journal_id, vendor_id, kind, reason, owner_account, owner_username)
    VALUES (posted, target_vendor, 'move', said, owner_account, owner_username);
    RETURN posted;
END;
$$;

-- The vendor turns up: pay them from unclaimed money, in cash on the open
-- register (PHP links the drawer) or by check from the bank.
CREATE FUNCTION public.stall_unclaimed_pay(target_vendor uuid, amount_minor bigint, way text, check_number text, owner_account uuid, owner_username text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    held bigint;
    ordinal bigint;
    posted uuid;
    number text := NULLIF(btrim(COALESCE(check_number, '')), '');
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    IF way IS NULL OR way NOT IN ('cash', 'check') THEN
        RAISE EXCEPTION 'Choose how they are paid.'
            USING ERRCODE = '23514';
    END IF;
    IF way = 'check' AND number IS NULL THEN
        RAISE EXCEPTION 'Enter the check number.'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(87401, hashtext(target_vendor::text));
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
    held := public.stall_vendor_unclaimed(target_vendor);
    IF amount_minor IS NULL OR amount_minor < 1 THEN
        RAISE EXCEPTION 'Enter the amount.'
            USING ERRCODE = '23514';
    END IF;
    IF amount_minor > held THEN
        RAISE EXCEPTION 'The store holds % for them.', public.stall_money_text(held)
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*) INTO ordinal FROM public.journals WHERE source_type = 'unclaimed_payout' AND source_reference = target_vendor::text;
    posted := public.stall_post_lines(
        'unclaimed_payout:' || target_vendor::text || ':' || ordinal, today, 'unclaimed_payout', target_vendor::text,
        CASE WHEN way = 'cash' THEN 'Unclaimed money paid in cash' ELSE 'Unclaimed money paid by check ' || number END,
        jsonb_build_array(
            public.stall_line('unclaimed_property_payable', amount_minor, 0, 'vendor', target_vendor::text),
            public.stall_line(CASE WHEN way = 'cash' THEN 'cash' ELSE 'bank' END, 0, amount_minor)
        )
    );
    INSERT INTO public.unclaimed_events (journal_id, vendor_id, kind, reason, reference, owner_account, owner_username)
    VALUES (posted, target_vendor, 'payout', 'They came back', number, owner_account, owner_username);
    RETURN posted;
END;
$$;

-- Sent to the state as unclaimed property, with the state's reference.
CREATE FUNCTION public.stall_unclaimed_remit(target_vendor uuid, amount_minor bigint, state_reference text, owner_account uuid, owner_username text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    today date;
    held bigint;
    ordinal bigint;
    posted uuid;
    reference text := NULLIF(btrim(COALESCE(state_reference, '')), '');
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    IF reference IS NULL THEN
        RAISE EXCEPTION 'Enter the state''s report number.'
            USING ERRCODE = '23514';
    END IF;
    IF char_length(reference) > 80 THEN
        RAISE EXCEPTION 'Keep the report number to 80 letters or fewer.'
            USING ERRCODE = '23514';
    END IF;
    PERFORM pg_advisory_xact_lock(87401, hashtext(target_vendor::text));
    today := (SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date FROM public.mall);
    held := public.stall_vendor_unclaimed(target_vendor);
    IF amount_minor IS NULL OR amount_minor < 1 THEN
        RAISE EXCEPTION 'Enter the amount.'
            USING ERRCODE = '23514';
    END IF;
    IF amount_minor > held THEN
        RAISE EXCEPTION 'The store holds % for them.', public.stall_money_text(held)
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*) INTO ordinal FROM public.journals WHERE source_type = 'unclaimed_remittance' AND source_reference = target_vendor::text;
    posted := public.stall_post_lines(
        'unclaimed_remittance:' || target_vendor::text || ':' || ordinal, today, 'unclaimed_remittance', target_vendor::text,
        'Sent to the state as unclaimed property, report ' || reference,
        jsonb_build_array(
            public.stall_line('unclaimed_property_payable', amount_minor, 0, 'vendor', target_vendor::text),
            public.stall_line('bank', 0, amount_minor)
        )
    );
    INSERT INTO public.unclaimed_events (journal_id, vendor_id, kind, reason, reference, owner_account, owner_username)
    VALUES (posted, target_vendor, 'remittance', 'Sent to the state', reference, owner_account, owner_username);
    RETURN posted;
END;
$$;

-- The three kinds have one shape each, come only from the functions above,
-- never go below zero for the vendor, and are never voided.
CREATE FUNCTION public.stall_assert_unclaimed() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    event record;
    total bigint;
    shaped integer;
    line_count integer;
    other_role text;
BEGIN
    IF NEW.source_type NOT IN ('payable_to_unclaimed', 'unclaimed_payout', 'unclaimed_remittance') THEN
        RETURN NULL;
    END IF;
    IF NEW.is_reversal THEN
        RAISE EXCEPTION 'unclaimed money is not voided'
            USING ERRCODE = '23514';
    END IF;
    SELECT * INTO event FROM public.unclaimed_events WHERE journal_id = NEW.id;
    IF NOT FOUND OR event.written_xid <> pg_current_xact_id() OR event.vendor_id::text <> NEW.source_reference
       OR event.kind <> (CASE NEW.source_type WHEN 'payable_to_unclaimed' THEN 'move' WHEN 'unclaimed_payout' THEN 'payout' ELSE 'remittance' END) THEN
        RAISE EXCEPTION 'unclaimed money moves only through the owner''s unclaimed money steps'
            USING ERRCODE = '23514';
    END IF;
    IF NEW.posting_key <> NEW.source_type || ':' || NEW.source_reference || ':' || (
        SELECT count(*) FROM public.journals AS earlier
        WHERE earlier.source_type = NEW.source_type AND earlier.source_reference = NEW.source_reference
          AND earlier.id <> NEW.id AND earlier.journal_no < NEW.journal_no
    ) THEN
        RAISE EXCEPTION 'an unclaimed money posting key names its vendor and count'
            USING ERRCODE = '23514';
    END IF;
    total := NEW.debit_total_minor;
    SELECT count(*) INTO line_count FROM public.journal_lines WHERE journal_id = NEW.id;
    IF NEW.source_type = 'payable_to_unclaimed' THEN
        SELECT count(*) INTO shaped
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id
        WHERE line.journal_id = NEW.id
          AND line.subledger_type = 'vendor' AND line.subledger_ref = NEW.source_reference
          AND ((role.role = 'vendor_payable' AND line.debit_minor = total AND line.credit_minor = 0)
               OR (role.role = 'unclaimed_property_payable' AND line.credit_minor = total AND line.debit_minor = 0));
        IF line_count <> 2 OR shaped <> 2 OR total < 1 OR public.stall_vendor_open_payable(NEW.source_reference::uuid) <> 0 THEN
            RAISE EXCEPTION 'a move to unclaimed money takes exactly what the store owes'
                USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
    END IF;
    other_role := CASE WHEN NEW.source_type = 'unclaimed_remittance' THEN 'bank' ELSE NULL END;
    SELECT count(*) INTO shaped
    FROM public.journal_lines AS line
    JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id
      AND ((role.role = 'unclaimed_property_payable' AND line.debit_minor = total AND line.credit_minor = 0
            AND line.subledger_type = 'vendor' AND line.subledger_ref = NEW.source_reference)
           OR (role.role = COALESCE(other_role, role.role) AND role.role IN ('cash', 'bank')
               AND line.credit_minor = total AND line.debit_minor = 0 AND line.subledger_type IS NULL));
    IF line_count <> 2 OR shaped <> 2 OR total < 1 OR public.stall_vendor_unclaimed(NEW.source_reference::uuid) < 0 THEN
        RAISE EXCEPTION 'unclaimed money is paid out only up to what is held'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'cash'
        WHERE line.journal_id = NEW.id
    ) AND NOT EXISTS (SELECT 1 FROM public.register_session_posts WHERE journal_id = NEW.id) THEN
        RAISE EXCEPTION 'a drawer journal needs an open register'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER journals_unclaimed_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_unclaimed();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_unclaimed_sealed;

-- The yearly state filing: what is held for each vendor, since when, and how
-- old it is, with what was paid out and sent so far.
CREATE FUNCTION public.stall_unclaimed_balances(today date)
RETURNS TABLE(vendor_id uuid, vendor text, code text, moved_on date, moved_minor bigint, paid_minor bigint, remitted_minor bigint, held_minor bigint, days_held integer, remitted_refs text)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT vendor.id, vendor.name, vendor.code,
           min(posted.posting_date) FILTER (WHERE event.kind = 'move'),
           COALESCE(sum(posted.debit_total_minor) FILTER (WHERE event.kind = 'move'), 0)::bigint,
           COALESCE(sum(posted.debit_total_minor) FILTER (WHERE event.kind = 'payout'), 0)::bigint,
           COALESCE(sum(posted.debit_total_minor) FILTER (WHERE event.kind = 'remittance'), 0)::bigint,
           public.stall_vendor_unclaimed(vendor.id),
           (today - min(posted.posting_date) FILTER (WHERE event.kind = 'move'))::integer,
           string_agg(event.reference, ', ' ORDER BY posted.posting_date) FILTER (WHERE event.kind = 'remittance')
    FROM public.unclaimed_events AS event
    JOIN public.journals AS posted ON posted.id = event.journal_id
    JOIN public.vendors AS vendor ON vendor.id = event.vendor_id
    GROUP BY vendor.id, vendor.name, vendor.code
    ORDER BY min(posted.posting_date), vendor.name
$$;

GRANT SELECT ON TABLE public.unclaimed_events TO stall_poster;
GRANT SELECT ON TABLE public.unclaimed_events TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_reject_unclaimed_rewrite() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_assert_unclaimed() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_vendor_unclaimed(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_unclaimed(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_unclaimed(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_vendor_unpaid(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_vendor_unpaid(uuid) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_vendor_unpaid(uuid) TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_move_to_unclaimed(uuid, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_move_to_unclaimed(uuid, text, uuid, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_unclaimed_pay(uuid, bigint, text, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_unclaimed_pay(uuid, bigint, text, text, uuid, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_unclaimed_remit(uuid, bigint, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_unclaimed_remit(uuid, bigint, text, uuid, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_unclaimed_balances(date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_unclaimed_balances(date) TO stall_poster;
GRANT EXECUTE ON FUNCTION public.stall_unclaimed_balances(date) TO stall_backup;

-- T2 (audit 2026-11-27, owner 2026-11-28). Sold but not rung up: the
-- customer paid for a tagged piece and the cashier never rang it, so the store
-- has the money and owes the vendor their share. It is the store's own
-- mistake only: the vendor carries theft and loss ("Lost or stolen" on the
-- count), so the piece must be tagged, still counted, and the owner alone
-- posts it, with a note of what happened. The database finds the piece and its
-- vendor, works out the share from the rate it keeps, and posts the journal
-- and its missed_sales row itself. stall_apply_missed_sale still checks the
-- lines and takes the piece off the count, as a second line of defense.
CREATE FUNCTION public.stall_missed_sale_quote(tag_code text, price bigint) RETURNS TABLE (
    item_id uuid, vendor_id uuid, vendor_name text, description text, share_minor bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    wanted text := btrim(COALESCE(tag_code, ''));
    piece_row record;
BEGIN
    IF wanted = '' THEN
        RAISE EXCEPTION 'Type the tag of the piece that was sold.'
            USING ERRCODE = '23514';
    END IF;
    SELECT item.id AS piece, item.vendor_id AS seller, vendor.name AS seller_name, item.description AS said,
           item.placement, item.quantity,
           COALESCE(item.commission_bps, vendor.commission_bps, mall.commission_bps) AS rate
    INTO piece_row
    FROM public.items AS item
    LEFT JOIN public.vendors AS vendor ON vendor.id = item.vendor_id
    CROSS JOIN public.mall AS mall
    WHERE lower(item.code) = lower(wanted);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No piece has that tag.'
            USING ERRCODE = '23514';
    END IF;
    IF piece_row.placement = 'store' OR piece_row.seller IS NULL THEN
        RAISE EXCEPTION 'That piece is the store''s own, so no vendor is owed.'
            USING ERRCODE = '23514';
    END IF;
    IF piece_row.quantity < 1 THEN
        RAISE EXCEPTION 'That piece is no longer counted, so it cannot be paid as sold.'
            USING ERRCODE = '23514';
    END IF;
    IF price IS NULL OR price < 1 THEN
        RAISE EXCEPTION 'a missed sale owes the vendor'
            USING ERRCODE = '23514';
    END IF;
    item_id := piece_row.piece;
    vendor_id := piece_row.seller;
    vendor_name := piece_row.seller_name;
    description := piece_row.said;
    share_minor := price - public.stall_half_up(price, piece_row.rate);
    IF share_minor IS NULL OR share_minor < 1 THEN
        RAISE EXCEPTION 'a missed sale owes the vendor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEXT;
END;
$$;

-- The form token makes a second press of the button return the same journal.
CREATE FUNCTION public.stall_post_missed_sale(
    tag_code text, price bigint, on_date date, said text, token text, owner_account uuid, owner_username text
) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    what text := btrim(COALESCE(said, ''));
    quoted record;
    posted uuid;
BEGIN
    PERFORM public.stall_refuse_unless_owner(owner_account, owner_username);
    IF what = '' THEN
        RAISE EXCEPTION 'Say what happened.'
            USING ERRCODE = '23514';
    END IF;
    IF token IS NULL OR token !~ '^[0-9a-f]{32}$' THEN
        RAISE EXCEPTION 'this form has expired'
            USING ERRCODE = '23514';
    END IF;
    SELECT journal.id INTO posted
    FROM public.journals AS journal
    WHERE journal.posting_key = 'missed-sale:' || token;
    IF posted IS NOT NULL THEN
        RETURN posted;
    END IF;
    SELECT quote.* INTO quoted FROM public.stall_missed_sale_quote(tag_code, price) AS quote;
    posted := public.stall_post_lines(
        'missed-sale:' || token, on_date, 'missed_sale', token, 'Sold but not rung up',
        jsonb_build_array(
            public.stall_line('operating_expense', quoted.share_minor, 0),
            public.stall_line('vendor_payable', 0, quoted.share_minor, 'vendor', quoted.vendor_id::text)
        )
    );
    INSERT INTO public.missed_sales (journal_id, vendor_id, item_id, price_minor, description, memo)
    VALUES (posted, quoted.vendor_id, quoted.item_id, price, quoted.description, what);
    RETURN posted;
END;
$$;

REVOKE ALL ON FUNCTION public.stall_missed_sale_quote(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_missed_sale_quote(text, bigint) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_post_missed_sale(text, bigint, date, text, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_post_missed_sale(text, bigint, date, text, text, uuid, text) TO stall_poster;

-- T5 (audit 2026-11-27). Clawbacks: the database works out and posts them.
-- What a vendor owes back that can come out of what the store owes them: the
-- smaller of the two.
CREATE FUNCTION public.stall_clawback_due(target_vendor uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT GREATEST(LEAST(public.stall_vendor_open_payable(target_vendor), public.stall_vendor_open_clawback(target_vendor)), 0)::bigint
$$;

-- At payout: take what the vendor owes back out of what the store owes them.
-- The run (or a single payout's reference) names the entry, once per vendor.
CREATE FUNCTION public.stall_clawback_apply(target_vendor uuid, run_ref text, on_date date) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    amount bigint;
BEGIN
    IF run_ref IS NULL OR run_ref !~ '^[0-9a-z-]{1,64}$' THEN
        RAISE EXCEPTION 'a clawback names its payout'
            USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.vendors WHERE id = target_vendor) THEN
        RAISE EXCEPTION 'That vendor was not found.'
            USING ERRCODE = '23514';
    END IF;
    -- Exclusive: the two balances cannot move between reading and posting.
    PERFORM pg_advisory_xact_lock(87401, hashtext(target_vendor::text));
    amount := public.stall_clawback_due(target_vendor);
    IF amount < 1 THEN
        RAISE EXCEPTION 'There is no clawback to take out of this payout.'
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_post_lines(
        'clawback_apply:' || run_ref || ':' || target_vendor::text, on_date, 'clawback_apply',
        run_ref || ':' || target_vendor::text, 'Apply clawback',
        jsonb_build_array(
            public.stall_line('vendor_payable', amount, 0, 'vendor', target_vendor::text),
            public.stall_line('vendor_receivable', 0, amount, 'vendor', target_vendor::text)
        )
    );
END;
$$;

-- Before a sale is voided: what each vendor was credited on it, less what the
-- store still owes them, becomes owed back. Returns how many vendors that was.
CREATE FUNCTION public.stall_clawback_reclass(sale_journal uuid, on_date date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    credited record;
    shortfall bigint;
    done integer := 0;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.journals AS sale
        WHERE sale.id = sale_journal AND sale.source_type = 'sale' AND NOT sale.is_reversal
    ) THEN
        RAISE EXCEPTION 'that sale was not found'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.journals WHERE reverses_journal_id = sale_journal AND is_reversal) THEN
        RAISE EXCEPTION 'a second void is refused'
            USING ERRCODE = '23514';
    END IF;
    FOR credited IN
        SELECT line.subledger_ref AS vendor_ref, sum(line.credit_minor)::bigint AS amount
        FROM public.journal_lines AS line
        JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'vendor_payable'
        WHERE line.journal_id = sale_journal
          AND line.subledger_type = 'vendor'
          AND line.credit_minor > 0
        GROUP BY line.subledger_ref
        ORDER BY line.subledger_ref
    LOOP
        PERFORM pg_advisory_xact_lock(87401, hashtext(credited.vendor_ref));
        shortfall := credited.amount - GREATEST(public.stall_vendor_open_payable(credited.vendor_ref::uuid), 0);
        IF shortfall > 0 THEN
            PERFORM public.stall_post_lines(
                'clawback_reclass:' || sale_journal::text || ':' || credited.vendor_ref, on_date, 'clawback_reclass',
                sale_journal::text || ':' || credited.vendor_ref, 'Clawback after payout',
                jsonb_build_array(
                    public.stall_line('vendor_receivable', shortfall, 0, 'vendor', credited.vendor_ref),
                    public.stall_line('vendor_payable', 0, shortfall, 'vendor', credited.vendor_ref)
                )
            );
            done := done + 1;
        END IF;
    END LOOP;
    RETURN done;
END;
$$;

REVOKE ALL ON FUNCTION public.stall_clawback_due(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_clawback_due(uuid) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_clawback_apply(uuid, text, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_clawback_apply(uuid, text, date) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_clawback_reclass(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_clawback_reclass(uuid, date) TO stall_poster;

-- T6 (audit 2026-11-27). A sale paid the wrong booth: the database moves that
-- piece's vendor share (its price less discount and the store's take) from
-- the vendor the sale paid to the one who should have been paid, once.
CREATE FUNCTION public.stall_booth_correction(sale_journal uuid, sold_item uuid, to_vendor uuid, on_date date) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    from_vendor uuid;
    share bigint;
    reference text := sale_journal::text || ':' || sold_item::text;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.journals AS sale
        WHERE sale.id = sale_journal AND sale.source_type = 'sale' AND NOT sale.is_reversal
    ) THEN
        RAISE EXCEPTION 'that sale is not posted'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.journals WHERE reverses_journal_id = sale_journal AND is_reversal) THEN
        RAISE EXCEPTION 'That sale was voided, so there is nothing to move.'
            USING ERRCODE = '23514';
    END IF;
    SELECT item.vendor_id, sum(sale.price_minor * sale.quantity - sale.discount_minor - sale.commission_minor)::bigint
    INTO from_vendor, share
    FROM public.sale_lines AS sale
    JOIN public.items AS item ON item.id = sale.item_id
    WHERE sale.journal_id = sale_journal AND sale.item_id = sold_item
    GROUP BY item.vendor_id;
    IF from_vendor IS NULL THEN
        RAISE EXCEPTION 'that item is not on the ticket'
            USING ERRCODE = '23514';
    END IF;
    IF to_vendor IS NULL OR to_vendor = from_vendor OR NOT EXISTS (SELECT 1 FROM public.vendors WHERE id = to_vendor) THEN
        RAISE EXCEPTION 'Choose the booth that should have been paid.'
            USING ERRCODE = '23514';
    END IF;
    IF share < 1 THEN
        RAISE EXCEPTION 'That item did not pay a vendor.'
            USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.journals WHERE posting_key = 'booth-correction:' || reference) THEN
        RAISE EXCEPTION 'That item was already moved to another booth.'
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_post_lines(
        'booth-correction:' || reference, on_date, 'booth_correction', reference, 'Wrong booth',
        jsonb_build_array(
            public.stall_line('vendor_payable', share, 0, 'vendor', from_vendor::text),
            public.stall_line('vendor_payable', 0, share, 'vendor', to_vendor::text)
        )
    );
END;
$$;

-- However it is posted, a booth correction names a sale and a piece on it,
-- takes that piece's vendor share from the vendor the sale paid, and gives
-- the same amount to one other vendor.
CREATE FUNCTION public.stall_assert_booth_correction() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    sale_id uuid;
    piece_id uuid;
    paid_vendor text;
    share bigint;
    moved record;
BEGIN
    IF NEW.source_type <> 'booth_correction' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF NEW.source_reference !~ '^[0-9a-f-]{36}:[0-9a-f-]{36}$'
       OR NEW.posting_key IS DISTINCT FROM 'booth-correction:' || NEW.source_reference THEN
        RAISE EXCEPTION 'a booth correction names a sale and a piece on it'
            USING ERRCODE = '23514';
    END IF;
    sale_id := split_part(NEW.source_reference, ':', 1)::uuid;
    piece_id := split_part(NEW.source_reference, ':', 2)::uuid;
    SELECT item.vendor_id::text, sum(sale.price_minor * sale.quantity - sale.discount_minor - sale.commission_minor)::bigint
    INTO paid_vendor, share
    FROM public.journals AS journal
    JOIN public.sale_lines AS sale ON sale.journal_id = journal.id
    JOIN public.items AS item ON item.id = sale.item_id
    WHERE journal.id = sale_id
      AND journal.source_type = 'sale'
      AND NOT journal.is_reversal
      AND sale.item_id = piece_id
    GROUP BY item.vendor_id;
    SELECT count(*) AS lines,
           count(*) FILTER (WHERE role.role = 'vendor_payable' AND line.subledger_type = 'vendor') AS payable_lines,
           sum(line.debit_minor) FILTER (WHERE line.subledger_ref = paid_vendor) AS taken,
           sum(line.credit_minor) FILTER (WHERE line.subledger_ref IS DISTINCT FROM paid_vendor) AS given,
           count(*) FILTER (WHERE line.debit_minor > 0) AS debits,
           count(*) FILTER (WHERE line.credit_minor > 0) AS credits
    INTO moved
    FROM public.journal_lines AS line
    LEFT JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id;
    IF paid_vendor IS NULL OR share IS NULL OR share < 1
       OR moved.lines <> 2 OR moved.payable_lines <> 2 OR moved.debits <> 1 OR moved.credits <> 1
       OR moved.taken IS DISTINCT FROM share OR moved.given IS DISTINCT FROM share THEN
        RAISE EXCEPTION 'a booth correction moves that piece''s vendor share to another vendor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Named to run after the payable floor, so an overdraw reads as one.
CREATE CONSTRAINT TRIGGER journals_wrong_booth_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_booth_correction();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_wrong_booth_sealed;

REVOKE ALL ON FUNCTION public.stall_assert_booth_correction() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_booth_correction(uuid, uuid, uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_booth_correction(uuid, uuid, uuid, date) TO stall_poster;

-- T7 (audit 2026-11-27). A bounced check: the store marks a check it took as
-- returned by the bank. The database finds the check, takes its amount from
-- what was taken, and posts it once. Nothing is typed but the check number.
-- A check the store took: a journal with a check number and checks taken in.
CREATE FUNCTION public.stall_received_checks(wanted_number text) RETURNS TABLE (
    journal_id uuid, check_number text, received_on date, amount_minor bigint, said text, bounced boolean
)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    SELECT journal.id, taken.check_number, journal.posting_date,
           sum(line.debit_minor)::bigint,
           journal.description,
           EXISTS (
               SELECT 1 FROM public.journals AS returned
               WHERE returned.source_type = 'check_return'
                 AND returned.source_reference = journal.id::text
                 AND NOT returned.is_reversal
                 AND NOT EXISTS (
                     SELECT 1 FROM public.journals AS undone
                     WHERE undone.reverses_journal_id = returned.id AND undone.is_reversal
                 )
           )
    FROM public.register_checks AS taken
    JOIN public.journals AS journal ON journal.id = taken.journal_id
    JOIN public.journal_lines AS line ON line.journal_id = journal.id
    JOIN public.chart_roles AS role ON role.account_id = line.account_id AND role.role = 'checks'
    WHERE lower(taken.check_number) = lower(btrim(COALESCE(wanted_number, '')))
      AND NOT journal.is_reversal
      AND NOT EXISTS (
          SELECT 1 FROM public.journals AS undone
          WHERE undone.reverses_journal_id = journal.id AND undone.is_reversal
      )
      AND line.debit_minor > 0
    GROUP BY journal.id, taken.check_number, journal.posting_date, journal.description
    ORDER BY journal.posting_date DESC, journal.id DESC
$$;

CREATE FUNCTION public.stall_return_check(received uuid, on_date date) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    taken record;
BEGIN
    SELECT listed.* INTO taken
    FROM public.register_checks AS checked
    CROSS JOIN LATERAL public.stall_received_checks(checked.check_number) AS listed
    WHERE checked.journal_id = received
      AND listed.journal_id = received;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That check was not found.'
            USING ERRCODE = '23514';
    END IF;
    IF taken.bounced THEN
        RAISE EXCEPTION 'That check is already marked as bounced.'
            USING ERRCODE = '23514';
    END IF;
    IF on_date IS NULL OR on_date < taken.received_on THEN
        RAISE EXCEPTION 'A check cannot bounce before the day it was taken.'
            USING ERRCODE = '23514';
    END IF;
    RETURN public.stall_post_lines(
        'check-return:' || received::text || ':' || (
            SELECT count(*) FROM public.journals WHERE source_type = 'check_return' AND source_reference = received::text AND NOT is_reversal
        ),
        on_date, 'check_return', received::text, 'Bounced check ' || taken.check_number,
        jsonb_build_array(
            public.stall_line('returned_checks', taken.amount_minor, 0),
            public.stall_line('checks', 0, taken.amount_minor)
        )
    );
END;
$$;

-- However it is posted, a bounced check names a check the store took, moves
-- exactly its amount from checks to returned checks, and is the only live
-- bounce of that check.
CREATE FUNCTION public.stall_assert_check_return() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    taken bigint;
    moved record;
BEGIN
    IF NEW.source_type <> 'check_return' OR NEW.is_reversal THEN
        RETURN NULL;
    END IF;
    IF NEW.source_reference !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR NEW.posting_key !~ ('^check-return:' || NEW.source_reference || ':[0-9]+$') THEN
        RAISE EXCEPTION 'a bounced check names a check the store took'
            USING ERRCODE = '23514';
    END IF;
    SELECT listed.amount_minor INTO taken
    FROM public.register_checks AS checked
    CROSS JOIN LATERAL public.stall_received_checks(checked.check_number) AS listed
    WHERE checked.journal_id = NEW.source_reference::uuid
      AND listed.journal_id = checked.journal_id;
    IF taken IS NULL THEN
        RAISE EXCEPTION 'a bounced check names a check the store took'
            USING ERRCODE = '23514';
    END IF;
    SELECT count(*) AS lines,
           COALESCE(sum(line.debit_minor) FILTER (WHERE role.role = 'returned_checks' AND line.credit_minor = 0), 0) AS returned,
           COALESCE(sum(line.credit_minor) FILTER (WHERE role.role = 'checks' AND line.debit_minor = 0), 0) AS checks
    INTO moved
    FROM public.journal_lines AS line
    LEFT JOIN public.chart_roles AS role ON role.account_id = line.account_id
    WHERE line.journal_id = NEW.id;
    IF moved.lines <> 2 OR moved.returned <> taken OR moved.checks <> taken THEN
        RAISE EXCEPTION 'a bounced check moves exactly the check''s amount'
            USING ERRCODE = '23514';
    END IF;
    IF (
        SELECT count(*) FROM public.journals AS bounce
        WHERE bounce.source_type = 'check_return'
          AND bounce.source_reference = NEW.source_reference
          AND NOT bounce.is_reversal
          AND NOT EXISTS (
              SELECT 1 FROM public.journals AS undone
              WHERE undone.reverses_journal_id = bounce.id AND undone.is_reversal
          )
    ) > 1 THEN
        RAISE EXCEPTION 'That check is already marked as bounced.'
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER journals_check_return_sealed AFTER INSERT ON public.journals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.stall_assert_check_return();

ALTER TABLE public.journals ENABLE ALWAYS TRIGGER journals_check_return_sealed;

REVOKE ALL ON FUNCTION public.stall_assert_check_return() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_received_checks(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_received_checks(text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_return_check(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_return_check(uuid, date) TO stall_poster;

-- T4 (audit 2026-11-27, closes M3). A price changed on a ticket line never
-- goes below the item's floor, whoever changes it and however.
CREATE FUNCTION public.stall_refuse_price_below_floor() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    floor_price bigint;
BEGIN
    IF NEW.price_minor IS NOT DISTINCT FROM OLD.price_minor AND NEW.item_id IS NOT DISTINCT FROM OLD.item_id THEN
        RETURN NEW;
    END IF;
    SELECT floor.floor_minor INTO floor_price
    FROM public.item_floors AS floor
    WHERE floor.item_id = NEW.item_id;
    IF floor_price IS NOT NULL AND NEW.price_minor < floor_price THEN
        RAISE EXCEPTION 'that price is below the item floor'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER ticket_lines_price_floor_sealed BEFORE UPDATE OF price_minor, item_id ON public.ticket_lines FOR EACH ROW EXECUTE FUNCTION public.stall_refuse_price_below_floor();

ALTER TABLE public.ticket_lines ENABLE ALWAYS TRIGGER ticket_lines_price_floor_sealed;

REVOKE ALL ON FUNCTION public.stall_refuse_price_below_floor() FROM PUBLIC;

-- D1 (audit 2026-11-27). The register's figures for an open ticket, line by
-- line, as the sale will post them: the discount the vendor shares (line,
-- deal, ticket share and a vendor-absorbed mall-wide sale), the store's own
-- discount (store deals and a mall-absorbed mall-wide sale), the store take,
-- and the tax. stall_assert_sale_shape checks a posted sale against the same
-- rules. PHP shows these figures; it keeps no copy of the math.
CREATE FUNCTION public.stall_ticket_quote(target_ticket uuid) RETURNS TABLE (
    line_no integer, item_id uuid, price_minor bigint, quantity integer, commission_bps integer,
    discount_minor bigint, store_discount_minor bigint, commission_minor bigint, tax_minor bigint, tax_exempt boolean
)
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog'
    AS $$
    WITH today AS (
        SELECT (clock_timestamp() AT TIME ZONE mall.time_zone)::date AS on_date, mall.tax_bps AS rate
        FROM public.mall
    ),
    priced AS (
        SELECT line.line_no AS number, line.item_id AS piece, line.price_minor AS unit, line.quantity AS units,
               line.price_minor * line.quantity AS extended,
               line.line_discount_minor + line.offer_discount_minor
                   + public.stall_line_discount(ticket.id, line.item_id, ticket.discount_kind, ticket.discount_value)
                   + public.stall_mall_sale_off(line.price_minor * line.quantity, today.on_date, 'vendor') AS taken,
               line.store_discount_minor
                   + public.stall_mall_sale_off(line.price_minor * line.quantity, today.on_date, 'mall') AS kept,
               CASE
                   WHEN item.placement = 'store' THEN 0
                   ELSE public.stall_commission_for(item.id, line.price_minor, today.on_date)
               END AS take_bps,
               COALESCE(public.stall_item_tax_exempt(item.id), false) AS exempt,
               ticket.tax_waiver_reason IS NOT NULL AS waived,
               today.rate
        FROM public.tickets AS ticket
        JOIN public.ticket_lines AS line ON line.ticket_id = ticket.id
        JOIN public.items AS item ON item.id = line.item_id
        CROSS JOIN today
        WHERE ticket.id = target_ticket
    )
    SELECT number, piece, unit, units, take_bps, taken, kept,
           public.stall_half_up(extended - taken, take_bps),
           CASE WHEN exempt OR waived THEN 0 ELSE ((extended - taken - kept) * rate + 50000) / 100000 END,
           exempt
    FROM priced
    ORDER BY number
$$;

REVOKE ALL ON FUNCTION public.stall_mall_sale_off(bigint, date, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_mall_sale_off(bigint, date, text) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_ticket_quote(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_ticket_quote(uuid) TO stall_poster;

-- T3 (audit 2026-11-27). Ceilings and the second signature are decided by the
-- database. The application checks the second person's password (it never
-- travels into SQL); the database decides whether a second person is needed,
-- whether their ceiling covers the amount, and refuses a discount or a
-- tax-free sale on a ticket unless a sign-off in the same transaction allows
-- it. Every sign-off is kept.
CREATE TABLE public.sign_offs (
    id uuid DEFAULT uuidv7() NOT NULL,
    action text NOT NULL,
    entity_id text NOT NULL,
    actor_account uuid NOT NULL,
    actor_username text NOT NULL,
    signer_account uuid,
    amount bigint,
    written_xid xid8 DEFAULT pg_current_xact_id() NOT NULL,
    signed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT sign_offs_pkey PRIMARY KEY (id),
    CONSTRAINT sign_offs_action_chk CHECK ((action = ANY (ARRAY['sale.discount'::text, 'sale.tax_free'::text, 'sale.void'::text, 'sale.return_tender'::text, 'rent.waive'::text, 'payout.close'::text, 'booth.correct'::text]))),
    CONSTRAINT sign_offs_entity_chk CHECK (((entity_id = btrim(entity_id)) AND (entity_id <> ''::text) AND (char_length(entity_id) <= 80))),
    CONSTRAINT sign_offs_amount_chk CHECK ((
        (action = 'sale.discount' AND amount BETWEEN 1 AND 10000)
        OR (action = 'sale.tax_free' AND amount >= 1)
        OR (action NOT IN ('sale.discount', 'sale.tax_free') AND amount IS NULL)
    ))
);

CREATE INDEX sign_offs_written_xid ON public.sign_offs USING btree (written_xid, action, entity_id);

-- The role of the signed-in account: 'owner' for an owner of this store, the
-- staff role for staff, NULL for anyone else.
CREATE FUNCTION public.stall_signed_in_role(who_account uuid, who_name text) RETURNS text
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    mall_schema text;
    found_role text;
BEGIN
    SELECT namespace.nspname INTO mall_schema
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
    WHERE relation.oid = 'public.mall'::regclass;
    IF EXISTS (
        SELECT 1
        FROM platform.owners AS owners
        JOIN platform.tenants AS tenants ON tenants.id = owners.tenant_id
        WHERE owners.id = who_account AND owners.username = who_name AND tenants.schema_name = mall_schema
    ) THEN
        RETURN 'owner';
    END IF;
    SELECT staff.role INTO found_role
    FROM public.staff AS staff
    WHERE staff.id = who_account AND staff.username = who_name;
    RETURN found_role;
END;
$$;

-- Whether that action by that account needs a second person: only a cashier
-- or manager, only while the store asks for second signatures, and for a
-- discount or tax-free sale only above their own ceiling.
CREATE FUNCTION public.stall_sign_off_needed(wanted_action text, who_account uuid, who_name text, how_much bigint) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    signed_role text := public.stall_signed_in_role(who_account, who_name);
    ceiling bigint;
BEGIN
    IF signed_role IS NULL OR signed_role NOT IN ('owner', 'manager', 'cashier') THEN
        RAISE EXCEPTION 'the signed-in account is missing'
            USING ERRCODE = '23514';
    END IF;
    IF signed_role = 'owner' OR NOT (SELECT require_second_signature FROM public.mall) THEN
        RETURN false;
    END IF;
    IF wanted_action = 'sale.discount' THEN
        SELECT staff.discount_ceiling_bps INTO ceiling FROM public.staff AS staff WHERE staff.id = who_account;
        RETURN how_much > ceiling;
    END IF;
    IF wanted_action = 'sale.tax_free' THEN
        SELECT staff.tax_free_ceiling_minor INTO ceiling FROM public.staff AS staff WHERE staff.id = who_account;
        RETURN how_much > ceiling;
    END IF;
    RETURN true;
END;
$$;

-- However a sign-off is written, it is the store's rule that decides it.
CREATE FUNCTION public.stall_check_sign_off() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    signer record;
BEGIN
    NEW.written_xid := pg_current_xact_id();
    NEW.signed_at := clock_timestamp();
    IF NOT public.stall_sign_off_needed(NEW.action, NEW.actor_account, NEW.actor_username, NEW.amount) THEN
        IF NEW.signer_account IS NOT NULL THEN
            RAISE EXCEPTION 'a second person is not needed for that'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;
    SELECT staff.role, staff.discount_ceiling_bps, staff.tax_free_ceiling_minor INTO signer
    FROM public.staff AS staff
    WHERE staff.id = NEW.signer_account;
    IF NEW.signer_account IS NULL OR NEW.signer_account = NEW.actor_account
       OR signer.role IS NULL OR signer.role NOT IN ('manager', 'cashier') THEN
        RAISE EXCEPTION 'a second person has to sign this'
            USING ERRCODE = '23514';
    END IF;
    IF (NEW.action = 'sale.discount' AND NEW.amount > signer.discount_ceiling_bps)
       OR (NEW.action = 'sale.tax_free' AND NEW.amount > signer.tax_free_ceiling_minor) THEN
        RAISE EXCEPTION 'that amount is above the ceiling'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.stall_reject_sign_off_rewrite() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
BEGIN
    RAISE EXCEPTION 'a sign-off cannot be changed'
        USING ERRCODE = '25006';
END;
$$;

CREATE TRIGGER sign_offs_check_sealed BEFORE INSERT ON public.sign_offs FOR EACH ROW EXECUTE FUNCTION public.stall_check_sign_off();
ALTER TABLE public.sign_offs ENABLE ALWAYS TRIGGER sign_offs_check_sealed;
CREATE TRIGGER sign_offs_append_only BEFORE UPDATE OR DELETE ON public.sign_offs FOR EACH ROW EXECUTE FUNCTION public.stall_reject_sign_off_rewrite();
ALTER TABLE public.sign_offs ENABLE ALWAYS TRIGGER sign_offs_append_only;
CREATE TRIGGER sign_offs_no_truncate BEFORE TRUNCATE ON public.sign_offs FOR EACH STATEMENT EXECUTE FUNCTION public.ledger_reject_truncate();
ALTER TABLE public.sign_offs ENABLE ALWAYS TRIGGER sign_offs_no_truncate;

-- The application's door: records the sign-off for the signed-in account and,
-- when one was needed, the second person whose password it checked.
CREATE FUNCTION public.stall_sign_off(wanted_action text, entity text, who_account uuid, who_name text, signer uuid, how_much bigint) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    kept uuid;
BEGIN
    INSERT INTO public.sign_offs (action, entity_id, actor_account, actor_username, signer_account, amount)
    VALUES (wanted_action, entity, who_account, who_name, signer, how_much)
    RETURNING id INTO kept;
    RETURN kept;
END;
$$;

-- A discount or a tax-free sale on a ticket stands only with a sign-off for
-- that register shift, in the same transaction, covering at least that much
-- (an amount off counts as the whole price).
CREATE FUNCTION public.stall_require_ticket_sign_off() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    shift text;
    wanted bigint;
BEGIN
    IF TG_TABLE_NAME = 'tickets' THEN
        shift := NEW.session_id::text;
        IF NEW.discount_kind IS NOT NULL AND (
            TG_OP = 'INSERT' OR (NEW.discount_kind, NEW.discount_value) IS DISTINCT FROM (OLD.discount_kind, OLD.discount_value)
        ) THEN
            wanted := CASE NEW.discount_kind WHEN 'percent' THEN NEW.discount_value ELSE 10000 END;
            IF NOT EXISTS (
                SELECT 1 FROM public.sign_offs AS signed
                WHERE signed.written_xid = pg_current_xact_id() AND signed.action = 'sale.discount'
                  AND signed.entity_id = shift AND signed.amount >= wanted
            ) THEN
                RAISE EXCEPTION 'a discount needs the signed-in account''s sign-off'
                    USING ERRCODE = '23514';
            END IF;
        END IF;
        IF NEW.tax_waiver_reason IS NOT NULL AND (
            TG_OP = 'INSERT' OR NEW.tax_waiver_reason IS DISTINCT FROM OLD.tax_waiver_reason
        ) AND NOT EXISTS (
            SELECT 1 FROM public.sign_offs AS signed
            WHERE signed.written_xid = pg_current_xact_id() AND signed.action = 'sale.tax_free' AND signed.entity_id = shift
        ) THEN
            RAISE EXCEPTION 'a tax-free sale needs the signed-in account''s sign-off'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;
    IF NEW.line_discount_kind IS NOT NULL AND (
        TG_OP = 'INSERT' OR (NEW.line_discount_kind, NEW.line_discount_value) IS DISTINCT FROM (OLD.line_discount_kind, OLD.line_discount_value)
    ) THEN
        SELECT ticket.session_id::text INTO shift FROM public.tickets AS ticket WHERE ticket.id = NEW.ticket_id;
        wanted := CASE NEW.line_discount_kind WHEN 'percent' THEN NEW.line_discount_value ELSE 10000 END;
        IF NOT EXISTS (
            SELECT 1 FROM public.sign_offs AS signed
            WHERE signed.written_xid = pg_current_xact_id() AND signed.action = 'sale.discount'
              AND signed.entity_id = shift AND signed.amount >= wanted
        ) THEN
            RAISE EXCEPTION 'a discount needs the signed-in account''s sign-off'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER tickets_signed_sealed BEFORE INSERT OR UPDATE OF discount_kind, discount_value, tax_waiver_reason ON public.tickets FOR EACH ROW EXECUTE FUNCTION public.stall_require_ticket_sign_off();
ALTER TABLE public.tickets ENABLE ALWAYS TRIGGER tickets_signed_sealed;
CREATE TRIGGER ticket_lines_signed_sealed BEFORE INSERT OR UPDATE OF line_discount_kind, line_discount_value ON public.ticket_lines FOR EACH ROW EXECUTE FUNCTION public.stall_require_ticket_sign_off();
ALTER TABLE public.ticket_lines ENABLE ALWAYS TRIGGER ticket_lines_signed_sealed;

REVOKE ALL ON TABLE public.sign_offs FROM PUBLIC;
GRANT SELECT ON TABLE public.sign_offs TO stall_poster;
GRANT SELECT ON TABLE public.sign_offs TO stall_backup;
REVOKE ALL ON FUNCTION public.stall_signed_in_role(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_sign_off_needed(text, uuid, text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_sign_off_needed(text, uuid, text, bigint) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_check_sign_off() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_reject_sign_off_rewrite() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.stall_sign_off(text, text, uuid, text, uuid, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stall_sign_off(text, text, uuid, text, uuid, bigint) TO stall_poster;
REVOKE ALL ON FUNCTION public.stall_require_ticket_sign_off() FROM PUBLIC;
