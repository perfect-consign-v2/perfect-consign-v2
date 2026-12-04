<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Company\CompanyStore;
use PerfectConsign\Feature\Mall\MallDay;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Feature\Payout\PayoutStore;
use PerfectConsign\Feature\Pos\SaleCheckout;
use PerfectConsign\Feature\Pos\TenderSplit;
use PerfectConsign\Feature\Register\RegisterStore;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Http\Request;
use PHPUnit\Framework\TestCase;
use ReflectionClass;
use ReflectionProperty;
use PerfectConsign\Tests\Support\StoreToday;

final class TenderSplitTest extends TestCase
{
    public function testASaleNeedsATender(): void
    {
        try {
            $this->split()->read(new Request('POST', '/pos/pay', [], []), '');
            self::fail('a sale without a tender was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a sale debits each tender once', $error->getMessage());
        }
    }

    public function testALongCheckNumberIsRefused(): void
    {
        try {
            $this->split()->read(new Request('POST', '/pos/pay', [], [
                'tender_checks' => '1.00',
                'check_number' => str_repeat('9', 41),
            ]), '');
            self::fail('a long check number was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a check sale needs a check number', $error->getMessage());
        }
    }

    public function testAReturnNeedsAKnownTender(): void
    {
        try {
            $this->split()->refund(new Request('POST', '/pos/return', [], [
                'return_tender' => 'points',
            ]));
            self::fail('an unknown return tender was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a return credits one tender', $error->getMessage());
        }
    }

    public function testAReturnNamesItsTenderAndCheck(): void
    {
        self::assertSame(
            ['role' => 'checks', 'ref' => null, 'check' => '1042'],
            $this->split()->refund(new Request('POST', '/pos/return', [], [
                'return_tender' => 'checks',
                'return_check_number' => '1042',
            ])),
        );
        try {
            $this->split()->refund(new Request('POST', '/pos/return', [], ['return_tender' => 'checks']));
            self::fail('a check return without a number was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a check sale needs a check number', $error->getMessage());
        }
    }

