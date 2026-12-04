<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;

/**
 * The nightly step for booth reservations: once a reserved stay's first rent
 * period arrives, the database charges that rent and pays it from the money
 * paid ahead. It runs before late fees, so a reservation is never late.
 */
final class RentPaidAhead
{
    public function __construct(
        private readonly Statements $statements,
        private readonly PostingFunctions $postings,
    ) {
    }

    public function apply(string $today): int
    {
        if (preg_match('/^\d{4}-\d{2}-\d{2}$/', $today) !== 1) {
            return 0;
        }
        if ($this->statements->bound('SELECT 1 FROM rent_paid_ahead_due(?::date) LIMIT 1', [$today]) === []) {
            return 0;
        }

        return $this->postings->postBatch('recognize_rent_paid_in_advance(?::date)', [$today]);
    }
}
