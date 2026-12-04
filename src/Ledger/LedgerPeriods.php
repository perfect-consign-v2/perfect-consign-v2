<?php

declare(strict_types=1);

namespace PerfectConsign\Ledger;

use PDO;

final class LedgerPeriods
{
    public function __construct(private readonly PDO $pdo)
    {
    }

    public function defaultBookId(): string
    {
        $book = $this->pdo->query('SELECT id FROM ledger_books WHERE is_default');
        if ($book === false) {
            throw new DatabaseRefusal('the mall book is missing');
        }
        $id = $book->fetchColumn();
        if (!is_string($id)) {
            throw new DatabaseRefusal('the mall book is missing');
        }

        return $id;
    }
}
