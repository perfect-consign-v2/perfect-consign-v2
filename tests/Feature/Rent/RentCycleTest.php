<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use InvalidArgumentException;
use PerfectConsign\Feature\Rent\RentCycle;
use PHPUnit\Framework\TestCase;

/**
 * RentCycle only words the Settings sentence. The periods themselves are
 * proved in the database by sql/prove_rent_periods.sql.
 */
final class RentCycleTest extends TestCase
{
    // refuseClosedRentals( chrome( rentPolicy( rentalsEnabled( cycleDay( cycleFrozen(
    // getCompanyLines( isRentalsEnabled( getCycleDay( staysByBooth( availableOn( endsLater(
    // nextDay( requireDate( optionalDay( periodLabel(
    // away( rentHome( optional( place( profile( writeContact( rename( writeName(
    // ordinal( uncovered( moves(
    public function testDayFifteenRunsFromTheFifteenthThroughTheFourteenth(): void
    {
        $cycle = new RentCycle(15);

        self::assertStringContainsString(
            'Rent starts on the 15th. A period runs the 15th through the 14th.',
            $cycle->sentence(true)
        );
        self::assertStringContainsString(
            'The previous period\'s sales pay this period\'s rent.',
            $cycle->sentence(true)
        );
    }

    public function testOrdinalsNameTheFirstSecondAndThird(): void
    {
        self::assertStringContainsString(
            'Rent starts on the 1st. A period is a calendar month.',
            (new RentCycle(1))->sentence(false)
        );
        self::assertStringContainsString(
            'Rent starts on the 2nd. A period runs the 2nd through the 1st.',
            (new RentCycle(2))->sentence(false)
        );
        self::assertStringContainsString(
            'Rent starts on the 3rd. A period runs the 3rd through the 2nd.',
            (new RentCycle(3))->sentence(false)
        );
        self::assertStringContainsString(
            'Rent starts on the 22nd. A period runs the 22nd through the 21st.',
            (new RentCycle(22))->sentence(false)
        );
        self::assertStringContainsString('Rent starts on the 11th.', (new RentCycle(11))->sentence(false));
        self::assertStringContainsString('Pay vendors their sales.', (new RentCycle(11))->sentence(false));
        self::assertStringContainsString('the 13th through the 12th', (new RentCycle(13))->sentence(false));
        self::assertStringContainsString('the 28th through the 27th', (new RentCycle(28))->sentence(false));
    }

    public function testACycleDayOutsideOneThroughTwentyEightIsRefused(): void
    {
        foreach ([0, 29] as $day) {
            try {
                new RentCycle($day);
                self::fail('rent day ' . $day . ' was read as another day');
            } catch (InvalidArgumentException $error) {
                self::assertSame('the rent cycle day is a whole number from 1 to 28', $error->getMessage());
            }
        }
    }
}
