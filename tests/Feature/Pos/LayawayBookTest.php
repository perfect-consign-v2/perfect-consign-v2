<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Pos\LayawayBook;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

/**
 * LayawayBook only reads and asks: which deposits are taken and how a cancel
 * pays them back is proved by sql/prove_layaway_functions.sql.
 */
final class LayawayBookTest extends TestCase
{
    public function testABlankTicketHasNoBalanceOrPayments(): void
    {
        $book = new LayawayBook($this->createStub(Statements::class), $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class));

        self::assertSame(0, $book->balance(''));
        self::assertSame([], $book->payments(''));
        self::assertSame(['lines' => [], 'sum' => 0, 'check' => null, 'cash' => 0], $book->include('t', 0, [
            'lines' => [],
            'sum' => 0,
            'check' => null,
            'cash' => 0,
        ]));
    }

    public function testTheBalanceIsTheDatabaseAnswer(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['balance' => 425]]);

        self::assertSame(425, (new LayawayBook($statements, $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class)))->balance('ticket-1'));
    }

    public function testPaymentsNameUnknownTendersAndMarkRefunds(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([
            ['posted_on' => '2026-10-01', 'tender' => 'points', 'amount' => 50, 'source_type' => 'layaway_refund'],
            ['posted_on' => '2026-10-02', 'tender' => 'cash', 'amount' => 25, 'source_type' => 'layaway_deposit'],
        ]);
        $book = new LayawayBook($statements, $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class));

        self::assertSame([
            ['posted_on' => '2026-10-01', 'tender' => 'points', 'amount' => 50, 'kind' => 'Refund'],
            ['posted_on' => '2026-10-02', 'tender' => 'Cash', 'amount' => 25, 'kind' => 'Deposit'],
        ], $book->payments('ticket-1'));
    }

    public function testAHoldWithoutATicketIsRefused(): void
    {
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::never())->method('postBatch');
        $book = new LayawayBook($this->createStub(Statements::class), $this->createStub(LedgerStore::class), $postings);
        try {
            $book->hold('sess', '2026-10-01', '', ['lines' => [], 'sum' => 10, 'check' => null, 'cash' => 10]);
            self::fail('a blank ticket was parked');
        } catch (DatabaseRefusal $error) {
            self::assertSame('there is no open ticket', $error->getMessage());
        }
    }

    public function testAHoldSendsEachTenderRoleAndItsAmount(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturnCallback(static fn (string $sql, array $params): array => [[
            'role' => ['acct-cash' => 'cash', 'acct-check' => 'checks'][$params[0]] ?? null,
        ]]);
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('postBatch')
            ->with(
                ['2026-10-01'],
                'layaway_hold(?::uuid, ?::jsonb, ?, ?::date, ?::uuid)',
                ['ticket-1', '{"cash":300,"checks":200}', '77', '2026-10-01', 'sess'],
            )
            ->willReturn(2);
        $book = new LayawayBook($statements, $this->createStub(LedgerStore::class), $postings);

        $book->hold('sess', '2026-10-01', 'ticket-1', [
            'lines' => [
                ['account_id' => 'acct-cash', 'debit' => 100, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null],
                ['account_id' => 'acct-check', 'debit' => 200, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null],
                ['account_id' => 'acct-cash', 'debit' => 200, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null],
                ['account_id' => 'acct-none', 'debit' => 0, 'credit' => 5, 'subledger_type' => null, 'subledger_ref' => null],
            ],
            'sum' => 500,
            'check' => '77',
            'cash' => 300,
        ]);
    }

    public function testANothingTenderIsSentAsAnEmptyObject(): void
    {
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('postBatch')
            ->with(['2026-10-01'], self::anything(), ['ticket-1', '{}', null, '2026-10-01', 'sess'])
            ->willReturn(0);

        (new LayawayBook($this->createStub(Statements::class), $this->createStub(LedgerStore::class), $postings))
            ->hold('sess', '2026-10-01', 'ticket-1', ['lines' => [], 'sum' => 0, 'check' => null, 'cash' => 0]);
    }

    public function testAMissingChartRoleIsRefused(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([[]]);
        $book = new LayawayBook($statements, $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class));
        try {
            $book->hold('sess', '2026-10-01', 'ticket-1', [
                'lines' => [['account_id' => 'acct', 'debit' => 10, 'credit' => 0, 'subledger_type' => null, 'subledger_ref' => null]],
                'sum' => 10,
                'check' => null,
                'cash' => 10,
            ]);
            self::fail('a blank role was parked');
        } catch (DatabaseRefusal $error) {
            self::assertSame('a layaway takes cash, card, or a check', $error->getMessage());
        }
    }

    public function testCancelAsksTheDatabase(): void
    {
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('perform')
            ->with('2026-10-01', 'layaway_cancel(?::uuid, ?::date, ?::uuid)', ['ticket-1', '2026-10-01', 'sess'])
            ->willReturn('ticket-1');
        $book = new LayawayBook($this->createStub(Statements::class), $this->createStub(LedgerStore::class), $postings);

        $book->cancel('sess', '2026-10-01', 'ticket-1');
        try {
            $book->cancel('sess', '2026-10-01', '');
            self::fail('a blank ticket was cancelled');
        } catch (DatabaseRefusal $error) {
            self::assertSame('that ticket is not parked', $error->getMessage());
        }
    }

    public function testDepositsAreIncludedOnTheTender(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturn('layaway');
        $book = new LayawayBook($this->createStub(Statements::class), $ledger, $this->createStub(PostingFunctions::class));
        $tender = $book->include('ticket-1', 25, [
            'lines' => [],
            'sum' => 10,
            'check' => null,
            'cash' => 10,
        ]);

        self::assertSame(35, $tender['sum']);
        self::assertSame('layaway', $tender['lines'][0]['account_id']);
        self::assertSame(25, $tender['lines'][0]['debit']);
    }

    public function testOneCentOfDepositIsIncluded(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('roleAccount')->willReturn('layaway');
        $tender = (new LayawayBook($this->createStub(Statements::class), $ledger, $this->createStub(PostingFunctions::class)))->include('ticket-1', 1, [
            'lines' => [],
            'sum' => 0,
            'check' => null,
            'cash' => 0,
        ]);

        self::assertSame(1, $tender['sum']);
        self::assertSame(1, $tender['lines'][0]['debit']);
    }
}
