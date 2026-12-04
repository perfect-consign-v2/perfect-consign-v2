<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Book;

use PerfectConsign\Shared\Database\Statements;

/**
 * What Money record asks before it offers or posts a void. The database
 * decides (books_voidable); void_journal posts it.
 */
final class JournalVoids
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * Whether the Money record may void this entry. A sale is voided at its
     * receipt, where the clawback and the sign-off go with it.
     */
    public function voidable(string $journalId): bool
    {
        $rows = $this->statements->bound('SELECT books_voidable(?::uuid)::text AS voidable', [$journalId]);

        return ($rows[0]['voidable'] ?? null) === 'true';
    }

    /** Whether this entry was taken at a register, so its void needs an open shift. */
    public function onRegister(string $journalId): bool
    {
        return $this->statements->bound('SELECT 1 FROM register_session_posts WHERE journal_id = ?::uuid', [$journalId]) !== [];
    }
}
