<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Vendor;

use PerfectConsign\Feature\Vendor\VendorShare;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

final class VendorShareDealerTest extends TestCase
{
    private const VENDOR = '01900000-0000-7000-8000-0000000000b1';

    public function testBoothSalesComeFromTheSaleLinesAndRentIsPassedIn(): void
    {
        $asked = [];
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturnCallback(static function (string $sql, array $params) use (&$asked): array {
            $asked[] = $params;

            return [['sold' => '12500', 'owed' => 10000]];
        });

        $share = (new VendorShare($statements))->dealer(self::VENDOR, 4200);

        self::assertSame(['sold' => 12500, 'owed' => 10000, 'rent' => 4200, 'settled' => 0], $share);
        self::assertSame([[self::VENDOR, 'booth', 'sale']], $asked);
    }

    public function testADealerWithNoSalesOwesOnlyTheRent(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([]);

        self::assertSame(
            ['sold' => 0, 'owed' => 0, 'rent' => 0, 'settled' => 0],
            (new VendorShare($statements))->dealer(self::VENDOR, 0),
        );
        self::assertSame(
            ['sold' => 0, 'owed' => 0, 'rent' => 900, 'settled' => 0],
            (new VendorShare($statements))->dealer(self::VENDOR, 900),
        );
    }
}
