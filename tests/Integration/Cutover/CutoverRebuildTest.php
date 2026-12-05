<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Cutover;

use CutoverBuild;
use CutoverDays;
use CutoverDesk;
use CutoverKeys;
use CutoverPlan;
use CutoverReplay;
use CutoverReport;
use CutoverSnapshot;
use PDO;
use PerfectConsign\Tests\Support\CutoverCopy;
use PHPUnit\Framework\TestCase;

/**
 * A small PC1 store moved into PC2 end to end, the way bin/cutover-rebuild.php
 * moves Becca's: the store is made, every vendor and customer comes over with
 * the roles PC1 gave them, the items on hand at the cut come over at the
 * count they had then, and November is replayed through PC2's own desk. At
 * the end each item's count is what PC1 had on Nov 30 (what PC1 has now plus
 * what sold in December), the vendors' and customers' records are PC1's, and
 * a second rebuild makes exactly the same books.
 */
final class CutoverRebuildTest extends TestCase
{
    private const SLUG = 'cutover-test';
    private const OWNER = 'cutover-test-owner@example.test';
    private const ZONE = 'America/Chicago';

    private const STORE = 'c0000000-0000-4000-8000-000000000000';
    private const ANN = 'c0000000-0000-4000-8000-000000000007';
    private const BOB = 'c0000000-0000-4000-8000-000000000008';
    private const CAT = 'c0000000-0000-4000-8000-000000000009';
    private const LEFT = 'c0000000-0000-4000-8000-000000000010';

    private PDO $pdo;

    private string $parent;

    public static function setUpBeforeClass(): void
    {
        CutoverCopy::loadLoader();
    }

