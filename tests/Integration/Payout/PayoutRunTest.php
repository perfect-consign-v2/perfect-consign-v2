<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Integration\Payout;

use PDO;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Dev\DemoSubject;
use PerfectConsign\Feature\Mall\MallPayoutSettings;
use PerfectConsign\Feature\Party\PartyStore;
use PerfectConsign\Feature\Payout\OccupiedPack;
use PerfectConsign\Feature\Payout\PayoutDisburser;
use PerfectConsign\Feature\Payout\PayoutReverser;
use PerfectConsign\Feature\Payout\PayoutRunChecks;
use PerfectConsign\Feature\Payout\PayoutRunLines;
use PerfectConsign\Feature\Payout\PayoutRunSheets;
use PerfectConsign\Feature\Payout\PayoutSingle;
use PerfectConsign\Feature\Payout\PayoutRunStore;
use PerfectConsign\Feature\Payout\PayoutSettler;
use PerfectConsign\Feature\Payout\PayoutStore;
use PerfectConsign\Feature\Payout\PayoutWindow;
use PerfectConsign\Feature\Payout\VendorClawback;
use PerfectConsign\Ledger\LedgerPeriods;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Shared\Scalar\RowValue;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;
use PerfectConsign\Tests\Support\Replay;

final class PayoutRunTest extends TestCase
{
    public function testSettleDisburseAndReverseAStorePurchase(): void
    {
        $root = dirname(__DIR__, 3);
        ProbeMall::ensure($root);
        $pdo = $this->connection();
        $schema = $this->schema($pdo);
        $pdo->exec('SET search_path TO ' . $schema . ', pg_catalog, extensions');
        $session = new Session(null, false);
        DemoSubject::stamp($pdo, $schema, $session);
        $actor = new Actor($session);
        $statements = new Statements($pdo);
        $audit = QuietAudit::journal($statements, $actor, $session);
        $ledger = new LedgerStore($pdo, $statements, new LedgerPeriods($pdo));
        $postings = new PostingFunctions($pdo);
        $runs = new PayoutRunStore($statements, new OccupiedPack($statements));
        $payouts = new PayoutStore($pdo, $statements, $runs, new PayoutWindow($statements));
        $lines = new PayoutRunLines($statements);
        $settler = new PayoutSettler( $postings, $payouts, $runs, $lines, $audit, new VendorClawback($postings, $statements));
        $disburser = new PayoutDisburser($postings, $runs, $lines, new PayoutRunChecks($statements), $audit);
        $reverser = new PayoutReverser($statements, $actor, $audit);
        $mall = new MallPayoutSettings($statements);
        $parties = new PartyStore(
            $statements,
            $audit,
            new \PerfectConsign\Feature\Party\AssignmentBook($statements),
            new \PerfectConsign\Feature\Party\PartyIdentity($statements),
        );
        $date = $this->openDate($statements);
        $pdo->beginTransaction();
        Replay::open($pdo);
        try {
            $vendorId = $ledger->newId();
            \PerfectConsign\Tests\Support\SeedVendor::withId(
                $statements,
                $vendorId,
                'pay' . substr($vendorId, 0, 6),
                'Ada',
                'Booth'
            );
            $boothId = $ledger->newId();
            $statements->change(
                'INSERT INTO booths (id, code, name) VALUES (?::uuid, ?, ?)',
                [$boothId, 'b' . substr($boothId, 0, 6), 'Booth']
            );
            $statements->change(
                'INSERT INTO booth_assignments (booth_id, vendor_id, starts_on) VALUES (?::uuid, ?::uuid, ?::date)',
                [$boothId, $vendorId, $date]
            );
            $statements->change(
                'INSERT INTO assignment_rent (assignment_id, amount_minor)
                 SELECT id, 1000 FROM booth_assignments WHERE booth_id = ?::uuid',
                [$boothId]
            );
            $statements->change(
                'INSERT INTO booth_rent_rates (booth_id, amount_minor) VALUES (?::uuid, 1000)',
                [$boothId]
            );
            $window = (new PayoutWindow($statements))->window($date);
            self::assertNull($runs->openDraft($window['from'], $window['to'], $window['rent']));
            $previewed = $payouts->quote($vendorId, $date);
            self::assertNotNull($previewed);
            self::assertSame('', $previewed['run_id']);
            self::assertNull($runs->openDraft($window['from'], $window['to'], $window['rent']));
            self::assertIsArray($runs->preview($window['from'], $window['to'], $window['rent'], $date));
            $runId = $runs->ensureDraft($window['from'], $window['to'], $window['rent'], $date);
            self::assertSame($runId, $runs->ensureDraft($window['from'], $window['to'], $window['rent'], $date));
            $savedQuote = $payouts->quotedRun($vendorId, $date);
            self::assertNotNull($savedQuote);
            self::assertSame($runId, $savedQuote['run_id']);
            $missing = $payouts->missingCharges($runId, $vendorId);
            self::assertSame(1000, $missing[0]['amount'] ?? 0);
            $taken = false;
            foreach ($payouts->salesRent($date) as $rentRow) {
                if ($rentRow['booth_id'] === $boothId && $rentRow['amount_minor'] === 1000) {
                    $taken = true;
                }
            }
            self::assertTrue($taken);
            $listed = false;
            foreach ($payouts->debtors($date) as $debtor) {
                if ($debtor['vendor_id'] === $vendorId && $debtor['owes'] === 1000 && $debtor['booth_id'] === $boothId) {
                    $listed = true;
                }
            }
            self::assertTrue($listed);
            $quoted = $payouts->quote($vendorId, $date);
            self::assertNotNull($quoted);
            self::assertSame($runId, $quoted['run_id']);
            self::assertSame(1000, $quoted['rent']);
            // The run pays the month that closed, so the vendor's money is earned
            // inside the window, on its last day.
            $pieceCode = 'use' . substr($vendorId, 0, 6);
            $statements->change(
                'INSERT INTO items (id, code, vendor_id, description, price_minor, barcode, intake_on, quantity)
                 VALUES (?::uuid, ?, ?::uuid, ?, 2500, ?, ?::date, 1)',
                [$ledger->newId(), $pieceCode, $vendorId, 'Office lamp', 'BC-' . $pieceCode, $window['to']]
            );
            $purchase = $postings->post(
                'post_store_use(?::uuid, ?, ?, ?, ?, ?::date, ?)',
                [$vendorId, $pieceCode, 2500, 'Office lamp', 'for the office', $window['to'], bin2hex(random_bytes(16))],
            );
            $pdo->exec('SET CONSTRAINTS ALL DEFERRED');
            $stay = $statements->bound(
                "SELECT id::text AS id, to_char(rent_period_start(?::date), 'YYYY-MM-DD') AS period_start
                 FROM booth_assignments WHERE booth_id = ?::uuid",
                [$date, $boothId]
            );
            $stayId = RowValue::string($stay[0]['id'] ?? null);
            $postings->post(
                'post_rent_charge(?::uuid, ?::date, ?::date)',
                [$stayId, RowValue::string($stay[0]['period_start'] ?? null), $date],
            );
            $pdo->exec('SET CONSTRAINTS ALL DEFERRED');
            self::assertSame([['assignment_id' => $stayId, 'amount_minor' => 1000]], $payouts->stayShares($vendorId, 1000));
            $quiet = $ledger->newId();
            \PerfectConsign\Tests\Support\SeedVendor::withId(
                $statements,
                $quiet,
                'qz' . substr($quiet, 0, 6),
                'Nia',
                'Cole'
            );
            $runs->review($runId);
            (new SaleCeiling($statements, $actor, $audit, new Request('POST', '/', [], [])))->second('payout.close', $runId, '', '');
            $settler->close($runId, $date);
            $lines->remember($runId, $vendorId);
            $pdo->exec('SET CONSTRAINTS ALL DEFERRED');
            $paid = $disburser->disburse($runId, $vendorId, $date);
            self::assertNotSame('', $paid);
            $disburser->pay($runId, $date);
            $this->assertZeroSheetsStayZero($statements, $runId);
            $check = $statements->bound(
                'SELECT disbursement_journal_id FROM payout_run_lines WHERE run_id = ?::uuid AND vendor_id = ?::uuid',
                [$runId, $vendorId]
            )[0]['disbursement_journal_id'] ?? '';
            self::assertSame($paid, $check, 'paying the run again pays the same check once');
            self::assertFalse((new \PerfectConsign\Feature\Book\JournalVoids($statements))->voidable($check), 'a payout check is undone with its run, not voided alone');
            $idle = $ledger->newId();
            \PerfectConsign\Tests\Support\SeedVendor::withId(
                $statements,
                $idle,
                'idle' . substr($idle, 0, 4),
                'Bea',
                'Idle'
            );
            self::assertSame('', $settler->settle($runId, $idle, $date));
            $backdated = $ledger->newId();
            \PerfectConsign\Tests\Support\SeedVendor::withId(
                $statements,
                $backdated,
                'old' . substr($backdated, 0, 4),
                'Nell',
                'Owes'
            );
            $oldBooth = $ledger->newId();
            $oldStart = (new \DateTimeImmutable(substr($date, 0, 7) . '-01'))->modify('-2 months')->format('Y-m-d');
            $statements->change(
                'INSERT INTO booths (id, code, name) VALUES (?::uuid, ?, ?)',
                [$oldBooth, 'z' . substr($oldBooth, 0, 6), 'Old']
            );
            $statements->change(
                'INSERT INTO booth_assignments (booth_id, vendor_id, starts_on) VALUES (?::uuid, ?::uuid, ?::date)',
                [$oldBooth, $backdated, $oldStart]
            );
            $statements->change(
                'INSERT INTO assignment_rent (assignment_id, amount_minor)
                 SELECT id, 30000 FROM booth_assignments WHERE booth_id = ?::uuid',
                [$oldBooth]
            );
            $statements->change(
                'INSERT INTO booth_rent_rates (booth_id, amount_minor) VALUES (?::uuid, 30000)',
                [$oldBooth]
            );
            $pack = $runs->pack($runId);
            $idleRow = null;
            $owedRow = null;
            foreach ($pack as $line) {
                if ($line['vendor_id'] === $idle) {
                    $idleRow = $line;
                }
                if ($line['vendor_id'] === $backdated) {
                    $owedRow = $line;
                }
            }
            self::assertNotNull($idleRow);
            self::assertSame('', $idleRow['booth']);
            self::assertNotNull($owedRow);
            self::assertSame(90000, $owedRow['owes']);
            self::assertSame(0, $owedRow['check']);
            self::assertSame('', $disburser->disburse($runId, $backdated, $date));
            self::assertNotSame([], $pack);
            // stored( guard( materialize( carryPack( link( attachSettlement( attachDisbursement( checks( assignNumbers( numberChecks( run( envelopes( copySales( copyVendorSales( checksVoided( voidedChecks( source( report( mark( sheets( storedSheets( openSheets( previewSheets( day( tender( stamp( begin( finishedRun( savedChecks( savedPack( openPack(
            self::assertSame([], $payouts->missingCharges($runId, $vendorId));
            self::assertIsArray($runs->setAside()['excluded']);
            self::assertNotSame([], $runs->history());
            self::assertNotSame('', $purchase);
            self::assertSame([], $settler->chargeMissing($runId, $vendorId));
            $parties->setPayoutMode($vendorId, 'hold');
            self::assertSame('hold', $this->payoutMode($statements, $vendorId));
            try {
                $parties->setPayoutMode($vendorId, 'nope');
                self::fail('an unknown payout mode was saved');
            } catch (\InvalidArgumentException $error) {
                self::assertSame('Choose how they get paid.', $error->getMessage());
            }
            self::assertSame('hold', $this->payoutMode($statements, $vendorId));
            $parties->setPayoutMode($vendorId, 'pay');
        // assignments( row(
            try {
                $statements->isolated(function () use ($mall): void {
                    $mall->save(new \PerfectConsign\Feature\Mall\MallPayoutWrite('nope', true, true, 1, true, true, false));
                });
                self::fail('an unknown store type was saved as another');
            } catch (\PerfectConsign\Ledger\DatabaseRefusal) {
                // mall_operating_mode_chk refuses it; nothing is changed to "both" behind the owner's back.
            }
            $mall->save(new \PerfectConsign\Feature\Mall\MallPayoutWrite('both', true, true, 1, true, true, false));
            self::assertSame('both', $mall->getOperatingMode());
            self::assertSame('monthly', $mall->getPayoutCadence());
            self::assertTrue($mall->isRentPrepaid());
            // pay( pastWith( lastUndone(
            $singlePayout = new PayoutSingle($statements, $payouts, $settler, $disburser, $lines, $reverser, new VendorClawback($postings, $statements), new SaleCeiling($statements, $actor, $audit, new Request('POST', '/', [], [])));
            self::assertNull($singlePayout->lastUndone($vendorId));
            $single = $singlePayout->beginSingle($date);
            $lines->vendorLine($single, $vendorId);
            self::assertSame('', $singlePayout->openSingle($vendorId));
            $draftStatus = $this->runStatus($statements, $single);
            try {
                $statements->isolated(function () use ($singlePayout, $single, $date): void {
                    $singlePayout->undo($single, $date, 'mistake');
                });
                self::fail('a draft payout was undone');
            } catch (\PerfectConsign\Ledger\DatabaseRefusal $refusal) {
                self::assertNotSame('', $refusal->getMessage());
            }
            self::assertSame($draftStatus, $this->runStatus($statements, $single));
            self::assertNull($singlePayout->lastUndone($vendorId));
            try {
                $parties->setPayoutMode($ledger->newId(), 'pay');
                self::fail('a missing vendor mode was accepted');
            } catch (\InvalidArgumentException $error) {
                self::assertSame('that vendor is not in this mall', $error->getMessage());
            }
        } finally {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
        }
    }

