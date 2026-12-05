<?php

declare(strict_types=1);

use PerfectConsign\Feature\Company\CompanyDraft;
use PerfectConsign\Feature\Party\PartyRoleType;
use PerfectConsign\Feature\Party\PersonPlace;
use PerfectConsign\Feature\Party\VendorDraft;
use PerfectConsign\Ledger\PostedLines;
use PerfectConsign\Shared\Scalar\RowValue;
use PerfectConsign\Shared\Tenant\TenantRecord;

/**
 * Builds the store in PC2 as it stood at the close of the cut day: the store
 * and its owner's sign-in, its settings, its lists, every vendor and customer,
 * its booths and stays, the items on hand, and each vendor's balance as the
 * opening. Each step goes through the store's own services, or inserts rows
 * as an import would (as the demo loads do), so PC2's checks apply to all of
 * it. What PC2 cannot hold is written to the load report, never forced.
 */
final class CutoverBuild
{
    private readonly string $zone;

    private ?TenantRecord $tenant = null;

    private readonly DateTimeImmutable $cutEnd;

    /** @var array<string, string> PC1 consignor id => PC2 vendor id */
    public array $vendors = [];

    /** @var array<string, int> PC1 consignor id => PC2 commission in basis points */
    private array $commissions = [];

    /** @var array<string, string> PC1 party id => PC2 party id */
    public array $parties = [];

    /** @var array<string, string> PC1 booth id => PC2 booth id */
    public array $booths = [];

    /** @var array<string, string> PC1 assignment id => PC2 stay id */
    public array $stays = [];

    /** @var array<string, string> PC1 gift certificate id => PC2 stored value id */
    public array $certificates = [];

    /** @var array<string, string> PC1 register id => PC2 register id */
    public array $registers = [];

    /** @var array<string, string> PC1 item id => PC2 item id */
    public array $items = [];

    /**
     * Whether a vendor has a booth stay on a day, as the load has asked it
     * (stays do not change while items are put on hand).
     *
     * @var array<string, bool>
     */
    public array $staying = [];

    /** @var array<string, array<string, string>> list => lower(name) => PC2 id */
    private array $lists = [];

    /** @var array<string, array<string, array<string, mixed>>> */
    private array $pc1Lists = [];

    public function __construct(
        private readonly PDO $pdo,
        private readonly CutoverSnapshot $copy,
        private readonly CutoverPlan $plan,
        private readonly CutoverKeys $keys,
        private readonly CutoverReport $report,
    ) {
        $settings = $this->settings();
        $zone = $settings['store_timezone'] ?? null;
        if (!is_string($zone) || !in_array($zone, DateTimeZone::listIdentifiers(), true)) {
            throw new RuntimeException('PC1 names no store time zone');
        }
        $this->zone = $zone;
        $this->cutEnd = $plan->cutEnd($zone);
    }

    public function zone(): string
    {
        return $this->zone;
    }

    /**
     * Wipes the rehearsal if it is there, and makes the store again with its
     * owner. Runs as the installer. Returns the store's schema.
     */
    public function store(string $sqlDirectory): string
    {
        $found = $this->pdo->prepare('SELECT 1 FROM platform.tenants WHERE slug = ?');
        $found->execute([$this->plan->slug]);
        if ($found->fetchColumn() !== false) {
            $this->pdo->prepare('SELECT platform.wipe_rehearsal(?)')->execute([$this->plan->slug]);
        }
        $tenant = $this->copy->rows('tenants', true)[0] ?? [];
        $name = CutoverRow::text($tenant, 'tenant_name', 'the PC1 store');
        $schema = (new TenantProvisioner($this->pdo, $sqlDirectory))->provision($this->plan->slug, $name, $this->zone);
        $this->pdo->prepare('SELECT platform.start_rehearsal(?, ?)')->execute([$this->plan->slug, 'moving ' . $this->plan->pc1Slug . ' from PC1']);
        $this->pdo->prepare(
            'INSERT INTO platform.mail_owner_only (slug, purpose)
             SELECT ?, ? WHERE NOT EXISTS (SELECT 1 FROM platform.mail_owner_only WHERE slug = ?)'
        )->execute([$this->plan->slug, 'the store is being moved from PC1; only its owner gets mail', $this->plan->slug]);
        $this->owner();
        $this->tenant = $this->tenantRecord($schema);

        return $schema;
    }

    /**
     * Everything up to and including the opening, on the cut day.
     */
    public function build(CutoverDays $days, CutoverDesk $desk): void
    {
        \PerfectConsign\Feature\Dev\DemoSubject::stamp($this->pdo, $days->schema(), $desk->session);
        $days->on($this->plan->cutDay, 'store settings from PC1', fn () => $this->setUp($days, $desk));
        $days->on($this->plan->cutDay, 'lists from PC1', fn () => $this->lists($desk));
        $days->on($this->plan->cutDay, 'vendors and customers from PC1', fn () => $this->people($days, $desk));
        $days->on($this->plan->cutDay, 'booths and stays from PC1', fn () => $this->boothsAndStays($days, $desk));
        // The items on hand at the cut go on the floor on the first day after
        // it: a stay already running starts in PC2 that day, and PC2 lets a
        // piece be a booth piece only while its vendor has a stay that day.
        $after = $this->cutEnd->setTimezone(new DateTimeZone($this->zone))->format('Y-m-d');
        $days->on($after, 'items on hand at the cut', fn () => $this->itemsAtCut($days, $desk, $after));
        $days->on($this->plan->cutDay, 'opening balances at the cut', fn () => $this->opening($desk));
        $days->on($this->plan->cutDay, 'vendors PC1 marks inactive', fn () => $this->inactive($desk));
    }

