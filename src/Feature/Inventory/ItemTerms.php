<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\Permission;
use PerfectConsign\Feature\Mall\MallGuard;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * An item's store take override and tax exempt mark are money terms (verb terms.edit).
 * A role without that verb saves an item with the terms already stored, and posting either field is refused.
 */
final class ItemTerms
{
    public function __construct(
        private readonly Actor $actor,
        private readonly StoreTake $take,
    ) {
    }

    public function editable(): bool
    {
        return Permission::allows($this->actor->role(), 'terms.edit');
    }

    /**
     * The store take and tax exempt fields this save uses.
     *
     * @param array<string, mixed>|null $current the stored item, or null for a new one
     * @return array{store_take: string, tax_exempt: string}
     */
    public function kept(string $storeTake, string $taxExempt, ?array $current): array
    {
        if ($this->editable()) {
            return ['store_take' => $storeTake, 'tax_exempt' => $taxExempt];
        }
        if ($storeTake !== '' || $taxExempt !== '') {
            throw new \InvalidArgumentException('Only an owner sets the store take or the tax exempt mark.');
        }
        $stored = $current === null ? null : ($current['commission_bps'] ?? null);

        return [
            'store_take' => $stored === null ? '' : $this->take->format(RowValue::integer($stored)),
            'tax_exempt' => $current !== null && MallGuard::flag($current['tax_exempt'] ?? null) ? '1' : '',
        ];
    }
}
