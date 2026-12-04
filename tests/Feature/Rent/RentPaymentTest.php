<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use PerfectConsign\Feature\Rent\RentPayment;
use PerfectConsign\Ledger\DatabaseRefusal;
use PHPUnit\Framework\TestCase;

/**
 * The form is read into what the person did. How much of the bills pays rent,
 * the change, and the open-rent ceiling are decided by post_rent_payment and
 * proved in prove_rent_payment.sql.
 */
final class RentPaymentTest extends TestCase
{
    private RentPayment $payment;

    protected function setUp(): void
    {
        $this->payment = new RentPayment();
    }

    public function testCashIsTheBillsHandedOver(): void
    {
        self::assertSame(
            ['cash' => null, 'card' => 0, 'checks' => 0, 'handed' => 5000, 'check' => ''],
            $this->payment->apply($this->tender('cash', cash: '12.00', tendered: '50.00'), ''),
        );
    }

    public function testCashUsesTheCashBoxWhenNothingWasHandedOver(): void
    {
        self::assertSame(
            ['cash' => null, 'card' => 0, 'checks' => 0, 'handed' => 1250, 'check' => ''],
            $this->payment->apply($this->tender('cash', cash: '12.50'), ''),
        );
    }

    public function testABlankOrZeroCashPaymentHandsOverNothing(): void
    {
        foreach (['', '0', '0.0', '0.00'] as $typed) {
            self::assertSame(
                ['cash' => null, 'card' => 0, 'checks' => 0, 'handed' => 0, 'check' => ''],
                $this->payment->apply($this->tender('cash', tendered: $typed), '48.00'),
                $typed,
            );
        }
    }

    public function testACardIsTheAmountKeyed(): void
    {
        self::assertSame(
            ['cash' => 0, 'card' => 1050, 'checks' => 0, 'handed' => null, 'check' => ''],
            $this->payment->apply($this->tender('card', cash: '5.00', card: '10.5'), ''),
        );
    }

    public function testACheckKeepsItsNumber(): void
    {
        self::assertSame(
            ['cash' => 0, 'card' => 0, 'checks' => 400, 'handed' => null, 'check' => '1001'],
            $this->payment->apply($this->tender('check', checks: '4.00', check: ' 1001 '), ''),
        );
    }

    public function testSplitBillsAreHandedOverForTheDatabaseToApply(): void
    {
        self::assertSame(
            ['cash' => null, 'card' => 1000, 'checks' => 500, 'handed' => 2000, 'check' => '44'],
            $this->payment->apply($this->tender('split', cash: '20.00', card: '10.00', checks: '5.00', check: '44'), ''),
        );
    }

    public function testASplitWithATenderedAmountPaysTheCashTyped(): void
    {
        self::assertSame(
            ['cash' => 100, 'card' => 200, 'checks' => 0, 'handed' => 500, 'check' => ''],
            $this->payment->apply($this->tender('split', cash: '1.00', card: '2.00', tendered: '5.00'), '99.00'),
        );
    }

    public function testASplitWithNoBillsHasNoCash(): void
    {
        self::assertSame(
            ['cash' => 0, 'card' => 4800, 'checks' => 0, 'handed' => null, 'check' => ''],
            $this->payment->apply($this->tender('split', card: '48.00', tendered: '50.00'), ''),
        );
    }

    public function testABlankWayStillUsesTheAmountField(): void
    {
        self::assertSame(
            ['cash' => 1000, 'card' => 0, 'checks' => 0, 'handed' => 2000, 'check' => ''],
            $this->payment->apply($this->tender('', cash: '10.00', tendered: '20.00'), '10.00'),
        );
        self::assertSame(
            ['cash' => 300, 'card' => 200, 'checks' => 0, 'handed' => 300, 'check' => ''],
            $this->payment->apply($this->tender('', cash: '3.00', card: '2.00'), '5.00'),
        );
        self::assertSame(
            ['cash' => 0, 'card' => 500, 'checks' => 0, 'handed' => null, 'check' => ''],
            $this->payment->apply($this->tender('', card: '5.00'), '5.00'),
        );
    }

    public function testABlankWayRefusesTendersThatDoNotAddUpToTheAmount(): void
    {
        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('a rent receipt needs a tender');
        $this->payment->apply($this->tender('', cash: '10.00', tendered: '20.00'), '5.00');
    }

    /**
     * @return array{cash: string, card: string, checks: string, tendered: string, check: string, way: string}
     */
    private function tender(
        string $way,
        string $cash = '',
        string $card = '',
        string $checks = '',
        string $tendered = '',
        string $check = '',
    ): array {
        return [
            'way' => $way,
            'cash' => $cash,
            'card' => $card,
            'checks' => $checks,
            'tendered' => $tendered,
            'check' => $check,
        ];
    }
}
