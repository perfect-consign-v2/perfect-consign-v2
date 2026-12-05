<?php

declare(strict_types=1);

/**
 * The owner's decisions for one store's move from PC1 (plan
 * claude/plan-2026-12-03-becca-cutover.md, section 1). Nothing here is a
 * guess: each value is a decision the owner made, with the day it was made.
 */
final class CutoverPlan
{
    /**
     * @param array<string, string> $leftOut PC1 consignor id => why it is not brought over
     * @param array<string, string> $creditOnly PC1 consignor id => why payouts skip them (store credit only)
     */
    public function __construct(
        public readonly string $pc1Slug,
        public readonly string $slug,
        public readonly string $city,
        public readonly string $state,
        public readonly string $cutDay,
        public readonly string $throughDay,
        public readonly string $storeConsignor,
        public readonly array $leftOut,
        public readonly array $creditOnly = [],
    ) {
        foreach ([$cutDay, $throughDay] as $day) {
            if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $day) !== 1) {
                throw new InvalidArgumentException('a plan day is a date');
            }
        }
        if (preg_match('/^[a-z][a-z0-9-]{0,62}$/', $slug) !== 1) {
            throw new InvalidArgumentException('that is not a store address');
        }
    }

    /**
     * Becca's Bargains, Sallisaw OK (decisions C1–C20, 2026-12-03 and 12-04).
     */
    public static function beccas(): self
    {
        return new self(
            pc1Slug: 'beccas-bargains',
            slug: 'beccas',
            city: 'Sallisaw',
            state: 'OK',
            // 12-04: the opening is each vendor's position at the close of Oct 31;
            // November, the Nov 5 checks included, is replayed through PC2.
            cutDay: '2026-10-31',
            throughDay: '2026-11-30',
            // PC1 vendor 0, "Store": the store's own stock.
            storeConsignor: 'a810f7fa-590b-4db7-9b2f-5eeb70a210b1',
            leftOut: [
                // 12-04: Emma Williams, PC1 #10, inactive; re-entered as #1000. No record points to her.
                '70fc3300-fb04-43f7-a06a-7893764b1ddd' => 'owner 2026-12-04: Emma #10 is left out; she was re-entered as #1000',
            ],
            creditOnly: [
                // 12-04: Larry Crowe #14 has never been paid a check; he spends his balance in the store.
                '0e697549-554f-46d2-9b1e-fe724325ccb1' => 'owner 2026-12-04: Larry Crowe is store credit only',
            ],
        );
    }

    /**
     * The first moment after the cut, in the store's time zone, as PC1 wrote
     * times (UTC). Anything before it is in the opening.
     */
    public function cutEnd(string $timeZone): DateTimeImmutable
    {
        return (new DateTimeImmutable($this->cutDay . ' 00:00:00', new DateTimeZone($timeZone)))->modify('+1 day');
    }

    public function throughEnd(string $timeZone): DateTimeImmutable
    {
        return (new DateTimeImmutable($this->throughDay . ' 00:00:00', new DateTimeZone($timeZone)))->modify('+1 day');
    }
}