    public function vendorCommission(string $pc1Consignor): int
    {
        return $this->commissions[$pc1Consignor] ?? throw new RuntimeException('PC1 vendor ' . $pc1Consignor . ' was not brought over');
    }

    /**
     * Whether the PC1 store expires items (expiration_days above 0).
     */
    public function expiryOn(): bool
    {
        return CutoverRow::integer($this->settings(), 'expiration_days', 'the PC1 store') > 0;
    }

    public function cutEnd(): DateTimeImmutable
    {
        return $this->cutEnd;
    }

    /**
     * @return array<string, mixed>
     */
    private function settings(): array
    {
        $tenant = $this->copy->rows('tenants', true)[0] ?? null;
        $settings = is_array($tenant) ? ($tenant['settings'] ?? null) : null;
        if (!is_array($settings)) {
            throw new RuntimeException('PC1 has no store settings');
        }
        /** @var array<string, mixed> $settings */
        return $settings;
    }

    /**
     * The owner signs in with her PC1 email and her PC1 password: her PC1
     * password hash comes over as it is (C13). The plain password is never
     * known here.
     */
    private function owner(): void
    {
        $users = $this->copy->rows('users', true);
        $members = $this->copy->rows('tenant_users', true);
        if (count($users) !== 1 || count($members) !== 1) {
            throw new RuntimeException('PC1 should have exactly one person signing in to this store; it has ' . count($users));
        }
        $email = strtolower(CutoverRow::text($users[0], 'email', 'the PC1 owner'));
        $hash = CutoverRow::text($users[0], 'password_hash', 'the PC1 owner');
        if (preg_match('/^\$2[aby]\$\d{2}\$[.\/A-Za-z0-9]{53}$/', $hash) !== 1) {
            throw new RuntimeException('the PC1 owner password is not a bcrypt hash; PC2 could not check it');
        }
        $insert = $this->pdo->prepare(
            'INSERT INTO platform.owners (id, tenant_id, username, password_hash, email, email_verified_at)
             SELECT uuidv7(), id, ?, ?, ?, clock_timestamp() FROM platform.tenants WHERE slug = ?'
        );
        try {
            $insert->execute(['owner', $hash, $email, $this->plan->slug]);
        } catch (PDOException $error) {
            if (($error->errorInfo[0] ?? '') === '23505') {
                throw new RuntimeException($email . ' already signs in to another store here; remove that sign-in first', 0, $error);
            }
            throw $error;
        }
        $this->report->note('Owner', $email . ' signs in with her PC1 password.');
    }

    private function setUp(CutoverDays $days, CutoverDesk $desk): void
    {
        $settings = $this->settings();
        $tax = $settings['tax_config'] ?? null;
        $rate = is_array($tax) ? ($tax['rate'] ?? null) : null;
        if (!is_float($rate) && !is_int($rate)) {
            throw new RuntimeException('PC1 has no sales tax rate');
        }
        // PC2 keeps the rate in thousandths of a percent: 0.09917 is 9917.
        $taxMillis = (int) round($rate * 100000);
        if (abs($rate * 100000 - $taxMillis) > 0.0001) {
            throw new RuntimeException('the PC1 tax rate is finer than PC2 keeps: ' . $rate);
        }
        $commission = CutoverRow::bps($settings, 'default_commission_pct', 'the PC1 store');
        $round = CutoverRow::integer($settings, 'cash_rounding_increment', 'the PC1 store');
        $floor = CutoverRow::integer($settings, 'expiration_days', 'the PC1 store');
        $lateOn = CutoverRow::flag($settings, 'booth_rent_late_fees_enabled', 'the PC1 store');
        $first = (int) round(((float) CutoverRow::text($settings, 'booth_rent_late_fee_initial_amount', 'the PC1 store')) * 100);
        $next = (int) round(((float) CutoverRow::text($settings, 'booth_rent_late_fee_additional_period_amount', 'the PC1 store')) * 100);
        $mode = CutoverRow::text($settings, 'booth_rent_late_fee_mode', 'the PC1 store');
        if ($lateOn && $mode !== 'flat_escalation') {
            throw new RuntimeException('PC1 late fees work as ' . $mode . ', which PC2 does not have');
        }
        $footer = CutoverRow::optionalText($settings, 'receipt_footer_text') ?? 'Thank you';
        $label = CutoverRow::text($settings, 'label_sheet_profile', 'the PC1 store');
        $desk->statements->change(
            'UPDATE mall SET commission_bps = ?, tax_bps = ?, cash_round_minor = ?, floor_days = ?,
                    operating_mode = ?, booth_rentals_enabled = ?, consignment_enabled = true, store_stock_enabled = true,
                    rent_cycle_day = ?, rent_prepaid_from_prior_sales = ?,
                    late_fees_enabled = ?, late_fee_grace_days = ?, late_fee_first_minor = ?, late_fee_next_minor = ?,
                    receipt_footer = ?, label_stock = ?,
                    use_brand = ?, use_color = ?, use_category = ?, use_size = ?, use_condition = ?, use_department = ?,
                    vendor_inventory_enabled = ?, late_fee_effective_on = ?::date',
            [
                $commission,
                $taxMillis,
                $round,
                $floor > 0 ? $floor : null,
                'both',
                CutoverRow::flag($settings, 'booth_rentals_enabled', 'the PC1 store') ? 'true' : 'false',
                CutoverRow::integer($settings, 'booth_rent_cycle_day', 'the PC1 store'),
                CutoverRow::flag($settings, 'booth_rent_deduct_from_payout', 'the PC1 store') ? 'true' : 'false',
                $lateOn ? 'true' : 'false',
                CutoverRow::integer($settings, 'booth_rent_late_fee_grace_days', 'the PC1 store'),
                $lateOn ? $first : 0,
                $lateOn ? $next : 0,
                $footer,
                $label,
                $this->field($settings, 'intake_show_brand', ['brand_id', 'brand_text']) ? 'true' : 'false',
                $this->field($settings, 'intake_show_color', ['color_id', 'color_text']) ? 'true' : 'false',
                $this->field($settings, 'intake_show_category', ['category_id', 'category_text']) ? 'true' : 'false',
                $this->field($settings, 'intake_show_size', ['size']) ? 'true' : 'false',
                $this->field($settings, 'intake_show_condition', ['condition']) ? 'true' : 'false',
                $this->field($settings, 'intake_show_department', ['department_id', 'department_text']) ? 'true' : 'false',
                CutoverRow::flag($settings, 'consignor_self_service_items_enabled', 'the PC1 store') ? 'true' : 'false',
                // Late fees were already on in PC1: PC2 applies them from the first month after the cut.
                $lateOn ? $this->cutEnd->setTimezone(new DateTimeZone($this->zone))->format('Y-m-d') : null,
            ]
        );
        $tenant = $this->tenant ?? throw new LogicException('the store is made before it is set up');
        $desk->company->save($tenant, CompanyDraft::parse([
            'name' => $tenant->displayName,
            'street' => CutoverRow::optionalText($settings, 'store_address') ?? '',
            'street2' => '',
            'city' => $this->plan->city,
            'state' => $this->plan->state,
            'postal' => '',
            'phone' => CutoverRow::optionalText($settings, 'store_phone') ?? '',
            'email' => CutoverRow::optionalText($settings, 'store_email') ?? '',
        ]));
        $this->registers($desk);
    }

