<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Tax;

use PDO;

final class TaxStore
{
    public function __construct(private readonly PDO $pdo)
    {
    }

    public function openTax(): int
    {
        $value = $this->pdo->query('SELECT sales_tax_held()');
        if ($value === false) {
            return 0;
        }

        return (int) $value->fetchColumn();
    }
}
