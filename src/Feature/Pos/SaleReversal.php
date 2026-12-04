<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Payout\VendorClawback;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class SaleReversal
{
    public function __construct(
        private readonly LedgerStore $ledger,
        private readonly Statements $statements,
        private readonly SaleCeiling $ceiling,
        private readonly VendorClawback $clawback,
        private readonly PostingFunctions $postings,
    ) {
    }

    public function voidSale(
        string $sessionId,
        string $date,
        string $journalId,
        string $overrideUser = '',
        #[\SensitiveParameter] string $overridePassword = '',
    ): string {
        $journal = $this->sale($journalId);
        if ($this->ledger->reversed($journalId) || self::flag($journal['is_reversal'] ?? null)) {
            throw new DatabaseRefusal('a second void is refused');
        }

        $posted = '';
        $this->statements->transaction(function () use (
            $sessionId,
            $date,
            $journalId,
            $overrideUser,
            $overridePassword,
            &$posted,
        ): void {
            $this->ceiling->second('sale.void', $journalId, $overrideUser, $overridePassword);
            $this->clawback->beforeVoid($journalId, $date);
            $posted = $this->postings->post($date, 'void_journal(?::uuid, ?::date, ?::uuid)', [$journalId, $date, $sessionId]);
        });

        return $posted;
    }

    /**
     * The database takes the item back: return_item gives back the tax,
     * commission, store deal and the vendor's share, and pays the buyer what
     * they paid for it in the tender chosen. Paying back in a tender the sale
     * was not paid with needs a second person.
     */
    public function returnItem(
        string $sessionId,
        string $date,
        string $saleId,
        string $itemId,
        string $refundRole,
        ?string $refundRef,
        ?string $check,
        string $overrideUser = '',
        #[\SensitiveParameter] string $overridePassword = '',
    ): string {
        return $this->postings->post(
            $date,
            'return_item(?::uuid, ?::uuid, ?, ?, ?, ?::date, ?::uuid)',
            [$saleId, $itemId, $refundRole, $refundRef, $check, $date, $sessionId],
            beforeCommit: function (string $journalId) use ($saleId, $refundRole, $overrideUser, $overridePassword): void {
                $fresh = $this->statements->bound(
                    'SELECT 1 FROM journals WHERE id = ?::uuid AND posting_xid = pg_current_xact_id()',
                    [$journalId]
                );
                if ($fresh === []) {
                    return;
                }
                $this->requireReturnTender($saleId, $refundRole, $overrideUser, $overridePassword);
                $this->ceiling->note('sale.return', 'journal', $journalId);
            },
        );
    }

    private function requireReturnTender(
        string $saleId,
        string $refundRole,
        string $overrideUser,
        #[\SensitiveParameter] string $overridePassword,
    ): void {
        $rows = $this->statements->bound(
            "SELECT role.role
             FROM journal_lines AS line
             JOIN chart_roles AS role ON role.account_id = line.account_id
             WHERE line.journal_id = ?::uuid
               AND line.debit_minor > 0
               AND role.role IN ('cash', 'card', 'checks', 'gift_certificate', 'gift_card', 'store_credit')
             ORDER BY line.line_no
             LIMIT 1",
            [$saleId]
        );
        $original = RowValue::string($rows[0]['role'] ?? null);
        if ($original === '' || $original === $refundRole) {
            return;
        }
        $this->ceiling->second('sale.return_tender', $saleId, $overrideUser, $overridePassword);
    }

    /**
     * @return array<string, mixed>
     */
    private function sale(string $journalId): array
    {
        $journal = $this->ledger->journal($journalId);
        if ($journal === null || RowValue::string($journal['source_type'] ?? null) !== 'sale') {
            throw new DatabaseRefusal(DatabaseRefusal::TICKET_NOT_A_SALE);
        }

        return $journal;
    }

    private static function flag(mixed $value): bool
    {
        return $value === true || $value === 1 || $value === '1' || $value === 't' || $value === 'true';
    }
}
