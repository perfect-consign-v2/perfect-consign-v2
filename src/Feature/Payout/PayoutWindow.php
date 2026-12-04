<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;
use RuntimeException;

/**
 * The payout due on a day, from the database's payout_window(): the sales
 * period that has just closed (from, to) and the rent period it pays (rent).
 * The rent cycle day is read there too, so no screen works periods out itself.
 *
 * Open for a test double. Production code constructs this class; it does not extend it.
 */
class PayoutWindow
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * @return array{from: string, to: string, rent: string}
     */
    public function window(string $today): array
    {
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $today) !== 1) {
            throw new RuntimeException('the payout has no day');
        }
        $rows = $this->statements->bound(
            'SELECT sales_from::text AS sales_from, sales_to::text AS sales_to, rent_from::text AS rent_from
             FROM payout_window(?::date)',
            [$today]
        );
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            throw new RuntimeException('the payout window could not be read');
        }

        return [
            'from' => RowValue::string($row['sales_from'] ?? null),
            'to' => RowValue::string($row['sales_to'] ?? null),
            'rent' => RowValue::string($row['rent_from'] ?? null),
        ];
    }
}
