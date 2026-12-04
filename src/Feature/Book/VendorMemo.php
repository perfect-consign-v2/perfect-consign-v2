<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Book;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class VendorMemo
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly Statements $statements,
        private readonly JournalAudit $audit,
    ) {
    }

    public function openPayable(string $vendorId): int
    {
        $vendor = $this->statements->bound(
            'SELECT id::text AS id FROM vendors WHERE id = ?::uuid',
            [$vendorId]
        );
        if ($vendor === []) {
            throw new DatabaseRefusal('a vendor memo needs a vendor');
        }
        $rows = $this->statements->bound('SELECT vendor_open_payable(?::uuid) AS owed', [$vendorId]);

        return RowValue::integer($rows[0]['owed'] ?? null);
    }

    /**
     * The database writes the memo: post_vendor_memo checks it, builds the
     * lines from the direction and amount, and writes the memo row. A second
     * press of the same form returns the first journal.
     */
    public function record(string $vendorId, string $direction, int $amount, string $postingDate, string $reason, #[\SensitiveParameter] string $token): string
    {
        return $this->postings->post(
            $postingDate,
            'post_vendor_memo(?::uuid, ?, ?, ?, ?::date, ?)',
            [$vendorId, $direction, $amount, $reason, $postingDate, $token],
            beforeCommit: function (string $journalId): void {
                $fresh = $this->statements->bound(
                    'SELECT (posting_xid = pg_current_xact_id())::text AS fresh FROM journals WHERE id = ?::uuid',
                    [$journalId]
                );
                if (RowValue::string($fresh[0]['fresh'] ?? null) === 'true') {
                    $this->audit->record('vendor_memo.record', 'journal', $journalId);
                }
            },
        );
    }

    /**
     * Active vendors, and vendors who have left with money still open, so the
     * owner can correct a balance after a vendor leaves.
     *
     * @return list<array{id: string, name: string}>
     */
    public function vendors(): array
    {
        $rows = $this->statements->rows(
            "SELECT id::text AS id, name, active
             FROM vendors
             WHERE active
                OR EXISTS (SELECT 1 FROM vendor_open_reasons(vendors.id) AS open WHERE open.reason NOT IN ('booth', 'items', 'tickets'))
             ORDER BY active DESC, name, code"
        );
        $vendors = [];
        foreach ($rows as $row) {
            $left = !in_array($row['active'] ?? true, [true, 1, '1', 't', 'true'], true);
            $vendors[] = [
                'id' => RowValue::string($row['id'] ?? null),
                'name' => RowValue::string($row['name'] ?? null) . ($left ? ' (has left the store)' : ''),
            ];
        }

        return $vendors;
    }
}
