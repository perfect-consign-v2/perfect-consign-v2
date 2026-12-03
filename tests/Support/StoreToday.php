<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use DateTimeImmutable;
use DateTimeZone;

/**
 * What a test double answers when the code asks the database for the store's
 * business date (stall_business_date): today on the given store clock.
 */
final class StoreToday
{
    /** The part of the query MallDay sends that a scripted double can match on. */
    public const string QUERY = 'stall_business_date()';

    public static function in(string $zone): string
    {
        return (new DateTimeImmutable('now', new DateTimeZone($zone)))->format('Y-m-d');
    }

    /**
     * @return list<array{today: string}>
     */
    public static function rows(string $zone): array
    {
        return [['today' => self::in($zone)]];
    }
}