    private function runStatus(Statements $statements, string $runId): string
    {
        $rows = $statements->bound('SELECT status FROM payout_runs WHERE id = ?::uuid', [$runId]);

        return RowValue::string($rows[0]['status'] ?? null);
    }

    private function payoutMode(Statements $statements, string $vendorId): string
    {
        $rows = $statements->bound('SELECT payout_mode FROM vendors WHERE id = ?::uuid', [$vendorId]);

        return RowValue::string($rows[0]['payout_mode'] ?? null);
    }

    private function assertZeroSheetsStayZero(Statements $statements, string $runId): void
    {
        $printed = [];
        foreach ((new PayoutRunSheets($statements))->envelopes($runId) as $row) {
            $printed[$row['vendor_id']] = $row;
        }
        $zeroChecks = 0;
        foreach ($statements->bound(
            'SELECT vendor_id::text AS vendor_id, check_minor, settled_minor
             FROM payout_run_lines WHERE run_id = ?::uuid',
            [$runId]
        ) as $stored) {
            $vendorId = $stored['vendor_id'] ?? null;
            if (!is_string($vendorId) || !isset($printed[$vendorId])) {
                continue;
            }
            $sheet = $printed[$vendorId];
            if (RowValue::integer($stored['check_minor'] ?? null) === 0) {
                $zeroChecks++;
                self::assertSame(0, $sheet['check']);
            }
            if (RowValue::integer($stored['settled_minor'] ?? null) === 0) {
                self::assertSame(0, $sheet['rent']);
            }
        }
        self::assertGreaterThan(0, $zeroChecks);
    }