    public function testAVendorDrawNeedsTheTicketBuyer(): void
    {
        try {
            $this->split()->read(new Request('POST', '/pos/pay', [], [
                'tender_vendor_draw' => '1.00',
            ]), 'vendor');
            self::fail('a vendor draw without a vendor was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('Choose a vendor.', $error->getMessage());
        }
    }

    public function testCashIsRecordedAndAZeroTenderIsSkipped(): void
    {
        $paid = $this->split()->read(new Request('POST', '/pos/pay', [], [
            'tender_cash' => '0',
            'tender_card' => '0.00',
            'tender_checks' => '1.00',
            'check_number' => str_repeat('4', 40),
        ]), '');

        self::assertSame(0, $paid['cash']);
        self::assertSame(100, $paid['sum']);
        self::assertSame(str_repeat('4', 40), $paid['check']);
    }

    public function testABlankCheckNumberIsRefused(): void
    {
        try {
            $this->split()->read(new Request('POST', '/pos/pay', [], [
                'tender_checks' => '1.00',
                'check_number' => '',
            ]), '');
            self::fail('a blank check number was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a check sale needs a check number', $error->getMessage());
        }
    }

    public function testAVendorDrawCanTakeTheWholeOpenPayable(): void
    {
        $payouts = (new ReflectionClass(PayoutStore::class))->newInstanceWithoutConstructor();
        $pdo = $this->createStub(\PDO::class);
        $statement = $this->createStub(\PDOStatement::class);
        $statement->method('fetchColumn')->willReturn(100);
        $pdo->method('prepare')->willReturn($statement);
        (new ReflectionProperty(PayoutStore::class, 'pdo'))->setValue($payouts, $pdo);
        $paid = $this->split($payouts)->read(new Request('POST', '/pos/pay', [], [
            'tender_vendor_draw' => '1.00',
        ]), '00000000-0000-7000-8000-000000000001');

        self::assertSame(100, $paid['sum']);
        self::assertSame(0, $paid['cash']);
    }

    public function testAVendorDrawCannotExceedTheOpenPayable(): void
    {
        $payouts = (new ReflectionClass(PayoutStore::class))->newInstanceWithoutConstructor();
        $pdo = $this->createStub(\PDO::class);
        $statement = $this->createStub(\PDOStatement::class);
        $statement->method('fetchColumn')->willReturn(50);
        $pdo->method('prepare')->willReturn($statement);
        (new ReflectionProperty(PayoutStore::class, 'pdo'))->setValue($payouts, $pdo);
        $split = $this->split($payouts);
        $vendor = '00000000-0000-7000-8000-000000000001';
        try {
            $split->read(new Request('POST', '/pos/pay', [], [
                'tender_vendor_draw' => '1.00',
            ]), $vendor);
            self::fail('a vendor draw over the payable was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a vendor draw is limited to the open payable', $error->getMessage());
        }
    }

    public function testCheckoutDrawsOnTheTicketBuyerWhateverThePostNames(): void
    {
        $payouts = (new ReflectionClass(PayoutStore::class))->newInstanceWithoutConstructor();
        $pdo = $this->createStub(\PDO::class);
        $statement = $this->createStub(\PDOStatement::class);
        $statement->method('fetchColumn')->willReturn(500);
        $pdo->method('prepare')->willReturn($statement);
        (new ReflectionProperty(PayoutStore::class, 'pdo'))->setValue($payouts, $pdo);
        $checkout = (new ReflectionClass(SaleCheckout::class))->newInstanceWithoutConstructor();
        (new ReflectionProperty(SaleCheckout::class, 'tenders'))->setValue($checkout, $this->split($payouts));
        $buyer = '00000000-0000-7000-8000-0000000000b1';
        $request = new Request('POST', '/pos/pay', [], [
            'tender_vendor_draw' => '1.00',
            'vendor_id' => '00000000-0000-7000-8000-0000000000f0',
        ]);
        $cart = ['ticket_id' => '00000000-0000-7000-8000-0000000000c1', 'due' => 100, 'buyer_id' => $buyer];
        $entered = (fn (): array => $this->entered($request, true, $cart, 0))->call($checkout);

        self::assertSame(100, $entered['sum']);
        $lines = $entered['lines'];
        self::assertIsArray($lines);
        self::assertIsArray($lines[0]);
        self::assertSame($buyer, $lines[0]['subledger_ref']);
    }

    private function split(?PayoutStore $payouts = null): TenderSplit
    {
        $split = (new ReflectionClass(TenderSplit::class))->newInstanceWithoutConstructor();
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturn('00000000-0000-7000-8000-0000000000ac');
        (new ReflectionProperty(TenderSplit::class, 'ledger'))->setValue($split, $ledger);
        (new ReflectionProperty(TenderSplit::class, 'registers'))->setValue(
            $split,
            (new ReflectionClass(RegisterStore::class))->newInstanceWithoutConstructor(),
        );
        (new ReflectionProperty(TenderSplit::class, 'payouts'))->setValue(
            $split,
            $payouts ?? (new ReflectionClass(PayoutStore::class))->newInstanceWithoutConstructor(),
        );
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([[
            'operating_mode' => 'booth_mall',
            'time_zone' => 'UTC',
            'today' => StoreToday::in('UTC'),
            'booth_width_ft' => 10,
            'booth_depth_ft' => 10,
            'floor_width_ft' => 40,
            'floor_depth_ft' => 40,
            'commission_bps' => 5000,
            'floor_days' => 30,
            'cash_round_minor' => 0,
            'tax_bps' => 0,
            'use_color' => false,
            'use_category' => false,
            'use_size' => false,
            'use_condition' => false,
            'use_department' => false,
            'use_brand' => false,
            'label_stock' => '',
            'booth_rentals_enabled' => true,
            'rent_cycle_day' => 1,
            'consignment_enabled' => true,
            'store_stock_enabled' => false,
            'receipt_footer' => '',
        ]]);
        (new ReflectionProperty(TenderSplit::class, 'mall'))->setValue(
            $split,
            new MallSettings(
                $statements,
                (new ReflectionClass(CompanyStore::class))->newInstanceWithoutConstructor(),
                new MallDay($statements),
            ),
        );

        return $split;
    }
}
