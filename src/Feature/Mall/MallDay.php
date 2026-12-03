<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class MallDay
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /** The store's business date, from the database's one answer (stall_business_date). */
    public function today(): string
    {
        $rows = $this->statements->rows('SELECT stall_business_date()::text AS today');
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            throw new \RuntimeException('the store settings row is missing');
        }

        return RowValue::string($row['today'] ?? null);
    }

    public function timeZone(): string
    {
        $rows = $this->statements->rows('SELECT time_zone FROM mall');
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            throw new \RuntimeException('the store settings row is missing');
        }

        return RowValue::string($row['time_zone'] ?? null);
    }
}