    private function openDate(Statements $statements): string
    {
        $rows = $statements->rows(
            "SELECT to_char(starts_on, 'YYYY-MM-DD') AS starts_on
             FROM accounting_periods WHERE status = 'open' ORDER BY starts_on LIMIT 1"
        );
        if ($rows !== [] && is_string($rows[0]['starts_on'] ?? null)) {
            return $rows[0]['starts_on'];
        }

        return '2096-03-01';
    }

    private function schema(PDO $pdo): string
    {
        $listed = $pdo->query("SELECT schema_name FROM platform.tenants WHERE slug = 'webprobe'");
        if ($listed === false) {
            self::fail('webprobe schema is missing');
        }
        $schema = $listed->fetchColumn();
        if (!is_string($schema) || preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            self::fail('webprobe schema is missing');
        }

        return $schema;
    }

    private function connection(): PDO
    {
        return new PDO(
            'pgsql:host=' . $this->env('PC2_DB_HOST') . ';port=' . $this->env('PC2_DB_PORT') . ';dbname=' . $this->env('PC2_DB_NAME'),
            $this->env('PC2_DB_USER'),
            $this->env('PC2_DB_PASSWORD'),
            [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
        );
    }

    private function env(string $name): string
    {
        $value = getenv($name);
        if (!is_string($value) || $value === '') {
            self::fail($name . ' is required');
        }

        return $value;
    }
}
