<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class PayoutRunChecks
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * @return list<array{vendor_id: string, check_minor: int, mode: string}>
     */
    public function checks(string $runId): array
    {
        $rows = $this->statements->bound(
            "SELECT vendor_id, check_minor, mode FROM payout_run_lines
             WHERE run_id = ?::uuid AND mode = 'pay' AND check_minor > 0
             ORDER BY vendor_id",
            [$runId]
        );
        $checks = [];
        foreach ($rows as $row) {
            $checks[] = [
                'vendor_id' => RowValue::string($row['vendor_id'] ?? null),
                'check_minor' => RowValue::integer($row['check_minor'] ?? null),
                'mode' => RowValue::string($row['mode'] ?? null),
            ];
        }

        return $checks;
    }

    /**
     * The database numbers the run's printed checks: number_run_checks gives
     * each paid check the next number in vendor order and keeps it with the
     * check's journal. Only a paid check run is numbered.
     */
    public function assignNumbers(string $runId, int $start): int
    {
        $rows = $this->statements->bound('SELECT number_run_checks(?::uuid, ?) AS written', [$runId, $start]);

        return RowValue::integer($rows[0]['written'] ?? null);
    }
}
