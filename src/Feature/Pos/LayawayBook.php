<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostedLines;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class LayawayBook
{
    /** @var array<string, string> */
    private const TENDER_NAMES = ['cash' => 'Cash', 'card' => 'Card', 'checks' => 'Check'];

    public function __construct(
        private readonly Statements $statements,
        private readonly LedgerStore $ledger,
        private readonly PostingFunctions $postings,
    ) {
    }

    public function balance(string $ticketId): int
    {
        if ($ticketId === '') {
            return 0;
        }
        $rows = $this->statements->bound('SELECT layaway_balance(?::uuid) AS balance', [$ticketId]);

        return RowValue::integer($rows[0]['balance'] ?? null);
    }

    /**
     * @return list<array{posted_on: string, tender: string, amount: int, kind: string}>
     */
    public function payments(string $ticketId): array
    {
        if ($ticketId === '') {
            return [];
        }
        $rows = $this->statements->bound(
            "SELECT to_char(journal.posting_date, 'YYYY-MM-DD') AS posted_on,
                    journal.source_type,
                    role.role AS tender,
                    CASE
                        WHEN journal.source_type = 'layaway_refund' THEN tender.credit_minor
                        ELSE tender.debit_minor
                    END AS amount
             FROM journals AS journal
             JOIN journal_lines AS tender ON tender.journal_id = journal.id
             JOIN chart_roles AS role ON role.account_id = tender.account_id
             WHERE role.role IN ('cash', 'card', 'checks')
               AND (
                    (journal.source_type = 'layaway_deposit' AND journal.source_reference = ? AND tender.debit_minor > 0)
                    OR (
                        journal.source_type = 'layaway_refund'
                        AND tender.credit_minor > 0
                        AND journal.source_reference IN (
                            SELECT deposit.id::text
                            FROM journals AS deposit
                            WHERE deposit.source_type = 'layaway_deposit'
                              AND deposit.source_reference = ?
                        )
                    )
               )
             ORDER BY journal.posted_at, journal.id",
            [$ticketId, $ticketId]
        );
        $payments = [];
        foreach ($rows as $row) {
            $role = RowValue::string($row['tender'] ?? null);
            $payments[] = [
                'posted_on' => RowValue::string($row['posted_on'] ?? null),
                'tender' => self::TENDER_NAMES[$role] ?? $role,
                'amount' => RowValue::integer($row['amount'] ?? null),
                'kind' => RowValue::string($row['source_type'] ?? null) === 'layaway_refund' ? 'Refund' : 'Deposit',
            ];
        }

        return $payments;
    }

    /**
     * The database takes the deposit: layaway_hold checks the ticket is the
     * shift's open one, takes only cash, card or a check below what is owed,
     * posts one deposit per tender on the shift and parks the ticket.
     *
     * @param array{lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>, sum: int, check: ?string, cash: int} $tender
     */
    public function hold(string $session, string $date, string $ticketId, array $tender): void
    {
        if ($ticketId === '') {
            throw new DatabaseRefusal('there is no open ticket');
        }
        $this->postings->postBatch(
            [$date],
            'layaway_hold(?::uuid, ?::jsonb, ?, ?::date, ?::uuid)',
            [$ticketId, $this->paid($tender), $tender['check'], $date, $session],
        );
    }

    /**
     * The database pays every open deposit back the way it came on this
     * shift and drops the parked ticket.
     */
    public function cancel(string $session, string $date, string $ticketId): void
    {
        if ($ticketId === '') {
            throw new DatabaseRefusal('that ticket is not parked');
        }
        $this->postings->perform($date, 'layaway_cancel(?::uuid, ?::date, ?::uuid)', [$ticketId, $date, $session]);
    }

    /**
     * @param array{lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>, sum: int, check: ?string, cash: int} $tender
     * @return array{lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>, sum: int, check: ?string, cash: int}
     */
    public function include(string $ticketId, int $deposits, array $tender): array
    {
        if ($deposits < 1) {
            return $tender;
        }
        $tender['lines'][] = PostedLines::entry(
            $this->ledger->roleAccount('layaway_deposit'),
            $deposits,
            0,
            'ticket',
            $ticketId
        );
        $tender['sum'] += $deposits;

        return $tender;
    }

    /**
     * The tender as the database reads it: each register role and its amount.
     *
     * @param array{lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>, sum: int, check: ?string, cash: int} $tender
     */
    private function paid(array $tender): string
    {
        $paid = [];
        foreach ($tender['lines'] as $line) {
            if ($line['debit'] < 1) {
                continue;
            }
            $role = $this->role($line['account_id']);
            $paid[$role] = ($paid[$role] ?? 0) + $line['debit'];
        }

        return json_encode($paid, JSON_THROW_ON_ERROR | JSON_FORCE_OBJECT);
    }

    private function role(string $accountId): string
    {
        $rows = $this->statements->bound(
            'SELECT role FROM chart_roles WHERE account_id = ?::uuid',
            [$accountId]
        );

        $role = $rows[0]['role'] ?? null;
        if (!is_string($role)) {
            throw new DatabaseRefusal('a layaway takes cash, card, or a check');
        }

        return $role;
    }
}