    /**
     * A field shows on PC2's item form when PC1 showed it, or when PC1 items
     * carry it anyway (vendors could fill it in on PC1's portal); PC2 refuses
     * a value in a field the store has turned off, and the values are kept.
     *
     * @param array<string, mixed> $settings
     * @param list<string> $columns
     */
    private function field(array $settings, string $flag, array $columns): bool
    {
        if (CutoverRow::flag($settings, $flag, 'the PC1 store')) {
            return true;
        }
        foreach ($this->copy->rows('items') as $item) {
            foreach ($columns as $column) {
                if (CutoverRow::optionalText($item, $column) !== null) {
                    $this->report->note('Item fields', 'PC1 hides "' . substr($flag, strlen('intake_show_')) . '" on its intake form, but items carry it, so PC2 shows it.');

                    return true;
                }
            }
        }

        return false;
    }

    /**
     * PC1's registers by name; the store's first register takes PC1's main one.
     */
    private function registers(CutoverDesk $desk): void
    {
        $existing = $desk->statements->rows('SELECT id::text AS id FROM registers ORDER BY created_at, id');
        $first = RowValue::string($existing[0]['id'] ?? null);
        foreach ($this->copy->rows('registers') as $register) {
            $pc1 = CutoverRow::text($register, 'register_id', 'a PC1 register');
            $code = CutoverRow::text($register, 'register_code', 'a PC1 register');
            $name = ucfirst($code);
            if ($code === 'main' && $first !== '') {
                $desk->statements->change('UPDATE registers SET name = ? WHERE id = ?::uuid', [$name, $first]);
                $this->keys->add('registers', $pc1, 'registers', $first);
                $this->registers[$pc1] = $first;
                continue;
            }
            $rows = $desk->statements->bound('INSERT INTO registers (name) VALUES (?) RETURNING id::text AS id', [$name]);
            $this->registers[$pc1] = RowValue::string($rows[0]['id'] ?? null);
            $this->keys->add('registers', $pc1, 'registers', $this->registers[$pc1]);
        }
    }

    private function tenantRecord(string $schema): TenantRecord
    {
        $rows = $this->pdo->prepare('SELECT id::text AS id, slug, display_name FROM platform.tenants WHERE schema_name = ?');
        $rows->execute([$schema]);
        $row = $rows->fetch(PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            throw new RuntimeException('the store is missing');
        }

        return new TenantRecord(
            RowValue::string($row['id'] ?? null),
            RowValue::string($row['slug'] ?? null),
            $schema,
            TenantRecord::roleFor($schema),
            RowValue::string($row['display_name'] ?? null),
        );
    }

    /**
     * Brands, colors and categories from PC1's lists, then every other name an
     * item carries as text (category, brand, color, size, condition).
     */
    private function lists(CutoverDesk $desk): void
    {
        foreach ($this->copy->rows('brands') as $row) {
            $this->listId($desk, 'brands', CutoverRow::text($row, 'brand_name', 'a PC1 brand'), CutoverRow::flag($row, 'is_active', 'a PC1 brand'));
        }
        foreach ($this->copy->rows('colors') as $row) {
            $this->listId($desk, 'colors', CutoverRow::text($row, 'color', 'a PC1 color'), CutoverRow::flag($row, 'is_active', 'a PC1 color'));
        }
        foreach ($this->copy->rows('categories') as $row) {
            $this->listId($desk, 'categories', CutoverRow::text($row, 'category_name', 'a PC1 category'), CutoverRow::flag($row, 'is_active', 'a PC1 category'));
        }
    }

    private function listId(CutoverDesk $desk, string $list, string $name, bool $active = true): string
    {
        $key = mb_strtolower($name);
        if (isset($this->lists[$list][$key])) {
            return $this->lists[$list][$key];
        }
        $rows = $desk->statements->bound(
            'INSERT INTO ' . $list . ' (name, active) VALUES (?, ?::boolean) RETURNING id::text AS id',
            [$name, $active ? 'true' : 'false']
        );
        $id = RowValue::string($rows[0]['id'] ?? null);
        $this->lists[$list][$key] = $id;

        return $id;
    }

