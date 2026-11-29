<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

/**
 * Which verb a floor request needs. A floor page is read with GET, except the forms that set money terms.
 * A write names its verb (floor.edit, item.buy, or terms.edit), and Permission says who holds it.
 */
final class FloorVerb
{
    public static function allows(string $role, string $rest, string $method): bool
    {
        if ($method === 'GET') {
            return !FloorPaths::termsForm($rest) || Permission::allows($role, 'terms.edit');
        }
        if ($method !== 'POST') {
            return false;
        }

        return Permission::allows($role, self::write($rest));
    }

    private static function write(string $rest): string
    {
        if (RolePaths::inventoryBuy($rest)) {
            return 'item.buy';
        }
        if (FloorPaths::floorWrite($rest)) {
            return 'floor.edit';
        }

        return 'terms.edit';
    }
}
