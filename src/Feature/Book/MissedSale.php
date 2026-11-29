<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Book;

use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Bootstrap\ActorRole;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * Sold but not rung up: the customer paid for a tagged piece and it was never
 * rung, so the store owes the vendor their share. It is the store's own
 * mistake only; the vendor carries theft and loss. The database finds the
 * piece and its vendor, works out the share and posts it, owner only; PHP
 * says which tag, the price and what happened.
 */
final class MissedSale
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly Statements $statements,
        private readonly JournalAudit $audit,
        private readonly Actor $actor,
    ) {
    }

    /**
     * @return array{piece: string, vendor: string, share: int}
     */
    public function quote(string $tagCode, int $price): array
    {
        $rows = $this->statements->bound(
            'SELECT vendor_name, description, share_minor FROM stall_missed_sale_quote(?, ?)',
            [$tagCode, $price]
        );
        $row = $rows[0] ?? [];

        return [
            'piece' => RowValue::string($row['description'] ?? null),
            'vendor' => RowValue::string($row['vendor_name'] ?? null),
            'share' => RowValue::integer($row['share_minor'] ?? null),
        ];
    }

    public function record(string $tagCode, int $price, string $postingDate, string $said, #[\SensitiveParameter] string $token): string
    {
        $account = $this->actor->account();
        $username = $this->actor->username();
        if ($this->actor->role() !== ActorRole::OWNER || $account === '' || $username === '') {
            throw new DatabaseRefusal('Only the owner can do that.');
        }

        return $this->postings->post(
            $postingDate,
            'stall_post_missed_sale(?, ?, ?::date, ?, ?, ?::uuid, ?)',
            [$tagCode, $price, $postingDate, $said, $token, $account, $username],
            beforeCommit: function (string $journalId): void {
                $fresh = $this->statements->bound(
                    'SELECT (posting_xid = pg_current_xact_id())::text AS fresh FROM journals WHERE id = ?::uuid',
                    [$journalId]
                );
                if (RowValue::string($fresh[0]['fresh'] ?? null) === 'true') {
                    $this->audit->record('missed_sale.record', 'journal', $journalId);
                }
            },
        );
    }
}