    /**
     * Every PC1 vendor (but those the owner left out, and the store itself) and
     * every PC1 customer, each once, with the roles PC1 gave them.
     */
    private function people(CutoverDays $days, CutoverDesk $desk): void
    {
        $persons = $this->copy->byKey('persons', 'party_id');
        $organizations = $this->copy->byKey('organizations', 'party_id');
        $customers = [];
        foreach ($this->copy->rows('party_roles') as $role) {
            if (($role['role_type'] ?? null) === 'customer' && ($role['status'] ?? null) === 'active') {
                $customers[CutoverRow::text($role, 'party_id', 'a PC1 role')] = true;
            }
        }
        $codes = [];
        $notCarried = [];
        foreach ($this->copy->rows('consignors') as $consignor) {
            $id = CutoverRow::text($consignor, 'consignor_id', 'a PC1 vendor');
            if (isset($this->plan->leftOut[$id])) {
                $this->report->note('Left out', 'PC1 vendor ' . (CutoverRow::optionalText($consignor, 'custom_id') ?? '?') . ': ' . $this->plan->leftOut[$id]);
                $notCarried[] = CutoverRow::optionalText($consignor, 'custom_id');
                continue;
            }
            if ($id === $this->plan->storeConsignor) {
                $notCarried[] = CutoverRow::optionalText($consignor, 'custom_id');
                continue;
            }
            $code = CutoverRow::text($consignor, 'custom_id', 'PC1 vendor ' . $id);
            if (isset($codes[$code])) {
                throw new RuntimeException('two PC1 vendors use number ' . $code . '; the owner must say which keeps it');
            }
            $codes[$code] = true;
            $party = CutoverRow::text($consignor, 'party_id', 'PC1 vendor ' . $code);
            $person = $persons[$party] ?? throw new RuntimeException('PC1 vendor ' . $code . ' is not a person');
            $commission = CutoverRow::bps($consignor, 'default_commission_pct', 'PC1 vendor ' . $code);
            // PC1's exemption is the vendor's own as a buyer (a resale number); in PC2
            // a tax-exempt vendor's items would sell untaxed, so it is not that flag.
            $vendor = $desk->parties->addVendor(new VendorDraft([
                'code' => $code,
                'first_name' => CutoverRow::text($person, 'first_name', 'PC1 vendor ' . $code),
                'last_name' => CutoverRow::text($person, 'last_name', 'PC1 vendor ' . $code),
                'phone' => CutoverRow::optionalText($person, 'phone') ?? '',
                'email' => CutoverRow::optionalText($person, 'email') ?? '',
                'address' => CutoverRow::optionalText($person, 'address') ?? '',
                'city' => '',
                'state' => '',
                'postal' => '',
                'agreement_starts_on' => '',
                'agreement_ends_on' => '',
                'tax_id' => '',
                'notes' => CutoverRow::optionalText($consignor, 'notes') ?? '',
                'tax_exempt' => '',
                'tax_exempt_number' => '',
                'business_name' => '',
            ], $commission));
            $this->vendors[$id] = $vendor;
            $this->commissions[$id] = $commission;
            $this->keys->add('consignors', $id, 'vendors', $vendor);
            $partyId = $this->partyOfVendor($desk, $vendor);
            $this->parties[$party] = $partyId;
            $this->keys->add('parties', $party, 'parties', $partyId);
            if (isset($customers[$party])) {
                $desk->identity->ensureRole($partyId, PartyRoleType::CUSTOMER);
            }
            $this->report->notStandingDiscount($consignor, $code);
            if (isset($this->plan->creditOnly[$id])) {
                $desk->parties->setPayoutMode($vendor, 'credit_only');
                $this->report->note('Payouts', 'Vendor ' . $code . ': ' . $this->plan->creditOnly[$id] . '.');
            }
        }
        // A number PC1 gave a vendor who is not carried over is still never
        // given out again in PC2 (a carried vendor holding it keeps it).
        foreach ($notCarried as $code) {
            if ($code !== null) {
                $desk->statements->bound('SELECT retire_vendor_code(?, ?)', [$code, 'used in PC1']);
            }
        }
        foreach (array_keys($customers) as $party) {
            if (isset($this->parties[$party])) {
                continue;
            }
            $partyId = isset($persons[$party])
                ? $this->customerPerson($desk, $persons[$party])
                : $this->customerOrganization($desk, $organizations[$party] ?? throw new RuntimeException('PC1 customer ' . $party . ' is neither a person nor an organization'));
            $this->parties[$party] = $partyId;
            $this->keys->add('parties', $party, 'parties', $partyId);
        }
        $this->keys->flush($days);
    }

