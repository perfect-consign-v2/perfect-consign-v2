<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

/**
 * Which floor paths a manager may write, which pages only set money terms, and
 * which paths stay the owner's even on the floor (RolePaths names those).
 */
final class FloorPaths
{
    private const string UUID = '[0-9a-fA-F-]{36}';

    /**
     * Buying a piece, keeping one left behind, writing off what a vendor owes,
     * and unclaimed money are the owner's alone.
     */
    public static function ownerOnly(string $rest, string $method): bool
    {
        if ($method === 'POST' && (RolePaths::inventoryBuy($rest) || RolePaths::keepLeftBehind($rest))) {
            return true;
        }

        return RolePaths::writeOff($rest);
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
            '#^/(?:inventory/' . self::UUID . '(?:/(?:delete|dispose|photo|hold))?'
            . '|customers/' . self::UUID
            . '|wait-list/' . self::UUID . '(?:/delete)?'
            . '|(?:vendors|consignors)/' . self::UUID . '/(?:customer-role|close-out/(?:count|all|picked-up)))$#',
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
}
