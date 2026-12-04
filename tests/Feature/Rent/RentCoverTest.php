<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use PerfectConsign\Feature\Rent\RentCover;
use PHPUnit\Framework\TestCase;

/**
 * RentCover only writes out the days rent_partial_cover() chose. Which days a
 * charge covers is proved in the database by sql/prove_rent_periods.sql.
 */
final class RentCoverTest extends TestCase
{
    public function testAFullPeriodHasNoWords(): void
    {
        self::assertSame('', RentCover::between(null, null));
        self::assertSame('', RentCover::between('', ''));
        self::assertSame('', RentCover::between('2026-10-15', null));
        self::assertSame('', RentCover::between(null, '2026-10-31'));
    }

    public function testAMoveInReadsMonthDayYear(): void
    {
        self::assertSame('10-15-2026 through 10-31-2026', RentCover::between('2026-10-15', '2026-10-31'));
        self::assertSame('03-20-2026 through 04-14-2026', RentCover::between('2026-03-20', '2026-04-14'));
    }
}
