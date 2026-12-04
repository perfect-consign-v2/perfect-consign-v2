<?php

declare(strict_types=1);

namespace PerfectConsign\Ledger;

use PDO;

final class JournalCash
{
    public function __construct(private readonly PDO $pdo)
    {
    }

    public function tendered(string $journalId): string
    {
        $rows = $this->pdo->prepare(
            'SELECT tendered_minor FROM journal_cash_tendered WHERE journal_id = ?::uuid'
        );
        $rows->execute([$journalId]);
        $minor = $rows->fetchColumn();
        if (!is_int($minor) && !is_string($minor)) {
            return '';
        }
        $cents = (int) $minor;

        return intdiv($cents, 100) . '.' . str_pad((string) ($cents % 100), 2, '0', STR_PAD_LEFT);
    }
}
