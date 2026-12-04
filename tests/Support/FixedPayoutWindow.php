<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use DateTimeImmutable;
use PDO;
use PerfectConsign\Feature\Payout\PayoutWindow;
use PerfectConsign\Shared\Database\Statements;

/**
 * The payout window for unit tests that run without a database. It answers
 * what payout_window() answers for a store whose rent day is the 1st (every
 * test store's default): last calendar month's sales pay this month's rent.
 * sql/prove_rent_periods.sql proves the database's answer itself, for every
 * rent day; this double never stands in for that proof.
 */
final class FixedPayoutWindow extends PayoutWindow
{
    public function __construct()
    {
        parent::__construct(new Statements(new class extends PDO {
            public function __construct()
            {
            }
        }));
    }

    public function window(string $today): array
    {
        $rent = (new DateTimeImmutable($today))->modify('first day of this month');
        $to = $rent->modify('-1 day');

        return [
            'from' => $to->modify('first day of this month')->format('Y-m-d'),
            'to' => $to->format('Y-m-d'),
            'rent' => $rent->format('Y-m-d'),
        ];
    }
}
