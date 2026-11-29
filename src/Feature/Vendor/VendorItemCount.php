<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Vendor;

use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Feature\Inventory\CountQuestion;
use PerfectConsign\Feature\Inventory\CountWho;
use PerfectConsign\Feature\Inventory\ItemCount;
use PerfectConsign\Feature\Inventory\ItemRecount;

/**
 * The count parts of a vendor's item form: the "Why are there fewer?"
 * question, the reasons this vendor may choose, and the item's count history.
 */
final class VendorItemCount
{
    public function __construct(
        private readonly ItemCount $counts,
        private readonly Actor $actor,
    ) {
    }

    /**
     * @param array<string, mixed>|null $stored
     */
    public function asks(?array $stored, string $postedCount, string $reasonId): bool
    {
        return CountQuestion::needed($stored, $postedCount, $reasonId);
    }

    /**
     * @param array<string, mixed>|null $stored
     */
    public function was(?array $stored): string
    {
        return CountQuestion::was($stored);
    }

    public function recount(string $reasonId): ItemRecount
    {
        return new ItemRecount($this->counts, $reasonId, CountWho::of($this->actor));
    }

    /**
     * @return list<array{id: string, code: string, label: string}>
     */
    public function reasons(): array
    {
        return $this->counts->reasons(CountWho::of($this->actor));
    }

    /**
     * @return list<string>
     */
    public function history(string $itemId): array
    {
        return $this->counts->history($itemId);
    }
}