    /**
     * Every PC1 party marked tax exempt (customers, and vendors who buy) is a
     * tax-exempt customer in PC2 with the same permit number, recorded after
     * November is replayed so November's sales stay as PC1 charged them. An
     * Oklahoma sales tax permit (STS-) is a resale exemption; any other number
     * is recorded as "other" for the owner to check.
     */
    public function exemptions(CutoverDays $days, CutoverDesk $desk): void
    {
        $found = [];
        foreach (['persons' => 'a PC1 person', 'organizations' => 'a PC1 business'] as $table => $what) {
            foreach ($this->copy->rows($table) as $row) {
                if (($row['tax_exempt'] ?? false) !== true) {
                    continue;
                }
                $party = CutoverRow::text($row, 'party_id', $what);
                $name = CutoverRow::optionalText($row, 'full_name')
                    ?? CutoverRow::optionalText($row, 'legal_name')
                    ?? trim((CutoverRow::optionalText($row, 'first_name') ?? '') . ' ' . (CutoverRow::optionalText($row, 'last_name') ?? ''));
                $number = CutoverRow::optionalText($row, 'tax_exempt_number');
                if (!isset($this->parties[$party])) {
                    $this->report->note('Customer tax exemptions', $name . ' is not brought over, so neither is the exemption.');
                    continue;
                }
                if ($number === null) {
                    $this->report->note('Customer tax exemptions', $name . ' has no permit number in PC1, so pays sales tax in PC2 until one is entered.');
                    continue;
                }
                $reason = str_starts_with(strtoupper($number), 'STS-') ? 'resale' : 'other';
                $found[] = [$this->parties[$party], $number, $reason];
                $this->report->note('Customer tax exemptions', $name . ' (' . $number . ', ' . $reason . ')');
            }
        }
        if ($found === []) {
            return;
        }
        $days->on($this->plan->throughDay, 'customer tax exemptions from PC1', static function () use ($desk, $found): void {
            foreach ($found as [$party, $number, $reason]) {
                $desk->ceiling->exempted($party, '', '', static function () use ($desk, $party, $number, $reason): void {
                    $desk->statements->change(
                        'INSERT INTO customer_tax_exemptions (party_id, reason, number) VALUES (?::uuid, ?, ?)',
                        [$party, $reason, $number]
                    );
                });
            }
        });
    }

    private function partyOfVendor(CutoverDesk $desk, string $vendor): string
    {
        $rows = $desk->statements->bound('SELECT party_id::text AS party_id FROM vendors WHERE id = ?::uuid', [$vendor]);

        return RowValue::string($rows[0]['party_id'] ?? null);
    }

    /**
     * @param array<string, mixed> $person
     */
    private function customerPerson(CutoverDesk $desk, array $person): string
    {
        $first = CutoverRow::text($person, 'first_name', 'a PC1 customer');
        $last = CutoverRow::optionalText($person, 'last_name') ?? throw new RuntimeException('PC1 customer ' . $first . ' has no last name');
        $full = CutoverRow::optionalText($person, 'full_name');
        $created = $desk->identity->createPerson(
            $first,
            $last,
            $full !== null && $full !== $first . ' ' . $last ? $full : null,
            CutoverRow::optionalText($person, 'phone'),
            CutoverRow::optionalText($person, 'email'),
            new PersonPlace(CutoverRow::optionalText($person, 'address'), null, null, null),
            PartyRoleType::CUSTOMER,
        );

        return $created['party_id'];
    }

    /**
     * A business customer: a party with its legal name and trading name, and
     * its phone and email, the way PC2 keeps an organization.
     *
     * @param array<string, mixed> $organization
     */
    private function customerOrganization(CutoverDesk $desk, array $organization): string
    {
        $legal = CutoverRow::text($organization, 'legal_name', 'a PC1 business customer');
        $party = RowValue::string($desk->statements->rows('INSERT INTO parties DEFAULT VALUES RETURNING id::text AS id')[0]['id'] ?? null);
        $desk->statements->change(
            'INSERT INTO organizations (party_id, legal_name, dba_name) VALUES (?::uuid, ?, ?)',
            [$party, $legal, CutoverRow::optionalText($organization, 'dba_name')]
        );
        $book = $desk->identity->contacts();
        $book->replaceContacts($party, $book->primaryPair(CutoverRow::optionalText($organization, 'phone'), CutoverRow::optionalText($organization, 'email')));
        $desk->identity->ensureRole($party, PartyRoleType::CUSTOMER);

        return $party;
    }

    /**
     * Every PC1 booth, with its asking rent, and every stay that is in effect
     * on or after the day after the cut (those decide rent from here on).
     */
    private function boothsAndStays(CutoverDays $days, CutoverDesk $desk): void
    {
        foreach ($this->copy->rows('booths') as $booth) {
            $id = CutoverRow::text($booth, 'booth_id', 'a PC1 booth');
            $code = CutoverRow::text($booth, 'booth_name', 'PC1 booth ' . $id);
            $rent = CutoverRow::cents($booth, 'monthly_rent', 'PC1 booth ' . $code);
            [$width, $depth] = $this->size(CutoverRow::optionalText($booth, 'size'));
            $created = $desk->parties->addBooth($code, $code, $width, $depth, null, $rent > 0 ? $rent : null);
            if (($booth['status'] ?? null) !== 'active') {
                $desk->statements->change('UPDATE booths SET active = false WHERE id = ?::uuid', [$created]);
            }
            $this->booths[$id] = $created;
            $this->keys->add('booths', $id, 'booths', $created);
        }
        $after = $this->cutEnd->setTimezone(new DateTimeZone($this->zone))->format('Y-m-d');
        foreach ($this->copy->rows('consignor_booth_assignments') as $stay) {
            $id = CutoverRow::text($stay, 'consignor_booth_assignment_id', 'a PC1 stay');
            $starts = CutoverRow::date($stay, 'started_at') ?? throw new RuntimeException('PC1 stay ' . $id . ' has no start');
            $ends = CutoverRow::date($stay, 'ended_at') ?? CutoverRow::date($stay, 'scheduled_end_on');
            $vendor = CutoverRow::text($stay, 'consignor_id', 'PC1 stay ' . $id);
            if ($ends !== null && $ends < $after) {
                $this->report->pastStay($stay);
                continue;
            }
            // $0 is a rent-free stay (owner 12-04: someone who works in the store for the booth).
            $rent = CutoverRow::cents($stay, 'monthly_rent', 'PC1 stay ' . $id);
            if ($rent === 0) {
                $this->report->rentFreeStay($stay);
            }
            // Rent before the cut was settled in PC1 (12-04: only what is needed going
            // forward comes over), so a stay already running starts in PC2 the day
            // after the cut and PC2 charges it from then on.
            $starts = max($starts, $after);
            $vendorId = $this->vendors[$vendor] ?? throw new RuntimeException('PC1 stay ' . $id . ' names a vendor that was not brought over');
            $boothId = $this->booths[CutoverRow::text($stay, 'booth_id', 'PC1 stay ' . $id)] ?? throw new RuntimeException('PC1 stay ' . $id . ' names an unknown booth');
            // A stay already in effect is brought over as an import would (as the demo loads do);
            // a move-in after the cut is a November event and is replayed at the desk.
            $rows = $desk->statements->bound(
                'INSERT INTO booth_assignments (booth_id, vendor_id, starts_on, ends_on)
                 VALUES (?::uuid, ?::uuid, ?::date, ?::date) RETURNING id::text AS id',
                [$boothId, $vendorId, $starts, $ends]
            );
            $stayId = RowValue::string($rows[0]['id'] ?? null);
            $desk->statements->change('INSERT INTO assignment_rent (assignment_id, amount_minor) VALUES (?::uuid, ?)', [$stayId, $rent]);
            $this->stays[$id] = $stayId;
            $this->keys->add('consignor_booth_assignments', $id, 'booth_assignments', $stayId);
        }
        $this->keys->flush($days);
    }

