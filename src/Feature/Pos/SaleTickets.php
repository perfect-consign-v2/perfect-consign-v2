<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * What the till hands post_sale(): the tenders as roles, amounts and the
 * stored value or vendor they name. The database checks and posts them.
 */
final class SaleTickets
{
    public function __construct(private readonly Statements $statements)
    {
    }

    public function posted(string $postingKey): ?string
    {
        $rows = $this->statements->bound(
            'SELECT id FROM journals WHERE posting_key = ?',
            [$postingKey]
        );
        if ($rows === []) {
            return null;
        }

        return RowValue::string($rows[0]['id'] ?? null);
    }

    /** Whether this transaction posted the sale, so a replay is not audited twice. */
    public function fresh(string $journalId): bool
    {
        return $this->statements->bound(
            'SELECT 1 FROM journals WHERE id = ?::uuid AND posting_xid = pg_current_xact_id()',
            [$journalId]
        ) !== [];
    }

    /**
     * Each debit as the role it pays with. A draw on the vendor payable is the
     * buyer's vendor draw; a layaway deposit is left for the database to add.
     *
     * @param list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}> $lines
     */
    public function tendered(array $lines): string
    {
        $roles = [];
        foreach ($this->statements->rows('SELECT account_id::text AS account_id, role FROM chart_roles') as $row) {
            $roles[RowValue::string($row['account_id'] ?? null)] = RowValue::string($row['role'] ?? null);
        }
        $tendered = [];
        foreach ($lines as $line) {
            $role = $roles[$line['account_id']] ?? '';
            if ($line['debit'] < 1 || $role === 'layaway_deposit') {
                continue;
            }
            if ($role === '') {
                throw new DatabaseRefusal('a sale debits each tender once');
            }
            $tendered[] = [
                'role' => $role === 'vendor_payable' ? 'vendor_draw' : $role,
                'amount' => $line['debit'],
                'ref' => $line['subledger_ref'],
            ];
        }

        return json_encode($tendered, JSON_THROW_ON_ERROR);
    }
}
