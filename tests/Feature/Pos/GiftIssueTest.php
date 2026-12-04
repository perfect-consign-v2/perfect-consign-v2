<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Pos\GiftIssue;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

final class GiftIssueTest extends TestCase
{
    private const FORM_TOKEN = '0123456789abcdef0123456789abcdef';

    public function testAnIssueIsPostedByTheDatabase(): void
    {
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('post')
            ->with(
                '2026-10-01',
                'issue_stored_value(?, ?, ?, ?, ?, ?::date, ?::uuid, ?)',
                ['store_credit', 'SC-9', 500, 'checks', '1042', '2026-10-01', 'sess', self::FORM_TOKEN],
            )
            ->willReturn('00000000-0000-7000-8000-0000000000j1');
        $gifts = new GiftIssue($this->createStub(Statements::class), $this->createStub(LedgerStore::class), $postings);

        self::assertSame(
            '00000000-0000-7000-8000-0000000000j1',
            $gifts->issue('sess', '2026-10-01', 'SC-9', 500, 'checks', '1042', 'store_credit', self::FORM_TOKEN),
        );
    }

    public function testAUnknownKindIsRefusedOnTheBalance(): void
    {
        $gifts = new GiftIssue(
            $this->createStub(Statements::class),
            $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class),
        );
        try {
            $gifts->balance('GC-1', 'coupon');
            self::fail('an unknown gift kind was accepted');
        } catch (DatabaseRefusal $error) {
            self::assertSame('Choose a gift certificate, a gift card, or store credit.', $error->getMessage());
        }
    }

    public function testABlankNumberHasNoBalance(): void
    {
        $gifts = new GiftIssue(
            $this->createStub(Statements::class),
            $this->createStub(LedgerStore::class), $this->createStub(PostingFunctions::class),
        );

        self::assertNull($gifts->balance('   ', 'store_credit'));
    }

    public function testAMissingJournalIsNotAGiftSlip(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn(null);
        $gifts = new GiftIssue($this->createStub(Statements::class), $ledger, $this->createStub(PostingFunctions::class));
        try {
            $gifts->slip('00000000-0000-7000-8000-0000000000cc');
            self::fail('a missing journal was treated as a gift');
        } catch (DatabaseRefusal $error) {
            self::assertSame('that journal is not a gift certificate', $error->getMessage());
        }
    }

    public function testASaleJournalIsNotAGiftSlip(): void
    {
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn([
            'source_reference' => 'GC-1',
            'source_type' => 'sale',
            'is_reversal' => false,
            'posting_date' => '2026-10-01',
        ]);
        $gifts = new GiftIssue($this->createStub(Statements::class), $ledger, $this->createStub(PostingFunctions::class));
        try {
            $gifts->slip('00000000-0000-7000-8000-0000000000cc');
            self::fail('a sale journal was treated as a gift');
        } catch (DatabaseRefusal $error) {
            self::assertSame('that journal is not a gift certificate', $error->getMessage());
        }
    }

    public function testAGiftCardSlipNeedsAnIssuedAmount(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['balance' => 0]]);
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn([
            'source_reference' => 'GD-1',
            'source_type' => 'gift_card_issue',
            'is_reversal' => false,
            'posting_date' => new \DateTimeImmutable('2026-10-01'),
        ]);
        $ledger->method('lines')->willReturn([
            ['subledger_type' => 'cash', 'credit_minor' => 500],
            ['subledger_type' => 'gift_card', 'credit_minor' => 0],
        ]);
        $gifts = new GiftIssue($statements, $ledger, $this->createStub(PostingFunctions::class));
        try {
            $gifts->slip('00000000-0000-7000-8000-0000000000cc');
            self::fail('a gift without an issued amount was shown');
        } catch (DatabaseRefusal $error) {
            self::assertSame('that journal is not a gift certificate', $error->getMessage());
        }
    }

    public function testAStoreCreditSlipShowsThePostedAmount(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['balance' => 400]]);
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn([
            'source_reference' => 'SC-1',
            'source_type' => 'store_credit_issue',
            'is_reversal' => false,
            'posting_date' => '2026-10-02',
        ]);
        $ledger->method('lines')->willReturn([
            ['subledger_type' => 'store_credit', 'credit_minor' => 400],
        ]);
        $ledger->method('reversed')->willReturn(false);
        $gifts = new GiftIssue($statements, $ledger, $this->createStub(PostingFunctions::class));
        $slip = $gifts->slip('00000000-0000-7000-8000-0000000000cc');
        self::assertSame('SC-1', $slip['number']);
        self::assertSame(400, $slip['amount']);
        self::assertSame('Store credit', $slip['label']);
    }

    public function testAGiftCardSlipUsesTheCardLabel(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['balance' => 500]]);
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn([
            'source_reference' => 'GD-1',
            'source_type' => 'gift_card_issue',
            'is_reversal' => false,
            'posting_date' => '2026-10-02',
        ]);
        $ledger->method('lines')->willReturn([
            ['subledger_type' => 'gift_card', 'credit_minor' => 500],
        ]);
        $ledger->method('reversed')->willReturn(false);
        $gifts = new GiftIssue($statements, $ledger, $this->createStub(PostingFunctions::class));
        $slip = $gifts->slip('00000000-0000-7000-8000-0000000000cc');
        self::assertSame('Gift card', $slip['label']);
        self::assertSame(500, $slip['balance']);
    }

    public function testOneCentIsEnoughToShowTheSlip(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['balance' => 1]]);
        $ledger = $this->createStub(LedgerStore::class);
        $ledger->method('journal')->willReturn([
            'source_reference' => 'GC-1',
            'source_type' => 'gift_certificate_issue',
            'is_reversal' => false,
            'posting_date' => '2026-10-01',
        ]);
        $ledger->method('lines')->willReturn([
            ['subledger_type' => 'gift_certificate', 'credit_minor' => 0],
            ['subledger_type' => 'gift_certificate', 'credit_minor' => 1],
        ]);
        $ledger->method('reversed')->willReturn(false);
        $slip = (new GiftIssue($statements, $ledger, $this->createStub(PostingFunctions::class)))->slip('00000000-0000-7000-8000-0000000000cc');

        self::assertSame(1, $slip['amount']);
        self::assertSame(1, $slip['balance']);
    }
}
