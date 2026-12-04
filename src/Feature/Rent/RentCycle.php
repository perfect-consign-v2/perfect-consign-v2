<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use InvalidArgumentException;

/**
 * The plain sentence the Settings page shows for the store's rent day. Day 1 is
 * a calendar month; any other day runs from that day through the day before it
 * next month. The periods themselves are worked out only in the database
 * (rent_period_start, payout_window, rent_partial_cover).
 */
final class RentCycle
{
    public function __construct(private readonly int $day)
    {
        if ($day < 1 || $day > 28) {
            throw new InvalidArgumentException('the rent cycle day is a whole number from 1 to 28');
        }
    }

    public function sentence(bool $fromSales): string
    {
        $open = $this->ordinal($this->day);
        $period = $this->day === 1
            ? 'Rent starts on the ' . $open . '. A period is a calendar month.'
            : 'Rent starts on the ' . $open . '. A period runs the ' . $open . ' through the ' . $this->ordinal($this->day - 1) . '.';
        $collect = $fromSales
            ? 'The previous period\'s sales pay this period\'s rent. Anything sales do not cover is collected at the register.'
            : 'Pay vendors their sales. Collect rent at the register.';

        return $period . ' ' . $collect;
    }

    private function ordinal(int $day): string
    {
        $mod = $day % 100;
        if ($mod >= 11 && $mod <= 13) {
            return $day . 'th';
        }

        return $day . match ($day % 10) {
            1 => 'st',
            2 => 'nd',
            3 => 'rd',
            default => 'th',
        };
    }
}
