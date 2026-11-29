<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Rent is charged to a stay. This finds the stay that holds a booth on a day and that stay's charge.
 */
final class RentStays
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * The stay that holds this booth on this day.
     *
     * @return array{id: string, starts: string}
     */
    public function on(string $boothId, string $date): array
    {
        $rows = $this->statements->bound(
            "SELECT assignment.id::text AS id,
                    to_char(assignment.starts_on, 'YYYY-MM-DD') AS starts_on
             FROM booth_assignments AS assignment
             WHERE assignment.booth_id = ?::uuid
               AND assignment.starts_on <= ?::date
               AND (assignment.ends_on IS NULL OR assignment.ends_on >= ?::date)",
            [$boothId, $date, $date]
        );
        if ($rows === []) {
            throw new DatabaseRefusal('a rent charge requires an assignment that covers the charge date');
        }

        return [
            'id' => RowValue::string($rows[0]['id'] ?? null),
            'starts' => RowValue::string($rows[0]['starts_on'] ?? null),
        ];
    }

    /**
     * The charge for this stay's period holding the date: the full period, or the move-in proration.
     *
     * @param array{id: string, starts: string} $stay
     */
    public function amount(array $stay, string $date, int $cycleDay): int
    {
        $cycle = new RentCycle($cycleDay);
        $periodStart = $cycle->start($date);
        $rateAsOf = $stay['starts'] > $periodStart ? $stay['starts'] : $periodStart;
        $rate = $this->rate($stay['id'], $rateAsOf);
        if ($rate === null) {
            throw new DatabaseRefusal('a rent charge requires the booth rate from the assignment');
        }

        return $cycle->amount($rate, $stay['starts'], $date);
    }

    private function rate(string $stayId, string $date): ?int
    {
        $rows = $this->statements->bound(
            "SELECT rate.amount_minor
             FROM assignment_rent_rates AS rate
             WHERE rate.assignment_id = ?::uuid
               AND rate.starts_on <= ?::date
             ORDER BY rate.starts_on DESC
             LIMIT 1",
            [$stayId, $date]
        );
        $amount = $rows[0]['amount_minor'] ?? null;
        if ($amount === null || $amount === '') {
            return null;
        }

        return RowValue::integer($amount);
    }
}
