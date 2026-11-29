<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

/**
 * Verb list for the five seeded roles. RoleGate asks this list for the verb a path stands for,
 * so a role rule is written once.
 */
final class Permission
{
    /**
     * floor.edit: items (not their store take or tax exempt mark), the expire-desk return and donate,
     * photos, stickers, tag import, customers, the wait list, and consignor letters.
     * terms.edit: what a seller or a booth is paid or charged: sellers and their sign-in, booths,
     * deals, and an item's store take and tax exempt mark.
     * item.buy: the expire-desk buy.
     *
     * @var list<string>
     */
    public const VERBS = [
        'sale.post',
        'sale.void',
        'sale.discount',
        'sale.tax_free',
        'payout.disburse',
        'rent.waive',
        'register.close',
        'settings.edit',
        'report.read',
        'floor.edit',
        'terms.edit',
        'item.buy',
    ];

    public static function allows(string $role, string $verb): bool
    {
        if (!ActorRole::isKnown($role) || !in_array($verb, self::VERBS, true)) {
            return false;
        }
        if ($role === ActorRole::OWNER) {
            return true;
        }
        if ($role === ActorRole::CASHIER) {
            return in_array($verb, ['sale.post', 'sale.void', 'sale.discount', 'sale.tax_free', 'register.close'], true);
        }
        if ($role === ActorRole::MANAGER) {
            return in_array(
                $verb,
                ['sale.post', 'sale.void', 'sale.discount', 'sale.tax_free', 'register.close', 'report.read', 'floor.edit'],
                true
            );
        }
        if ($role === ActorRole::BOOKS) {
            return $verb === 'report.read';
        }

        return false;
    }
}
