<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use PerfectConsign\Bootstrap\Actor;

/**
 * The parts of an item screen that turn on who is signed in: the "Why are
 * there fewer?" question, the count history, the note for a piece whose vendor
 * has left, and whether this person may set the item's money terms (ItemTerms).
 */
final class ItemCountDesk
{
    public function __construct(
        private readonly ItemCount $counts,
        private readonly Actor $actor,
        private readonly DepartedPiece $departed,
        private readonly ItemTerms $terms,
    ) {
    }

    /** Whether this person may set the item's store take and tax exempt mark. */
    public function termsEditable(): bool
    {
        return $this->terms->editable();
    }

    /**
     * The store take and tax exempt fields a save uses (ItemTerms::kept).
     *
     * @param array<string, mixed>|null $current the stored item, or null for a new one
     * @return array{store_take: string, tax_exempt: string}
     */
    public function keptTerms(string $storeTake, string $taxExempt, ?array $current): array
    {
        return $this->terms->kept($storeTake, $taxExempt, $current);
    }

    /**
     * @param array<string, mixed>|null $stored
     */
    public function asks(?array $stored, string $postedCount, string $reasonId): bool
    {
        return CountQuestion::needed($stored, $postedCount, $reasonId);
    }

    public function recount(string $reasonId): ItemRecount
    {
        return new ItemRecount($this->counts, $reasonId, CountWho::of($this->actor));
    }

    /**
     * @param array<string, mixed>|null $stored
     * @return array{countWas: string, countReasons: list<array{id: string, code: string, label: string}>, countHistory: list<string>, departed: array{vendor_id: string, vendor_name: string, held_on: string}|null}
     */
    public function view(string $itemId, ?array $stored, bool $asking): array
    {
        return [
            'countWas' => $asking ? CountQuestion::was($stored) : '',
            'countReasons' => $asking ? $this->counts->reasons(CountWho::of($this->actor)) : [],
            'countHistory' => $itemId === '' ? [] : $this->counts->history($itemId),
            'departed' => $itemId === '' ? null : $this->departed->of($itemId),
        ];
    }
}