    /**
     * @return array{0: ?int, 1: ?int}
     */
    private function size(?string $size): array
    {
        if ($size !== null && preg_match('/^\s*(\d{1,3})\s*[xX×]\s*(\d{1,3})\s*$/u', $size, $match) === 1 && (int) $match[1] > 0 && (int) $match[2] > 0) {
            return [(int) $match[1], (int) $match[2]];
        }

        return [null, null];
    }

    /**
     * Each item on hand at the close of the cut day, at the quantity it had
     * then: what PC1 has now, plus what has sold since the cut. A piece is a
     * booth piece when its vendor's stay runs on $after, the first day after
     * the cut (stays already running start in PC2 that day).
     */
    private function itemsAtCut(CutoverDays $days, CutoverDesk $desk, string $after): void
    {
        $since = CutoverItems::soldSince($this->copy, $this->cutEnd);
        $maker = new CutoverItems($desk, $this, $this->report);
        $pending = [];
        foreach ($this->copy->rows('items') as $item) {
            $created = CutoverRow::moment($item, 'created_at') ?? throw new RuntimeException('a PC1 item has no created_at');
            if ($created >= $this->cutEnd) {
                continue;
            }
            $id = CutoverRow::text($item, 'item_id', 'a PC1 item');
            $quantity = CutoverItems::onHandNow($item, $this->cutEnd) + ($since[$id] ?? 0);
            if ($quantity < 1) {
                continue;
            }
            $pending[$id] = $maker->values($item, $quantity, $this->plan->storeConsignor, $after);
        }
        foreach (array_combine(array_keys($pending), $maker->insertMany(array_values($pending))) as $id => $made) {
            $this->items[$id] = $made;
            $this->keys->add('items', $id, 'items', $made);
        }
        $this->keys->flush($days);
    }

    /**
     * The list id for an item's name (PC1 list row first, then its text).
     */
    public function itemList(CutoverDesk $desk, string $list, ?string $name): ?string
    {
        return $name === null ? null : $this->listId($desk, $list, $name);
    }

    /**
     * A PC1 list keyed by its id, read once.
     *
     * @return array<string, array<string, mixed>>
     */
    public function listRows(string $table, string $key): array
    {
        return $this->pc1Lists[$table] ??= $this->copy->byKey($table, $key);
    }

    public function vendorId(string $pc1Consignor): string
    {
        return $this->vendors[$pc1Consignor] ?? throw new RuntimeException('PC1 vendor ' . $pc1Consignor . ' was not brought over');
    }

