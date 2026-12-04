<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\JournalCash;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Scalar\RowValue;

final class SalePoster
{
    public function __construct(
        private readonly LedgerStore $ledger,
        private readonly SaleReceipt $receipts,
        private readonly ReceiptChange $change,
        private readonly SaleTickets $tickets,
        private readonly SaleReversal $reversals,
        private readonly JournalAudit $audit,
        private readonly PostingFunctions $postings,
        private readonly JournalCash $cash,
    ) {
    }

    /**
     * The database sells the ticket: post_sale prices it from ticket_quote,
     * adds the layaway deposits, rounds cash to the mall's step, checks every
     * tender and the cash handed over, writes the sale lines and closes the
     * ticket. The same ticket posts once.
     *
     * @param array{ticket_id: string, posting_key?: string} $cart
     * @param array{
     *     lines: list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>,
     *     sum: int,
     *     check: ?string,
     *     cash: int
     * } $tender
     */
    public function pay(string $sessionId, string $date, array $cart, array $tender, ?int $handed): string
    {
        $ticketId = $cart['ticket_id'];
        if ($ticketId === '') {
            throw new DatabaseRefusal('a ticket needs an item');
        }

        return $this->postings->post(
            $date,
            'post_sale(?::uuid, ?::jsonb, ?, ?, ?, ?::date, ?::uuid)',
            [
                $ticketId,
                $this->tickets->tendered($tender['lines']),
                $tender['check'],
                $handed,
                is_string($cart['posting_key'] ?? null) ? $cart['posting_key'] : '',
                $date,
                $sessionId,
            ],
            beforeCommit: function (string $journalId) use ($ticketId): void {
                if ($this->tickets->fresh($journalId)) {
                    $this->audit->record('sale.pay', 'ticket', $ticketId);
                }
            },
        );
    }

    public function tendered(string $journalId): string
    {
        return $this->cash->tendered($journalId);
    }

    public function replay(string $postingKey): ?string
    {
        if ($postingKey === '') {
            return null;
        }

        return $this->tickets->posted($postingKey);
    }

    public function number(string $journalId): int
    {
        $journal = $this->ledger->journal($journalId);
        if ($journal === null) {
            throw new DatabaseRefusal('that sale is not posted');
        }

        return RowValue::integer($journal['journal_no'] ?? null);
    }

    public function voidSale(
        string $sessionId,
        string $date,
        string $journalId,
        string $overrideUser = '',
        #[\SensitiveParameter] string $overridePassword = '',
    ): string {
        return $this->reversals->voidSale($sessionId, $date, $journalId, $overrideUser, $overridePassword);
    }

    /**
     * @param array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string} $credit
     */
    public function returnItem(
        string $sessionId,
        string $date,
        string $saleId,
        string $itemId,
        array $credit,
        ?string $check,
        string $overrideUser = '',
        #[\SensitiveParameter] string $overridePassword = '',
    ): string {
        return $this->reversals->returnItem(
            $sessionId,
            $date,
            $saleId,
            $itemId,
            $credit,
            $check,
            $overrideUser,
            $overridePassword,
        );
    }

    /**
     * @return array{
     *     journal_id: string,
     *     posting_key: string,
     *     sale_number: int,
     *     posted_on: string,
     *     description: string,
     *     voided: bool,
     *     lines: list<array{item_id: string, code: string, description: string, vendor: string, price: int, quantity: int, commission: int, tax: int, discount: int, store_discount: int, offer_name: string, returned: bool}>,
     *     tenders: list<array{name: string, amount: int}>,
     *     round: int,
     *     cash: int,
     *     discount: int,
     *     discount_reason: string,
     *     waiver: string
     * }
     */
    public function receipt(string $journalId): array
    {
        $journal = $this->sale($journalId);

        return $this->receipts->read($journalId, $journal);
    }

    public function refundAmount(string $journalId, string $itemId): int
    {
        return $this->change->owed($this->receipt($journalId), $itemId);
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
}
