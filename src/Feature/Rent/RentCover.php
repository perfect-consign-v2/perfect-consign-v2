<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

/**
 * The words for the days a rent charge covers. The database's
 * rent_partial_cover() decides the days; this only writes them out.
 */
final class RentCover
{
    /**
     * "10-15-2026 through 10-31-2026", or '' when the charge covers its whole period.
     */
    public static function between(?string $from, ?string $to): string
    {
        if ($from === null || $from === '' || $to === null || $to === '') {
            return '';
        }

        return self::day($from) . ' through ' . self::day($to);
    }

    private static function day(string $date): string
    {
        return substr($date, 5, 2) . '-' . substr($date, 8, 2) . '-' . substr($date, 0, 4);
    }
}
