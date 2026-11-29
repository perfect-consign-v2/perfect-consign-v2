<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use PerfectConsign\Feature\Rent\RentSlip;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

final class RentSlipReplayTest extends TestCase
{
    public function testTheSameRentFormSentTwiceFindsItsReceipt(): void
    {
        $token = str_repeat('ab', 16);
        $statements = $this->createMock(Statements::class);
        $statements->expects(self::once())
            ->method('bound')
            ->with(self::stringContains("source_type = 'rent_payment'"), ['rent-payment:' . $token])
            ->willReturn([['id' => '01900000-0000-7000-8000-0000000000aa']]);

        self::assertSame('01900000-0000-7000-8000-0000000000aa', (new RentSlip($statements))->postedFor($token));
    }

    public function testAFreshRentFormHasNoReceiptYet(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([]);

        self::assertNull((new RentSlip($statements))->postedFor(str_repeat('cd', 16)));
    }

    public function testAForgedFormKeyIsRefusedBeforeAnyLookup(): void
    {
        $statements = $this->createMock(Statements::class);
        $statements->expects(self::never())->method('bound');
        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('This form expired. Reload the page and try again.');

        (new RentSlip($statements))->postedFor("x' OR 1=1 --");
    }
}
