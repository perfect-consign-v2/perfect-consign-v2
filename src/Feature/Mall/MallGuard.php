<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use DateTimeZone;

/**
 * Table mall checks the sizes, the store take, the tax rate and days on the floor.
 * It does not check that a time zone is a real IANA name, so this does.
 */
final class MallGuard
{
    public static function requireZone(string $timeZone): void
    {
        if (!in_array($timeZone, timezone_identifiers_list(DateTimeZone::ALL_WITH_BC), true)) {
            throw new \InvalidArgumentException('that time zone is not an IANA name');
        }
    }
}
