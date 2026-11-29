<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

final class RoleGate
{
    public static function allows(string $role, string $rest, string $method): bool
    {
        if (!ActorRole::isKnown($role)) {
            return false;
        }
        if ($role === ActorRole::OWNER || self::ownEmailChange($rest)) {
            return true;
        }
        if ($role === ActorRole::CASHIER) {
            return self::cashier($rest, $method);
        }
        if ($role === ActorRole::MANAGER) {
            return self::manager($rest, $method);
        }
        if ($role === ActorRole::VENDOR) {
            return self::vendor($rest, $method);
        }
        if ($role === ActorRole::BOOKS) {
            return self::books($rest, $method);
        }

        return false;
    }

    /** Every sign-in confirms the move of its own sign-in email (EmailChangeController). */
    private static function ownEmailChange(string $rest): bool
    {
        return preg_match('#^/email-change/[A-Za-z0-9_-]{43}$#', $rest) === 1;
    }

    private static function manager(string $rest, string $method): bool
    {
        if (FloorPaths::ownerOnly($rest, $method)) {
            return false;
        }
        if (self::cashier($rest, $method)) {
            return true;
        }
        if (self::floor($rest)) {
            return FloorVerb::allows(ActorRole::MANAGER, $rest, $method);
        }
        if ($method !== 'GET') {
            return false;
        }

        return self::bookPage($rest) || self::reportPage($rest, ActorRole::MANAGER);
    }

    private static function floor(string $rest): bool
    {
        if (in_array($rest, ['/parties', '/vendors', '/consignors', '/map', '/customers', '/wait-list', '/offers', '/letters', '/booths', '/inventory'], true)) {
            return true;
        }

        return RolePaths::underFloor($rest);
    }

    private static function cashier(string $rest, string $method): bool
    {
        if (self::counter($rest) || self::rentPage($rest) || RolePaths::cashierCatalog($rest, $method)) {
            return true;
        }

        return self::drawer($rest, $method);
    }

    private static function counter(string $rest): bool
    {
        if (in_array($rest, ['/dashboard', '/sales', '/logout', '/logout/confirm', '/password', '/password/email', '/password/devices/remove'], true)) {
            return true;
        }

        return $rest === '/pos' || str_starts_with($rest, '/pos/');
    }

    private static function rentPage(string $rest): bool
    {
        if ($rest === '/rent' || $rest === '/rent/collect' || $rest === '/rent/payment') {
            return true;
        }

        return str_starts_with($rest, '/rent/receipt/');
    }

    private static function drawer(string $rest, string $method): bool
    {
        if (!str_starts_with($rest, '/registers')) {
            return false;
        }

        return !self::lockedRegister($rest, $method);
    }

    private static function lockedRegister(string $rest, string $method): bool
    {
        if ($rest === '/registers/new') {
            return true;
        }
        if (preg_match('#^/registers/[0-9a-fA-F-]{36}/(edit|delete)$#', $rest) === 1) {
            return true;
        }
        if ($method !== 'POST') {
            return false;
        }
        if ($rest === '/registers') {
            return true;
        }

        return preg_match('#^/registers/[0-9a-fA-F-]{36}$#', $rest) === 1;
    }

    private static function vendor(string $rest, string $method): bool
    {
        if (RolePaths::vendorReads($rest, $method)) {
            return true;
        }
        if (in_array($rest, ['/vendor', '/vendor/labels', '/vendor/sales', '/vendor/inventory', '/vendor/offers', '/logout', '/logout/confirm', '/password', '/password/email', '/password/devices/remove'], true)) {
            return true;
        }

        return preg_match(
            '#^/vendor/(?:offers/.*|inventory/(?:new|rows|[0-9a-fA-F-]{36}(?:/(?:edit|delete))?)|checks/[0-9a-fA-F-]{36})$#',
            $rest,
        ) === 1;
    }

    private static function books(string $rest, string $method): bool
    {
        if ($method === 'POST') {
            return in_array($rest, ['/logout', '/logout/confirm', '/password', '/password/email', '/password/devices/remove'], true);
        }
        if ($method !== 'GET') {
            return false;
        }

        return self::bookPage($rest) || self::reportPage($rest, 'books');
    }

    private static function bookPage(string $rest): bool
    {
        if (in_array($rest, ['/sales', '/month', '/rent', '/payouts', '/journals', '/password', '/dashboard', '/activity', '/activity.csv'], true)) {
            return true;
        }
        if (preg_match('#^/journals/[0-9a-fA-F-]{36}$#', $rest) === 1) {
            return true;
        }

        return RolePaths::underPrefix($rest, ['/rent/receipt/', '/payouts/', '/pos/receipt/']);
    }

    private static function reportPage(string $rest, string $role): bool
    {
        if (!Permission::allows($role, 'report.read')) {
            return false;
        }
        if (in_array($rest, RolePaths::reports(), true)) {
            return true;
        }

        return preg_match('#^/reports/saved/[0-9a-fA-F-]{36}$#', $rest) === 1;
    }
}