    protected function setUp(): void
    {
        $this->pdo = new PDO(
            'pgsql:host=' . $this->env('PC2_DB_HOST') . ';port=' . $this->env('PC2_DB_PORT') . ';dbname=' . $this->env('PC2_DB_NAME'),
            $this->env('PC2_DB_USER'),
            $this->env('PC2_DB_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, \Pdo\Pgsql::ATTR_DISABLE_PREPARES => true],
        );
        $this->parent = sys_get_temp_dir() . '/cutover-rebuild-' . bin2hex(random_bytes(4));
        $this->removeStore();
    }

    protected function tearDown(): void
    {
        $this->removeStore();
        CutoverCopy::remove($this->parent);
    }

    public function testTheStoreComesOverAsPc1HadItAndRebuildsTheSame(): void
    {
        $copy = CutoverSnapshot::open($this->copy()->write($this->parent));
        [$schema, $report] = $this->rebuild($copy);

        // Items: each at the count PC1 had at the close of Nov 30.
        $items = $this->rows($schema, "SELECT i.code, i.quantity, i.placement, i.price_minor, i.commission_bps, i.cost_minor, v.code AS vendor,
                                              d.name AS department, s.name AS size, c.name AS condition
                                       FROM items AS i LEFT JOIN vendors AS v ON v.id = i.vendor_id
                                       LEFT JOIN departments AS d ON d.id = i.department_id
                                       LEFT JOIN sizes AS s ON s.id = i.size_id LEFT JOIN conditions AS c ON c.id = i.condition_id
                                       ORDER BY i.code");
        $byCode = array_column($items, null, 'code');
        self::assertSame(['A-1', 'A-10', 'A-2', 'A-6', 'A-7', 'A-8', 'C-5', 'S-4'], array_keys($byCode), 'sold before the cut (A-3) and added after Nov 30 (A-9) stay out');
        self::assertSame(1, $byCode['A-1']['quantity']);
        self::assertSame('booth', $byCode['A-1']['placement'], 'a vendor with a booth stay and no expiry has a booth piece');
        self::assertSame(1250, $byCode['A-1']['price_minor']);
        self::assertSame('7', $byCode['A-1']['vendor']);
        self::assertNull($byCode['A-1']['commission_bps'], 'a piece at its vendor\'s own rate keeps no rate of its own');
        self::assertSame(0, $byCode['A-2']['quantity'], 'on hand at the cut, sold in November');
        self::assertSame(0, $byCode['A-6']['quantity'], 'on hand at the cut, picked up in November');
        self::assertSame(2, $byCode['A-7']['quantity'], 'came in during November with three; one was a missed sale');
        self::assertSame(0, $byCode['A-8']['quantity'], 'came in and was picked up in November');
        self::assertSame(1, $byCode['A-10']['quantity'], 'sold in December, so still on hand on Nov 30');
        self::assertSame('store', $byCode['S-4']['placement']);
        self::assertNull($byCode['S-4']['vendor']);
        self::assertSame(3, $byCode['S-4']['quantity']);
        self::assertSame(150, $byCode['S-4']['cost_minor']);
        self::assertSame('consigned', $byCode['C-5']['placement']);
        self::assertSame(2500, $byCode['C-5']['commission_bps']);
        self::assertSame('Christmas', $byCode['C-5']['department']);
        self::assertSame('Large', $byCode['C-5']['size']);
        self::assertSame('Good', $byCode['C-5']['condition']);

        // Vendors: the store itself and the vendor the owner left out stay out,
        // and neither number is given out again.
        $vendors = array_column($this->rows($schema, 'SELECT code, active, commission_bps FROM vendors ORDER BY code'), null, 'code');
        self::assertSame(['7', '8', '9'], array_map('strval', array_keys($vendors)));
        self::assertTrue($vendors['7']['active']);
        self::assertFalse($vendors['8']['active'], 'inactive in PC1 with nothing open');
        self::assertTrue($vendors['9']['active'], 'inactive in PC1 but still has items: PC2 keeps her active and says so');
        self::assertSame(1000, $vendors['7']['commission_bps']);
        $retired = array_column($this->rows($schema, "SELECT code FROM vendor_codes_used WHERE code IN ('0', '10') ORDER BY code"), 'code');
        self::assertSame(['0', '10'], $retired);

        // Customers: each with PC1's name, contacts and roles; exemptions as PC1 had them.
        $customers = $this->rows($schema, "SELECT COALESCE(p.first_name || ' ' || p.last_name, o.legal_name) AS name,
                                                  (SELECT string_agg(x.reason || ' ' || x.number, ',') FROM customer_tax_exemptions AS x WHERE x.party_id = r.party_id) AS exempt,
                                                  (SELECT value FROM party_contacts AS c WHERE c.party_id = r.party_id AND c.method = 'email') AS email,
                                                  EXISTS (SELECT 1 FROM vendors AS v WHERE v.party_id = r.party_id) AS vendor
                                           FROM party_roles AS r
                                           LEFT JOIN persons AS p ON p.party_id = r.party_id
                                           LEFT JOIN organizations AS o ON o.party_id = r.party_id
                                           WHERE r.role_type = 'customer' AND r.status = 'active'
                                           ORDER BY 1");
        self::assertSame([
            ['name' => 'Acme Church', 'exempt' => 'other CH-9', 'email' => null, 'vendor' => false],
            ['name' => 'Ann Avery', 'exempt' => null, 'email' => 'ann@example.test', 'vendor' => true],
            ['name' => 'Dee Dunn', 'exempt' => 'resale STS-12345', 'email' => 'dee@example.test', 'vendor' => false],
        ], $customers);

        // Money: Ann's opening, her share of November's sale and of the piece
        // that left without being rung up; the store's stock at cost; nothing
        // for the store's own PC1 balance.
        self::assertSame(5000 + 900 + 450, $this->vendorOwed($schema, '7'));
        self::assertSame(1234, $this->vendorOwed($schema, '9'));
        $inventory = $this->rows($schema, "SELECT COALESCE(sum(l.debit_minor - l.credit_minor), 0)::bigint AS cents FROM journal_lines AS l JOIN chart_roles AS r ON r.account_id = l.account_id WHERE r.role = 'inventory'");
        self::assertSame(450, $inventory[0]['cents']);
        $sale = $this->rows($schema, "SELECT count(*) AS n FROM journals WHERE source_type = 'sale' AND posting_date = '2026-11-14'");
        self::assertSame(1, $sale[0]['n']);

        // Every record made is keyed to its PC1 record.
        $keys = array_column($this->rows($schema, 'SELECT source_table, count(*) AS n FROM cutover_source_keys GROUP BY 1 ORDER BY 1'), 'n', 'source_table');
        self::assertSame(8, $keys['items']);
        self::assertSame(3, $keys['consignors']);
        self::assertSame(5, $keys['parties']);
        self::assertSame(1, $keys['sale_items'], 'the missed sale');

        // The owner reads what did not come over as PC1 had it.
        self::assertStringContainsString('PC1 vendor 9 is inactive in PC1, but PC2 keeps them active', $report);
        self::assertStringContainsString('owner test: vendor 10 left out', $report);
        self::assertStringContainsString('On 2026-11-20 PC1 moved a sold line from vendor 9 to vendor 7', $report);
        self::assertStringNotContainsString('Sale totals', $report, 'the November sale comes to PC1\'s total');

        // A second rebuild makes the same books, posting for posting.
        $first = $this->fingerprint($schema);
        [$again] = $this->rebuild(CutoverSnapshot::open($copy->directory()));
        self::assertNotSame($schema, $again, 'the rebuild makes the store again');
        self::assertSame($first, $this->fingerprint($again));
    }

    public function testAReturnAfterTheCutStopsTheRebuildBeforeTheStoreIsWiped(): void
    {
        [$schema] = $this->rebuild(CutoverSnapshot::open($this->copy()->write($this->parent)));
        $refused = CutoverSnapshot::open($this->copy()
            ->store('sale_returns', [['sale_return_id' => $this->id(900), 'return_number' => 'R-9', 'created_at' => '2026-11-16T15:00:00+00:00']])
            ->write($this->parent, '20261205T000000Z'));
        $build = new CutoverBuild($this->pdo, $refused, $this->plan(), new CutoverKeys(), new CutoverReport());
        try {
            CutoverReplay::refuseGiveBacks($refused, $build->cutEnd(), $build->zone());
            self::fail('a return in November must stop the rebuild');
        } catch (\RuntimeException $stopped) {
            self::assertStringContainsString('PC1 return R-9 on 2026-11-16', $stopped->getMessage());
        }
        $still = $this->pdo->prepare('SELECT schema_name FROM platform.tenants WHERE slug = ?');
        $still->execute([self::SLUG]);
        self::assertSame($schema, $still->fetchColumn(), 'the store that was there is still there');
    }

    /**
     * @return array{0: string, 1: string} the store's schema and the load report
     */
    private function rebuild(CutoverSnapshot $copy): array
    {
        $plan = $this->plan();
        $keys = new CutoverKeys();
        $report = new CutoverReport();
        $build = new CutoverBuild($this->pdo, $copy, $plan, $keys, $report);
        CutoverReplay::refuseGiveBacks($copy, $build->cutEnd(), $build->zone());
        $schema = $build->store(dirname(__DIR__, 3) . '/sql');
        $days = new CutoverDays($this->pdo, $schema);
        $desk = new CutoverDesk($this->pdo);
        $build->build($days, $desk);
        (new CutoverReplay($copy, $plan, $build, $keys, $report))->replay($days, $desk);
        $build->exemptions($days, $desk);
        $written = $report->write($this->parent);
        $text = (string) file_get_contents($written);
        unlink($written);

        return [$schema, $text];
    }

    private function plan(): CutoverPlan
    {
        return new CutoverPlan(
            pc1Slug: 'test-store',
            slug: self::SLUG,
            city: 'Sallisaw',
            state: 'OK',
            cutDay: '2026-10-31',
            throughDay: '2026-11-30',
            storeConsignor: self::STORE,
            leftOut: [self::LEFT => 'owner test: vendor 10 left out'],
        );
    }

    /**
     * Everything a rebuild posts and makes, without the ids and clock times
     * that differ from one rebuild to the next.
     *
     * @return list<array<string, mixed>>
     */
    private function fingerprint(string $schema): array
    {
        return $this->rows($schema, "SELECT j.posting_key IS NOT NULL AND j.posting_key !~ '[0-9a-f]{8}-[0-9a-f]{4}-' AS keyed_by_pc1,
                                            CASE WHEN j.posting_key ~ '[0-9a-f]{8}-[0-9a-f]{4}-' THEN NULL ELSE j.posting_key END AS posting_key,
                                            j.posting_date::text AS posting_date, j.source_type, a.code AS account,
                                            l.debit_minor, l.credit_minor, l.subledger_type, v.code AS vendor
                                     FROM journals AS j JOIN journal_lines AS l ON l.journal_id = j.id
                                     JOIN accounts AS a ON a.id = l.account_id
                                     LEFT JOIN vendors AS v ON l.subledger_type = 'vendor' AND v.id::text = l.subledger_ref
                                     ORDER BY j.posting_date, j.source_type, 2 NULLS FIRST, a.code, l.debit_minor, l.credit_minor, vendor NULLS FIRST");
    }

    private function vendorOwed(string $schema, string $code): int
    {
        $rows = $this->rows($schema, "SELECT COALESCE(sum(l.credit_minor - l.debit_minor), 0)::bigint AS cents
                                      FROM journal_lines AS l JOIN chart_roles AS r ON r.account_id = l.account_id AND r.role = 'vendor_payable'
                                      JOIN vendors AS v ON l.subledger_type = 'vendor' AND v.id::text = l.subledger_ref
                                      WHERE v.code = " . $this->pdo->quote($code));
        $cents = $rows[0]['cents'] ?? null;
        self::assertIsInt($cents);

        return $cents;
    }

    /**
     * @return list<array<string, mixed>>
     */
    private function rows(string $schema, string $sql): array
    {
        self::assertMatchesRegularExpression('/^tenant_[0-9a-f]{32}$/', $schema);
        $this->pdo->exec('SET search_path TO ' . $schema . ', pg_catalog, extensions');
        try {
            $statement = $this->pdo->query($sql);
            self::assertNotFalse($statement);
            /** @var list<array<string, mixed>> $rows */
            $rows = $statement->fetchAll(PDO::FETCH_ASSOC);
        } finally {
            $this->pdo->exec('RESET search_path');
        }

        return $rows;
    }

    private function removeStore(): void
    {
        $found = $this->pdo->prepare('SELECT EXISTS (SELECT 1 FROM platform.cutover_rehearsals WHERE slug = ?) AS rehearsed, EXISTS (SELECT 1 FROM platform.tenants WHERE slug = ?) AS made');
        $found->execute([self::SLUG, self::SLUG]);
        $state = $found->fetch(PDO::FETCH_ASSOC);
        self::assertIsArray($state);
        if ($state['made'] === true && $state['rehearsed'] === true) {
            $this->pdo->prepare('SELECT platform.wipe_rehearsal(?)')->execute([self::SLUG]);
        }
        if ($state['rehearsed'] === true) {
            $this->pdo->prepare('SELECT platform.end_rehearsal(?)')->execute([self::SLUG]);
        }
        $this->pdo->prepare('DELETE FROM platform.mail_owner_only WHERE slug = ?')->execute([self::SLUG]);
    }

    private function copy(): CutoverCopy
    {
        $hash = password_hash('not-a-real-password', PASSWORD_BCRYPT);
        $register = $this->id(1);
        $drawer = $this->id(2);

        return (new CutoverCopy())
            ->public('tenants', [['tenant_id' => $this->id(3), 'tenant_name' => 'Test Bargains', 'slug' => 'test-store', 'settings' => $this->settings()]])
            ->public('users', [['id' => $this->id(4), 'email' => self::OWNER, 'password_hash' => $hash]])
            ->public('tenant_users', [['tenant_id' => $this->id(3), 'user_id' => $this->id(4)]])
            ->public('activity_log', [[
                'action' => 'sale.line_reassign_consignor', 'created_at' => '2026-11-20T16:00:00+00:00',
                'payload' => ['from_consignor_id' => self::CAT, 'to_consignor_id' => self::ANN, 'sale_item_id' => $this->id(700)],
            ]])
            ->store('consignors', [
                $this->consignor(self::STORE, '0', 'p-store', 'active'),
                $this->consignor(self::ANN, '7', 'p-ann', 'active'),
                $this->consignor(self::BOB, '8', 'p-bob', 'inactive'),
                $this->consignor(self::CAT, '9', 'p-cat', 'inactive'),
                $this->consignor(self::LEFT, '10', 'p-left', 'inactive'),
            ])
            ->store('persons', [
                $this->person('p-store', 'Store', null),
                $this->person('p-ann', 'Ann', 'Avery', 'ann@example.test'),
                $this->person('p-bob', 'Bob', 'Burns'),
                $this->person('p-cat', 'Cat', 'Cole'),
                $this->person('p-left', 'Emma', 'Left'),
                $this->person('p-dee', 'Dee', 'Dunn', 'dee@example.test', 'STS-12345'),
            ])
            ->store('organizations', [[
                'party_id' => 'p-org', 'legal_name' => 'Acme Church', 'dba_name' => null, 'phone' => null, 'email' => null,
                'address' => null, 'tax_exempt' => true, 'tax_exempt_number' => 'CH-9', 'military_exempt' => false,
            ]])
            ->store('party_roles', [
                ['party_id' => 'p-ann', 'role_type' => 'consignor', 'status' => 'active'],
                ['party_id' => 'p-ann', 'role_type' => 'customer', 'status' => 'active'],
                ['party_id' => 'p-dee', 'role_type' => 'customer', 'status' => 'active'],
                ['party_id' => 'p-org', 'role_type' => 'customer', 'status' => 'active'],
            ])
            ->store('booths', [['booth_id' => 'b-12', 'booth_name' => '12', 'monthly_rent' => 20.0, 'size' => '10x8', 'status' => 'active']])
            ->store('consignor_booth_assignments', [[
                'consignor_booth_assignment_id' => 'stay-ann', 'consignor_id' => self::ANN, 'booth_id' => 'b-12',
                'started_at' => '2026-10-01', 'ended_at' => null, 'scheduled_end_on' => null, 'monthly_rent' => 20.0,
            ]])
            ->store('registers', [['register_id' => $register, 'register_code' => 'main']])
            ->store('register_sessions', [[
                'register_session_id' => $drawer, 'register_id' => $register, 'session_number' => 1,
                'opened_at' => '2026-11-14T15:00:00+00:00', 'closed_at' => '2026-11-14T23:00:00+00:00',
                'opening_cash' => 100.0, 'closing_cash' => 100.0, 'opening_cash_counts' => null, 'closing_cash_counts' => null,
                'tender_card' => 10.99, 'tender_check' => 0.0,
            ]])
            ->store('items', [
                $this->item('A-1', self::ANN, 'available', 1, 12.50, '2026-10-05T15:00:00+00:00'),
                $this->item('A-2', self::ANN, 'sold', 0, 10.00, '2026-10-06T15:00:00+00:00'),
                $this->item('A-3', self::ANN, 'sold', 0, 9.00, '2026-10-07T15:00:00+00:00'),
                $this->item('S-4', self::STORE, 'available', 3, 4.00, '2026-10-08T15:00:00+00:00', ['cost_of_goods_cents' => 150, 'store_share_pct' => 100.0]),
                $this->item('C-5', self::CAT, 'available', 2, 7.00, '2026-10-09T15:00:00+00:00', ['store_share_pct' => 25.0, 'department_text' => 'Christmas', 'size' => 'Large', 'condition' => 'Good']),
                $this->item('A-6', self::ANN, 'picked_up', 1, 5.00, '2026-10-10T15:00:00+00:00', ['updated_at' => '2026-11-20T18:00:00+00:00']),
                $this->item('A-7', self::ANN, 'available', 2, 5.00, '2026-11-10T15:00:00+00:00'),
                $this->item('A-8', self::ANN, 'picked_up', 1, 6.00, '2026-11-12T15:00:00+00:00', ['updated_at' => '2026-11-25T18:00:00+00:00']),
                $this->item('A-9', self::ANN, 'available', 1, 6.00, '2026-12-02T15:00:00+00:00'),
                $this->item('A-10', self::ANN, 'sold', 0, 8.00, '2026-10-11T15:00:00+00:00'),
            ])
            ->store('sales', [
                $this->sale(10, 'S-OCT', '2026-10-15T18:00:00+00:00', 9.00, null),
                $this->sale(11, 'S-NOV', '2026-11-14T18:00:00+00:00', 10.99, $drawer),
                $this->sale(12, 'S-MISS', '2026-11-20T18:00:00+00:00', 5.00, null),
                $this->sale(13, 'S-DEC', '2026-12-02T18:00:00+00:00', 8.00, null),
            ])
            ->store('sale_items', [
                $this->line(100, 10, 'A-3', 9.00, 0.90, self::ANN),
                $this->line(110, 11, 'A-2', 10.00, 1.00, self::ANN),
                $this->line(120, 12, 'A-7', 5.00, 0.50, self::ANN),
                $this->line(130, 13, 'A-10', 8.00, 0.80, self::ANN),
            ])
            ->store('payments', [
                $this->payment(200, 10, 'cash', 9.00),
                $this->payment(201, 11, 'card', 10.99),
                $this->payment(202, 12, 'store_absorbed', 5.00),
                $this->payment(203, 13, 'cash', 8.00),
            ])
            ->store('consignor_ledger_entries', [
                ['consignor_id' => self::ANN, 'occurred_at' => '2026-10-20T15:00:00+00:00', 'amount_cents' => 5000],
                ['consignor_id' => self::ANN, 'occurred_at' => '2026-11-14T18:00:00+00:00', 'amount_cents' => 900],
                ['consignor_id' => self::CAT, 'occurred_at' => '2026-10-21T15:00:00+00:00', 'amount_cents' => 1234],
                ['consignor_id' => self::STORE, 'occurred_at' => '2026-10-22T15:00:00+00:00', 'amount_cents' => 500],
            ]);
    }

    /**
     * PC1's store settings, shaped as Becca's store keeps them.
     *
     * @return array<string, mixed>
     */
    private function settings(): array
    {
        return [
            'store_timezone' => self::ZONE, 'tax_config' => ['rate' => 0.09917, 'apply_by_default' => true],
            'default_commission_pct' => 10, 'cash_rounding_increment' => 5, 'expiration_days' => 0,
            'booth_rentals_enabled' => true, 'booth_rent_cycle_day' => 1, 'booth_rent_deduct_from_payout' => true,
            'booth_rent_late_fees_enabled' => true, 'booth_rent_late_fee_mode' => 'flat_escalation', 'booth_rent_late_fee_grace_days' => 10,
            'booth_rent_late_fee_initial_amount' => '10.00', 'booth_rent_late_fee_additional_period_amount' => '10.00',
            'receipt_footer_text' => 'Thank you', 'label_sheet_profile' => 'avery_94073',
            'intake_show_brand' => false, 'intake_show_color' => false, 'intake_show_category' => true,
            'intake_show_size' => false, 'intake_show_condition' => false, 'intake_show_department' => false,
            'consignor_self_service_items_enabled' => true,
            'store_address' => '1 Main St', 'store_phone' => '555-0100', 'store_email' => self::OWNER,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    private function consignor(string $id, string $code, string $party, string $status): array
    {
        return [
            'consignor_id' => $id, 'custom_id' => $code, 'party_id' => $party, 'default_commission_pct' => 10.0, 'status' => $status,
            'notes' => null, 'default_pos_line_discount_type' => null, 'default_pos_line_discount_value' => null,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    private function person(string $party, string $first, ?string $last, ?string $email = null, ?string $exempt = null): array
    {
        return [
            'party_id' => $party, 'first_name' => $first, 'last_name' => $last, 'full_name' => trim($first . ' ' . ($last ?? '')),
            'phone' => null, 'email' => $email, 'address' => null,
            'tax_exempt' => $exempt !== null, 'tax_exempt_number' => $exempt, 'military_exempt' => false,
        ];
    }

    /**
     * @param array<string, mixed> $more
     * @return array<string, mixed>
     */
    private function item(string $sku, string $consignor, string $status, int $quantity, float $price, string $created, array $more = []): array
    {
        return array_merge([
            'item_id' => 'item-' . $sku, 'sku' => $sku, 'barcode' => 'BC' . $sku, 'description' => 'Piece ' . $sku,
            'consignor_id' => $consignor, 'status' => $status, 'quantity' => $quantity, 'price' => $price,
            'intake_date' => substr($created, 0, 10), 'expiry_date' => null, 'created_at' => $created, 'updated_at' => $created,
            'cost_of_goods_cents' => null, 'store_share_pct' => 10.0, 'tax_exempt' => false,
            'brand_id' => null, 'brand_text' => null, 'color_id' => null, 'color_text' => null, 'category_id' => null, 'category_text' => null,
            'size' => null, 'condition' => null, 'department_id' => null, 'department_text' => null,
        ], $more);
    }

    /**
     * @return array<string, mixed>
     */
    private function sale(int $id, string $number, string $at, float $total, ?string $drawer): array
    {
        return [
            'sale_id' => $this->id($id), 'sale_number' => $number, 'created_at' => $at, 'updated_at' => $at, 'status' => 'completed',
            'register_session_id' => $drawer, 'customer_party_id' => null, 'tax_exempt' => false, 'military_exempt' => false, 'total' => $total,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    private function line(int $id, int $sale, string $sku, float $price, float $storeShare, string $consignor): array
    {
        return [
            'sale_item_id' => $this->id($id), 'sale_id' => $this->id($sale), 'item_id' => 'item-' . $sku, 'consignor_id' => $consignor,
            'quantity' => 1, 'returned_quantity' => 0, 'unit_price' => $price, 'discount_amount' => 0.0, 'store_share' => $storeShare,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    private function payment(int $id, int $sale, string $method, float $amount): array
    {
        return [
            'payment_id' => $this->id($id), 'sale_id' => $this->id($sale), 'method' => $method, 'amount' => $amount,
            'reference' => null, 'status' => 'completed', 'refund_of_id' => null, 'created_at' => '2026-11-14T18:00:00+00:00',
        ];
    }

    private function id(int $n): string
    {
        return sprintf('00000000-0000-4000-8000-%012d', $n);
    }

    private function env(string $name): string
    {
        $value = getenv($name);
        self::assertIsString($value, $name . ' is required');
        self::assertNotSame('', $value, $name . ' is required');

        return $value;
    }
}
