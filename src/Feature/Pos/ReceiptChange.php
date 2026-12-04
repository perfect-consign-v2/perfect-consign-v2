<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Ledger\Money;

final class ReceiptChange
{
    public function due(string $tendered, int $cash): ?int
    {
        if ($tendered === '' || $cash < 1 || !$this->amount($tendered)) {
            return null;
        }
        $handed = Money::parseMinor($tendered);
        if ($handed < $cash) {
            return null;
        }

        return $handed - $cash;
    }

    private function amount(string $value): bool
    {
        if ($value === '0' || $value === '0.0' || $value === '0.00') {
            return false;
        }

        return preg_match('/^(\d+)(?:\.(\d{1,2}))?$/', $value) === 1;
    }
}
