<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

use PerfectConsign\Ledger\DatabaseRefusal;

/**
 * A one-time key a money form carries, so pressing submit twice, or the
 * browser resending the post, lands on the same journal instead of posting
 * the money again. The page issues one; a re-shown form keeps the one it was
 * sent with.
 */
final class FormToken
{
    public static function fresh(): string
    {
        return bin2hex(random_bytes(16));
    }

    public static function kept(string $offered): string
    {
        return self::valid($offered) ? $offered : self::fresh();
    }

    public static function required(string $offered): string
    {
        if (!self::valid($offered)) {
            throw new DatabaseRefusal('This form expired. Reload the page and try again.');
        }

        return $offered;
    }

    private static function valid(string $offered): bool
    {
        return preg_match('/^[0-9a-f]{32}$/', $offered) === 1;
    }
}
