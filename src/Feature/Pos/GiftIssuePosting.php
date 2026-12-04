<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Ledger\PostingFunctions;

/**
 * Sells a gift certificate, gift card or store credit through the database's
 * issue_stored_value(): it checks the kind, tender and check number, uses a
 * typed number once or makes one that cannot be guessed, posts on the open
 * shift, and posts the same form once.
 */
final class GiftIssuePosting
{
    public function __construct(private readonly PostingFunctions $postings)
    {
    }

    public function issue(
        string $session,
        string $date,
        string $number,
        int $amount,
        string $tender,
        ?string $check,
        string $kind = 'gift_certificate',
        string $formToken = '',
    ): string {
        return $this->postings->post(
            $date,
            'issue_stored_value(?, ?, ?, ?, ?, ?::date, ?::uuid, ?)',
            [$kind, $number, $amount, $tender, $check, $date, $session, $formToken],
        );
    }
}
