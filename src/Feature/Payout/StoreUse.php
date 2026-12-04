<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class StoreUse
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly Statements $statements,
        private readonly JournalAudit $audit,
    ) {
    }

    /**
     * The database writes the store use: post_store_use finds the piece by
     * its tag, refuses a bad form, posts the agreed price and writes the row.
     * The same form posts once.
     */
    public function record(string $vendorId, string $itemCode, int $amount, string $postingDate, string $description, string $memo, #[\SensitiveParameter] string $token): string
    {
        return $this->postings->post(
            $postingDate,
            'post_store_use(?::uuid, ?, ?, ?, ?, ?::date, ?)',
            [$vendorId, $itemCode, $amount, $description, $memo, $postingDate, $token],
            beforeCommit: function (string $journalId): void {
                $fresh = $this->statements->bound(
                    'SELECT (posting_xid = pg_current_xact_id())::text AS fresh FROM journals WHERE id = ?::uuid',
                    [$journalId]
                );
                if (RowValue::string($fresh[0]['fresh'] ?? null) === 'true') {
                    $this->audit->record('store_use.record', 'journal', $journalId);
                }
            },
        );
    }

    /**
     * @return list<array{id: string, name: string}>
     */
    public function vendors(): array
    {
        $rows = $this->statements->rows(
            'SELECT id::text AS id, name FROM vendors WHERE active = true ORDER BY name, code'
        );
        $vendors = [];
        foreach ($rows as $row) {
            $vendors[] = [
                'id' => RowValue::string($row['id'] ?? null),
                'name' => RowValue::string($row['name'] ?? null),
            ];
        }

        return $vendors;
    }
}
