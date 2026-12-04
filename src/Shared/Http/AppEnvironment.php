<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * The one reading of APP_ENV. The name is compared trimmed and lowercased, so
 * `Production` and ` prod ` are production everywhere.
 *
 * Every reading fails closed:
 * - The web refuses to start unless the name is one listed here (known()).
 * - The safety gates (error text, Host-derived origin, the tenant delete
 *   countersign) stay on unless the name is a listed local or test name
 *   (guarded()). A missing or misspelled name keeps them on.
 * - Real mail delivery and the built route manifest need a listed production
 *   name (productionLike()). A missing or misspelled name never mails a real
 *   customer from a test machine.
 */
final class AppEnvironment
{
    /** @var list<string> */
    public const PRODUCTION = ['production', 'prod'];

    /** @var list<string> */
    public const LOCAL = ['local', 'development', 'dev'];

    /** @var list<string> */
    public const TEST = ['test', 'testing', 'coverage'];

    public static function name(mixed $environment): string
    {
        return is_string($environment) ? strtolower(trim($environment)) : '';
    }

    public static function current(): string
    {
        return self::name(getenv('APP_ENV'));
    }

    public static function known(mixed $environment): bool
    {
        $name = self::name($environment);

        return in_array($name, [...self::PRODUCTION, ...self::LOCAL, ...self::TEST], true);
    }

    /**
     * The sentence the web shows when APP_ENV is missing or misspelled.
     */
    public static function refusal(): string
    {
        return 'APP_ENV in .env must be one of: '
            . implode(', ', [...self::PRODUCTION, ...self::LOCAL, ...self::TEST]) . '.';
    }

    public static function productionLike(mixed $environment): bool
    {
        return in_array(self::name($environment), self::PRODUCTION, true);
    }

    public static function local(mixed $environment): bool
    {
        return in_array(self::name($environment), self::LOCAL, true);
    }

    /**
     * True unless the name is a listed local or test name.
     */
    public static function guarded(mixed $environment): bool
    {
        $name = self::name($environment);

        return !in_array($name, [...self::LOCAL, ...self::TEST], true);
    }

    public static function currentProductionLike(): bool
    {
        return self::productionLike(getenv('APP_ENV'));
    }

    public static function currentLocal(): bool
    {
        return self::local(getenv('APP_ENV'));
    }

    public static function currentGuarded(): bool
    {
        return self::guarded(getenv('APP_ENV'));
    }
}