    /**
     * Each vendor's balance at the close of the cut day, from PC1's own
     * vendor ledger: everything PC1 recorded before the first moment after the
     * cut. The other side is the bank, which holds the vendors' money.
     */
    private function opening(CutoverDesk $desk): void
    {
        $balances = CutoverBalances::atCut($this->copy, $this->cutEnd);
        $lines = [];
        $owed = 0;
        foreach ($balances as $consignor => $cents) {
            if ($cents === 0) {
                continue;
            }
            if ($consignor === $this->plan->storeConsignor) {
                $this->report->note('Opening', 'PC1 kept a balance of ' . CutoverReport::money($cents) . ' for vendor 0 (the store); the store\'s own money is not a vendor balance in PC2, so it is not brought over.');
                continue;
            }
            if (isset($this->plan->leftOut[$consignor])) {
                throw new RuntimeException('a vendor the owner left out has a PC1 balance');
            }
            if ($cents < 0) {
                throw new RuntimeException('PC1 vendor ' . $consignor . ' owes the store ' . CutoverReport::money(-$cents) . ' at the cut; the owner must say how that comes over');
            }
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('vendor_payable'), 0, $cents, 'vendor', $this->vendorId($consignor));
            $owed += $cents;
        }
        $rentOwed = 0;
        foreach ($this->rentOwedAtCut() as $stay => $cents) {
            $pc2Stay = $this->stays[$stay] ?? null;
            if ($pc2Stay !== null) {
                $lines[] = PostedLines::entry($desk->ledger->roleAccount('booth_rent_receivable'), $cents, 0, 'assignment', $pc2Stay);
            } else {
                // A stay that ended before the cut does not come over; what it still
                // owed is owed by the vendor (They owe us).
                $lines[] = PostedLines::entry($desk->ledger->roleAccount('vendor_receivable'), $cents, 0, 'vendor', $this->vendorId($this->stayVendor($stay)));
            }
            $rentOwed += $cents;
        }
        if ($rentOwed > 0) {
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('retained_earnings'), 0, $rentOwed, null, null);
            $this->report->note('Opening', CutoverReport::money($rentOwed) . ' of rent and late fees still owed on booths at the cut.');
        }
        $ahead = 0;
        foreach ($this->rentPaidAheadAtCut() as $stay => $cents) {
            $pc2Stay = $this->stays[$stay] ?? throw new RuntimeException('PC1 stay ' . $stay . ' paid rent ahead but is not in effect after the cut');
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('rent_paid_in_advance'), 0, $cents, 'assignment', $pc2Stay);
            $ahead += $cents;
        }
        if ($ahead > 0) {
            $owed += $ahead;
            $this->report->note('Opening', CutoverReport::money($ahead) . ' of rent paid ahead, before the cut, for months after it.');
        }
        $held = 0;
        foreach ($this->certificatesAtCut() as $certificate => $balance) {
            $row = $this->copy->byKey('gift_certificates', 'gift_certificate_id')[$certificate];
            $opened = $desk->statements->bound('SELECT open_stored_value(?, ?) AS id', ['gift_certificate', CutoverRow::text($row, 'code', 'a PC1 gift certificate')]);
            $this->certificates[$certificate] = RowValue::string($opened[0]['id'] ?? null);
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('gift_certificate'), 0, $balance, 'gift_certificate', $this->certificates[$certificate]);
            $held += $balance;
        }
        $owed += $held;
        $store = CutoverItems::storeCost($desk);
        if ($store > 0) {
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('inventory'), $store, 0, null, null);
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('retained_earnings'), 0, $store, null, null);
        }
        if ($owed > 0) {
            $lines[] = PostedLines::entry($desk->ledger->roleAccount('bank'), $owed, 0, null, null);
        }
        if (count($lines) < 2) {
            return;
        }
        $desk->postings->post('post_opening(?::date, ?::jsonb)', [$this->plan->cutDay, PostedLines::entered($lines)]);
        $this->report->note('Opening', CutoverReport::money($held) . ' on ' . count($this->certificates) . ' gift certificates still open.');
        $this->report->note('Opening', CutoverReport::money($owed - $held) . ' owed to vendors at the close of ' . $this->plan->cutDay . ', and ' . CutoverReport::money($store) . ' of store stock at cost.');
    }

    /**
     * Rent and late fees each stay still owed at the close of the cut day.
     * PC1 keeps no charges, so it is read from what settled those months
     * after the cut: rent receipts and payouts for months before the cut, and
     * late fees that were open at the cut.
     *
     * @return array<string, int> PC1 stay id => cents
     */
    private function rentOwedAtCut(): array
    {
        $after = $this->cutEnd->setTimezone(new DateTimeZone($this->zone))->format('Y-m-d');
        $owed = [];
        foreach ($this->copy->rows('booth_rent_receipts') as $receipt) {
            $at = CutoverRow::moment($receipt, 'created_at');
            $quote = $receipt['quoted_json'] ?? null;
            if ($at === null || $at < $this->cutEnd || ($receipt['status'] ?? null) !== 'completed' || !is_array($quote) || !is_array($quote['lines'] ?? null)) {
                continue;
            }
            foreach ($quote['lines'] as $line) {
                if (!is_array($line)) {
                    continue;
                }
                $from = CutoverRow::date($line, 'period_start') ?? '';
                $to = CutoverRow::date($line, 'period_end') ?? '';
                if ($from === '' || $from >= $after) {
                    continue;
                }
                // A line can cover several months; the part before the cut was owed at the cut.
                $months = $this->months($from, $to);
                $before = $this->months($from, (new DateTimeImmutable($after))->modify('-1 day')->format('Y-m-d'));
                $stay = CutoverRow::text($line, 'assignment_id', 'a PC1 rent receipt line');
                $owed[$stay] = ($owed[$stay] ?? 0) + intdiv(CutoverRow::integer($line, 'amount_cents', 'a PC1 rent receipt line') * min($before, $months), $months);
            }
        }
        foreach ($this->copy->rows('rent_deductions') as $deduction) {
            $at = CutoverRow::moment($deduction, 'created_at');
            if ($at === null || $at < $this->cutEnd || ($deduction['payout_id'] ?? null) === null || (CutoverRow::date($deduction, 'period_start') ?? $after) >= $after) {
                continue;
            }
            $stay = CutoverRow::text($deduction, 'assignment_id', 'a PC1 rent deduction');
            $owed[$stay] = ($owed[$stay] ?? 0) + CutoverRow::cents($deduction, 'amount', 'a PC1 rent deduction');
        }
        foreach ($this->copy->rows('booth_rent_late_fees') as $fee) {
            $created = CutoverRow::moment($fee, 'created_at');
            $satisfied = CutoverRow::moment($fee, 'satisfied_at');
            $waived = CutoverRow::moment($fee, 'waived_at');
            if ($created === null || $created >= $this->cutEnd || ($satisfied !== null && $satisfied < $this->cutEnd) || ($waived !== null && $waived < $this->cutEnd)) {
                continue;
            }
            if ($waived !== null && $waived < $this->plan->throughEnd($this->zone)) {
                // The store forgave it in the month the load replays, and the
                // opening is only rent owed: it is not carried as owed, so the
                // vendor owes in PC2 what she owes in PC1.
                $this->report->note('Late fees', 'PC1 waived a ' . CutoverReport::money(CutoverRow::integer($fee, 'amount_cents', 'a PC1 late fee')) . ' late fee from before the cut on ' . CutoverRow::day($waived, $this->zone) . ' (' . (CutoverRow::optionalText($fee, 'waive_note') ?? 'no note') . '); PC2 leaves it out of the rent owed at the opening.');
                continue;
            }
            $stay = CutoverRow::text($fee, 'assignment_id', 'a PC1 late fee');
            $owed[$stay] = ($owed[$stay] ?? 0) + CutoverRow::integer($fee, 'amount_cents', 'a PC1 late fee');
        }
        ksort($owed);

        return array_filter($owed, static fn (int $cents): bool => $cents > 0);
    }

    /**
     * Rent paid at the desk before the cut for months after it (PC1 records
     * which stay and month each payment settled).
     *
     * @return array<string, int> PC1 stay id => cents
     */
    private function rentPaidAheadAtCut(): array
    {
        $after = $this->cutEnd->setTimezone(new DateTimeZone($this->zone))->format('Y-m-d');
        $ahead = [];
        foreach ($this->copy->rows('rent_deductions') as $deduction) {
            $at = CutoverRow::moment($deduction, 'created_at');
            if ($at === null || $at >= $this->cutEnd || ($deduction['rent_receipt_id'] ?? null) === null || (CutoverRow::date($deduction, 'period_start') ?? '') < $after) {
                continue;
            }
            $stay = CutoverRow::text($deduction, 'assignment_id', 'a PC1 rent deduction');
            $ahead[$stay] = ($ahead[$stay] ?? 0) + CutoverRow::cents($deduction, 'amount', 'a PC1 rent deduction');
        }
        ksort($ahead);

        return $ahead;
    }

    private function stayVendor(string $stay): string
    {
        foreach ($this->copy->rows('consignor_booth_assignments') as $row) {
            if (($row['consignor_booth_assignment_id'] ?? null) === $stay) {
                return CutoverRow::text($row, 'consignor_id', 'PC1 stay ' . $stay);
            }
        }
        throw new RuntimeException('PC1 stay ' . $stay . ' is not in the copy');
    }

    private function months(string $from, string $to): int
    {
        $start = new DateTimeImmutable(substr($from, 0, 7) . '-01');
        $end = new DateTimeImmutable(substr($to, 0, 7) . '-01');

        return max(1, (((int) $end->format('Y') - (int) $start->format('Y')) * 12) + (int) $end->format('n') - (int) $start->format('n') + 1);
    }

    /**
     * What is left on each PC1 gift certificate at the cut: what it was sold
     * for, less what was taken off it before the cut.
     *
     * @return array<string, int> PC1 certificate id => cents
     */
    private function certificatesAtCut(): array
    {
        $left = [];
        $now = [];
        $kept = [];
        foreach ($this->copy->rows('gift_certificates') as $row) {
            $id = CutoverRow::text($row, 'gift_certificate_id', 'a PC1 gift certificate');
            $created = CutoverRow::moment($row, 'created_at') ?? throw new RuntimeException('a PC1 gift certificate has no date');
            $now[$id] = CutoverRow::cents($row, 'initial_balance', 'a PC1 gift certificate');
            $kept[$id] = CutoverRow::cents($row, 'balance', 'a PC1 gift certificate');
            if ($created < $this->cutEnd) {
                $left[$id] = $now[$id];
            }
        }
        foreach ($this->copy->rows('payments') as $payment) {
            $certificate = CutoverRow::optionalText($payment, 'reference');
            if (($payment['method'] ?? null) !== 'gift_certificate' || $certificate === null || !isset($now[$certificate])) {
                continue;
            }
            if (($payment['status'] ?? null) !== 'completed' || ($payment['refund_of_id'] ?? null) !== null) {
                throw new RuntimeException('PC1 gift certificate ' . $certificate . ' has a payment that is not a plain completed spend; the move does not know how to carry it');
            }
            $amount = CutoverRow::cents($payment, 'amount', 'a PC1 gift certificate payment');
            $now[$certificate] -= $amount;
            $at = CutoverRow::moment($payment, 'created_at');
            if ($at !== null && $at < $this->cutEnd && isset($left[$certificate])) {
                $left[$certificate] -= $amount;
            }
        }
        // Every certificate's spends must add up to what PC1 itself says is
        // left on it today; otherwise PC1 moved money on it some other way.
        foreach ($now as $certificate => $cents) {
            if ($cents !== $kept[$certificate]) {
                throw new RuntimeException('PC1 gift certificate ' . $certificate . ' holds ' . CutoverReport::money($kept[$certificate]) . ' in PC1, but its spends leave ' . CutoverReport::money($cents));
            }
        }
        foreach ($left as $certificate => $cents) {
            if ($cents < 0) {
                throw new RuntimeException('PC1 gift certificate ' . $certificate . ' was spent past what it held');
            }
        }

        return array_filter($left, static fn (int $cents): bool => $cents > 0);
    }

    /**
     * Vendors PC1 marks inactive are made inactive, through the same rule the
     * vendor page uses. PC2 refuses while a vendor still has items, money or
     * rent open; those stay active and are named in the report.
     */
    private function inactive(CutoverDesk $desk): void
    {
        foreach ($this->copy->rows('consignors') as $consignor) {
            $id = CutoverRow::text($consignor, 'consignor_id', 'a PC1 vendor');
            if (($consignor['status'] ?? null) !== 'inactive' || !isset($this->vendors[$id])) {
                continue;
            }
            try {
                $desk->statements->change('SAVEPOINT cutover_inactive', []);
                $desk->parties->setActive($this->vendors[$id], false);
                $desk->statements->change('RELEASE SAVEPOINT cutover_inactive', []);
            } catch (Throwable $refused) {
                $desk->statements->change('ROLLBACK TO SAVEPOINT cutover_inactive', []);
                $this->report->note('Still active', 'PC1 vendor ' . (CutoverRow::optionalText($consignor, 'custom_id') ?? '?') . ' is inactive in PC1, but PC2 keeps them active: ' . $refused->getMessage());
            }
        }
    }
}
