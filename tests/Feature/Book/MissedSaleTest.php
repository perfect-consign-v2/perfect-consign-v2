<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Book;

use InvalidArgumentException;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Feature\Book\MissedSale;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;

final class MissedSaleTest extends TestCase
{
    private const JOURNAL = '01900000-0000-7000-8000-0000000000j1';

    private const TOKEN = '0123456789abcdef0123456789abcdef';

    public function testThePieceAndTheShareComeFromTheDatabase(): void
    {
        $statements = $this->createMock(Statements::class);
        $statements->expects(self::once())->method('bound')->with(
            'SELECT vendor_name, description, share_minor FROM stall_missed_sale_quote(?, ?)',
            ['Ada-1', 10000],
        )->willReturn([['vendor_name' => 'Ada Lane', 'description' => 'Wool coat', 'share_minor' => '6000']]);

        self::assertSame(
            ['piece' => 'Wool coat', 'vendor' => 'Ada Lane', 'share' => 6000],
            $this->sale($statements, QuietAudit::session())->quote('Ada-1', 10000),
        );
    }

    public function testAQuoteWithoutAShareIsRefused(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([]);
        $this->expectException(InvalidArgumentException::class);
        $this->sale($statements, QuietAudit::session())->quote('Ada-1', 1000);
    }

    public function testTheOwnerAsksTheDatabaseToPostAndANewJournalIsAudited(): void
    {
        self::assertSame([self::JOURNAL, 1], $this->record('true'));
    }

    public function testARepeatedPressReturnsTheJournalWithoutASecondAudit(): void
    {
        self::assertSame([self::JOURNAL, 0], $this->record('false'));
    }

    public function testOnlyTheOwnerPostsIt(): void
    {
        $statements = $this->createStub(Statements::class);
        $audit = QuietAudit::owner($statements);
        $session = new Session(null, false);
        $session->set('actor_role', 'manager');
        $session->set('actor_username', 'mae');
        $session->set('actor_account', '01900000-0000-7000-8000-0000000000bb');
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::never())->method('post');

        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('Only the owner can do that.');
        (new MissedSale($postings, $statements, $audit, new Actor($session)))
            ->record('Ada-1', 1000, '2026-06-15', 'paid cash', self::TOKEN);
    }

    /**
     * @return array{0: string, 1: int}
     */
    private function record(string $fresh): array
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['fresh' => $fresh]]);
        $audits = 0;
        $statements->method('affected')->willReturnCallback(static function () use (&$audits): int {
            $audits++;

            return 1;
        });
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('post')->willReturnCallback(
            static function (
                string $date,
                string $call,
                array $values,
                ?string $session = null,
                ?string $check = null,
                ?int $tendered = null,
                ?callable $beforeCommit = null,
            ): string {
                self::assertSame('2026-06-15', $date);
                self::assertSame('stall_post_missed_sale(?, ?, ?::date, ?, ?, ?::uuid, ?)', $call);
                self::assertSame(['Ada-1', 1000, '2026-06-15', 'paid cash', self::TOKEN, '01900000-0000-7000-8000-0000000000aa', 'ada'], $values);
                self::assertNull($session);
                self::assertNotNull($beforeCommit);
                $beforeCommit(self::JOURNAL);

                return self::JOURNAL;
            },
        );
        $journal = (new MissedSale($postings, $statements, QuietAudit::owner($statements), new Actor(QuietAudit::session())))
            ->record('Ada-1', 1000, '2026-06-15', 'paid cash', self::TOKEN);

        return [$journal, $audits];
    }

    private function sale(Statements $statements, Session $session): MissedSale
    {
        return new MissedSale($this->createStub(PostingFunctions::class), $statements, QuietAudit::owner($statements), new Actor($session));
    }
}
