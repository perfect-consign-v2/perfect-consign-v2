<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Opening;

use PDO;
use RuntimeException;

final class OpeningStore
{
    public function __construct(private readonly PDO $pdo)
    {
    }

    /** Opening amounts go only into an empty book; the database decides (opening_allowed). */
    public function openingAllowed(): bool
    {
        $value = $this->pdo->query('SELECT opening_allowed()::text');
        if ($value === false) {
            throw new RuntimeException('opening allowance query failed');
        }

        return $value->fetchColumn() === 'true';
    }
}
