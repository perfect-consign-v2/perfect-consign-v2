<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Whether this store's mail goes only to its owner for now (a store moving
 * from PC1), and the mail the database stopped because of it: who it was for
 * and what it was about, never its words. The database decides and keeps
 * both (platform.mail_refusal, platform.mail_held).
 */
final class HeldMail
{
    public function __construct(private readonly Statements $statements)
    {
    }

    public function ownerOnly(): bool
    {
        $rows = $this->statements->bound('SELECT platform.mail_owner_only_now()::text AS owner_only', []);

        return RowValue::string($rows[0]['owner_only'] ?? null) === 'true';
    }

    /**
     * @return list<array{address: string, subject: string, held_at: string}>
     */
    public function held(): array
    {
        $kept = [];
        foreach ($this->statements->bound('SELECT address, subject, held_at::text AS held_at FROM platform.held_mail()', []) as $row) {
            $kept[] = [
                'address' => RowValue::string($row['address'] ?? null),
                'subject' => RowValue::string($row['subject'] ?? null),
                'held_at' => RowValue::string($row['held_at'] ?? null),
            ];
        }

        return $kept;
    }
}
