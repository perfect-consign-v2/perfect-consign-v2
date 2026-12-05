<?php

declare(strict_types=1);

/**
 * Each PC1 vendor's balance at a moment, from PC1's own vendor ledger.
 */
final class CutoverBalances
{
    /**
     * @return array<string, int> PC1 consignor id => cents the store owes them
     */
    public static function atCut(CutoverSnapshot $copy, DateTimeImmutable $cutEnd): array
    {
        $balances = [];
        foreach ($copy->rows('consignor_ledger_entries') as $entry) {
            $at = CutoverRow::moment($entry, 'occurred_at') ?? throw new RuntimeException('a PC1 ledger entry has no time');
            if ($at >= $cutEnd) {
                continue;
            }
            $consignor = CutoverRow::text($entry, 'consignor_id', 'a PC1 ledger entry');
            $balances[$consignor] = ($balances[$consignor] ?? 0) + CutoverRow::integer($entry, 'amount_cents', 'a PC1 ledger entry');
        }
        ksort($balances);

        return $balances;
    }
}
