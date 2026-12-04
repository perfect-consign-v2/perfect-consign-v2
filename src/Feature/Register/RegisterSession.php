<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Register;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class RegisterSession
{
    public function __construct(
        private readonly Statements $statements,
        private readonly PostingFunctions $postings,
        private readonly JournalAudit $audit,
    ) {
    }

    /**
     * @param array<int, int> $counts
     */
    public function open(string $registerId, string $cashier, array $counts, int $typedFloat): string
    {
        $total = DenominationCount::total($counts);
        if ($total === 0) {
            $counts = DenominationCount::forAmount($typedFloat);
            $total = $typedFloat;
        } elseif ($total !== $typedFloat) {
            throw new DatabaseRefusal('the bills and coins must add up to the opening float');
        }
        $cashierName = $this->cashier($cashier);
        $sessionId = '';
        $this->audit->within(function () use (&$sessionId, $registerId, $cashierName, $counts, $total): void {
            $rows = $this->statements->bound(
                'INSERT INTO register_sessions (register_id, cashier, opening_counts, opening_cash_minor)
                 VALUES (?::uuid, ?, ?::jsonb, ?)
                 RETURNING id',
                [$registerId, $cashierName, DenominationCount::json($counts), $total]
            );
            if ($rows === []) {
                throw new DatabaseRefusal('the register did not open');
            }
            $sessionId = RowValue::string($rows[0]['id'] ?? null);
            $this->audit->record('register.open', 'register', $sessionId);
        });

        return $sessionId;
    }

    /**
     * @param array<int, int> $counts
     */
    public function close(string $registerId, array $counts, int $typedCash, int $card, int $checks, bool $confirmed, string $postingDate): string
    {
        if (DenominationCount::total($counts) === 0) {
            $counts = DenominationCount::forAmount($typedCash);
        }

        return $this->postings->perform(
            $postingDate,
            'close_register(?::uuid, ?::jsonb, ?, ?, ?, ?::boolean, ?::date)',
            [$registerId, DenominationCount::json($counts), $typedCash, $card, $checks, $confirmed ? 'true' : 'false', $postingDate],
            function (string $sessionId): void {
                $this->audit->record('register.close', 'register', $sessionId);
            },
        );
    }

    /**
     * The database moves the cash: drop_cash checks the date against the
     * shift and today, posts drawer to safe, and drops the same form once.
     */
    public function drop(string $registerId, int $amount, string $postingDate, string $token): void
    {
        $this->postings->post(
            $postingDate,
            'drop_cash(?::uuid, ?, ?::date, ?)',
            [$registerId, $amount, $postingDate, $token],
            beforeCommit: function (string $journalId): void {
                $fresh = $this->statements->bound(
                    'SELECT post.session_id::text AS session_id
                     FROM journals AS journal
                     JOIN register_session_posts AS post ON post.journal_id = journal.id
                     WHERE journal.id = ?::uuid AND journal.posting_xid = pg_current_xact_id()',
                    [$journalId]
                );
                if ($fresh !== []) {
                    $this->audit->record('register.drop', 'register', RowValue::string($fresh[0]['session_id'] ?? null));
                }
            },
        );
    }

    private function cashier(string $cashier): string
    {
        if ($cashier === '' || $cashier !== trim($cashier) || strlen($cashier) > 80) {
            throw new \InvalidArgumentException('a cashier name is required');
        }

        return $cashier;
    }
}
