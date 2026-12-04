<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Pos\SaleJournal;
use PerfectConsign\Ledger\LedgerStore;
use PHPUnit\Framework\TestCase;

final class SaleJournalTest extends TestCase
{
    public function testAReturnGivesBackCommissionTaxPromoAndPayable(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturnCallback(static fn (string $role): string => 'acct-' . $role);
        $credit = ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 800, 'subledger_type' => null, 'subledger_ref' => null];
        $lines = SaleJournal::giveBack($ledger, [
            'price' => 1000,
            'commission' => 100,
            'tax' => 80,
            'discount' => 50,
            'store_discount' => 25,
        ], 'v1', $credit, 850);

        self::assertSame('acct-commission_revenue', $lines[0]['account_id']);
        self::assertSame(100, $lines[0]['debit']);
        self::assertSame('acct-sales_tax_payable', $lines[1]['account_id']);
        self::assertSame(80, $lines[1]['debit']);
        self::assertSame('acct-promotion_expense', $lines[2]['account_id']);
        self::assertSame(25, $lines[2]['credit']);
        self::assertSame('acct-vendor_payable', $lines[3]['account_id']);
        self::assertSame(850, $lines[3]['debit']);
        self::assertSame($credit, $lines[4]);
    }

    public function testAReturnWithNoOpenPayableClawsBackReceivable(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturnCallback(static fn (string $role): string => 'acct-' . $role);
        $credit = ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 800, 'subledger_type' => null, 'subledger_ref' => null];
        $lines = SaleJournal::giveBack($ledger, [
            'price' => 1000,
            'commission' => 100,
            'tax' => 80,
            'discount' => 50,
            'store_discount' => 25,
        ], 'v1', $credit, 0);

        self::assertSame('acct-vendor_receivable', $lines[3]['account_id']);
        self::assertSame(850, $lines[3]['debit']);
        self::assertSame($credit, $lines[4]);
    }

    public function testAReturnWithNothingToGiveBackPostsOnlyTheCredit(): void
    {
        $ledger = $this->ledger();
        $credit = ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 100, 'subledger_type' => null, 'subledger_ref' => null];

        self::assertSame([$credit], SaleJournal::giveBack($ledger, [
            'price' => 100,
            'commission' => 0,
            'tax' => 0,
            'discount' => 100,
            'store_discount' => 0,
        ], 'v1', $credit));
    }

    public function testAStoreReturnWithNoNetSaleSkipsSalesButStillRestocks(): void
    {
        $ledger = $this->ledger();
        $credit = ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 200, 'subledger_type' => null, 'subledger_ref' => null];
        $lines = SaleJournal::giveBack($ledger, [
            'price' => 1000,
            'commission' => 0,
            'tax' => 0,
            'discount' => 1000,
            'store_discount' => 0,
            'placement' => 'store',
            'cost' => 200,
        ], 'v1', $credit, 0);
        $accounts = array_map(static fn (array $line): string => $line['account_id'], $lines);

        self::assertNotContains('acct-store_sales', $accounts);
        self::assertContains('acct-inventory', $accounts);
        self::assertContains('acct-cost_of_goods', $accounts);
    }

    public function testAStoreReturnDoesNotTouchVendorBalances(): void
    {
        $ledger = $this->ledger();
        $credit = ['account_id' => 'acct-cash', 'debit' => 0, 'credit' => 1000, 'subledger_type' => null, 'subledger_ref' => null];
        $lines = SaleJournal::giveBack($ledger, [
            'price' => 1000,
            'commission' => 0,
            'tax' => 0,
            'discount' => 0,
            'store_discount' => 0,
            'placement' => 'store',
            'cost' => 200,
        ], 'v1', $credit, 1000);
        $accounts = array_map(static fn (array $line): string => $line['account_id'], $lines);

        self::assertContains('acct-store_sales', $accounts);
        self::assertContains('acct-inventory', $accounts);
        self::assertNotContains('acct-vendor_payable', $accounts);
        self::assertNotContains('acct-vendor_receivable', $accounts);
    }

    private function ledger(): LedgerStore
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturnCallback(static fn (string $role): string => 'acct-' . $role);

        return $ledger;
    }
}
