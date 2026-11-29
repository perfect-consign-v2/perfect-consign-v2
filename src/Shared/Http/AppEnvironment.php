<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * The one reading of APP_ENV. The name is compared trimmed and lowercased, so
 * `Production` and ` prod ` are production-like everywhere: error text, the
 * route manifest, Host-derived origin, asset caching, and the tenant delete
 * countersign all agree.
 */
final class AppEnvironment
{
    private const PRODUCTION = ['production', 'prod'];

    private const LOCAL = ['local', 'development', 'dev'];

    public static function name(mixed $environment): string
    {
        return is_string($environment) ? strtolower(trim($environment)) : '';
    }

    public static function current(): string
    {
        return self::name(getenv('APP_ENV'));
    }

    public static function productionLike(mixed $environment): bool
    {
        return in_array(self::name($environment), self::PRODUCTION, true);
    }

    public static function local(mixed $environment): bool
    {
        return in_array(self::name($environment), self::LOCAL, true);
    }

    public static function currentProductionLike(): bool
    {
        return self::productionLike(getenv('APP_ENV'));
    }

    public static function currentLocal(): bool
    {
        return self::local(getenv('APP_ENV'));
    }
}
