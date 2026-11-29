<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

final class RolePaths
{
    private const string UUID = '[0-9a-fA-F-]{36}';

    public static function inventoryBuy(string $rest): bool
    {
        return preg_match('#^/inventory/[0-9a-fA-F-]{36}/buy$#', $rest) === 1;
    }

    /**
     * Floor writes a manager may post (verb floor.edit). Every other floor POST is terms.edit.
     */
    public static function floorWrite(string $rest): bool
    {
        if (in_array($rest, ['/inventory', '/inventory/labels', '/inventory/import', '/customers', '/wait-list', '/letters'], true)) {
            return true;
        }

        return preg_match(
            '#^/(?:inventory/' . self::UUID . '(?:/(?:delete|dispose|photo))?'
            . '|customers/' . self::UUID
            . '|wait-list/' . self::UUID . '(?:/delete)?'
            . '|(?:vendors|consignors)/' . self::UUID . '/customer-role)$#',
            $rest,
        ) === 1;
    }

    /**
     * Pages whose only job is a terms.edit write: the seller and booth forms and the staff deal forms.
     */
    public static function termsForm(string $rest): bool
    {
        if (in_array($rest, ['/vendors/new', '/consignors/new', '/booths/new', '/offers/new'], true)) {
            return true;
        }

        return preg_match(
            '#^/(?:(?:vendors|consignors|booths)/' . self::UUID . '/edit|offers/' . self::UUID . ')$#',
            $rest,
        ) === 1;
    }

    public static function underFloor(string $rest): bool
    {
        return self::underPrefix($rest, [
            '/parties/',
            '/vendors/',
            '/consignors/',
            '/inventory/',
            '/booths/',
            '/customers/',
            '/wait-list/',
            '/offers/',
            '/letters/',
        ]);
    }

    /**
     * @return list<string>
     */
    public static function reports(): array
    {
        return [
            '/reports',
            '/reports/sales-tax',
            '/reports/sales',
            '/reports/rent',
            '/reports/payouts',
            '/reports/stored-value',
            '/reports/expiring',
            '/reports/donated',
            '/reports/sell-through',
            '/reports/sales-tax.csv',
            '/reports/sales.csv',
            '/reports/rent.csv',
            '/reports/payouts.csv',
            '/reports/stored-value.csv',
            '/reports/expiring.csv',
            '/reports/donated.csv',
            '/reports/sell-through.csv',
            '/reports/build',
        ];
    }

    /**
     * @param list<string> $prefixes
     */
    public static function underPrefix(string $rest, array $prefixes): bool
    {
        foreach ($prefixes as $prefix) {
            if (str_starts_with($rest, $prefix)) {
                return true;
            }
        }

        return false;
    }

    public static function cashierCatalog(string $rest, string $method): bool
    {
        return self::nameCatalog($rest, $method) || self::sellerLookup($rest, $method);
    }

    public static function vendorReads(string $rest, string $method): bool
    {
        if ($method === 'GET' && preg_match('#^/inventory/[0-9a-fA-F-]{36}/photo$#', $rest) === 1) {
            return true;
        }

        return self::nameCatalog($rest, $method);
    }

    public static function nameCatalog(string $rest, string $method): bool
    {
        $catalogs = ['brands', 'colors', 'categories', 'sizes', 'conditions', 'departments'];
        if ($method === 'GET') {
            return in_array($rest, self::catalogPaths($catalogs, '.json'), true);
        }

        return $method === 'POST' && in_array($rest, self::catalogPaths($catalogs, ''), true);
    }

    public static function sellerLookup(string $rest, string $method): bool
    {
        return $method === 'GET' && in_array($rest, [
            '/inventory/vendors.json',
            '/inventory/consignors.json',
        ], true);
    }

    /**
     * @param list<string> $catalogs
     * @return list<string>
     */
    private static function catalogPaths(array $catalogs, string $suffix): array
    {
        $paths = [];
        foreach ($catalogs as $catalog) {
            $paths[] = '/inventory/' . $catalog . $suffix;
        }

        return $paths;
    }
}
