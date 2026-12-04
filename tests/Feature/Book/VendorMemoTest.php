<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Book;

use InvalidArgumentException;
use PerfectConsign\Feature\Book\VendorMemo;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;

final class VendorMemoTest extends TestCase
{
    private const VENDOR = '01900000-0000-7000-8000-0000000000v1';

    private const JOURNAL = '01900000-0000-7000-8000-0000000000j1';

    private const TOKEN = '0123456789abcdef0123456789abcdef';

    public function testOpenPayableRefusesAMissingVendor(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([]);
        $this->expectException(DatabaseRefusal::class);
        $this->expectExceptionMessage('a vendor memo needs a vendor');
        $this->memo($statements)->openPayable(self::VENDOR);
    }

    public function testOpenPayableReadsTheBalance(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturnOnConsecutiveCalls(
            [['id' => self::VENDOR]],
            [['owed' => '1500']],
        );

        self::assertSame(1500, $this->memo($statements)->openPayable(self::VENDOR));
    }

    public function testOpenPayableRefusesAMissingBalance(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturnOnConsecutiveCalls(
            [['id' => self::VENDOR]],
            [['owed' => null]],
        );
        $this->expectException(InvalidArgumentException::class);
        $this->memo($statements)->openPayable(self::VENDOR);
    }

    public function testRecordAsksTheDatabaseToPostTheMemo(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([['fresh' => 'true']]);
        $statements->method('affected')->willReturn(1);
        $calls = [];
        $postings = $this->createMock(PostingFunctions::class);
        $postings->expects(self::once())->method('post')->willReturnCallback(
            static function (string $date, string $call, array $values, ?string $session = null, ?string $check = null, ?int $tendered = null, ?callable $beforeCommit = null) use (&$calls): string {
                $calls[] = [$date, $call, $values];
                if ($beforeCommit !== null) {
                    $beforeCommit(self::JOURNAL);
                }

                return self::JOURNAL;
            },
        );

        self::assertSame(self::JOURNAL, $this->memo($statements, $postings)->record(
            self::VENDOR,
            'debit',
            250,
            '2026-06-15',
            ' rent fix ',
            self::TOKEN,
        ));
        self::assertSame([[
            '2026-06-15',
            'post_vendor_memo(?::uuid, ?, ?, ?, ?::date, ?)',
            [self::VENDOR, 'debit', 250, ' rent fix ', '2026-06-15', self::TOKEN],
        ]], $calls);
    }

    public function testVendorsAreListed(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([
            ['id' => self::VENDOR, 'name' => 'Ada'],
        ]);

        self::assertSame(
            [['id' => self::VENDOR, 'name' => 'Ada']],
            $this->memo($statements)->vendors(),
        );
        $empty = $this->createStub(Statements::class);
        $empty->method('rows')->willReturn([]);
        self::assertSame([], $this->memo($empty)->vendors());
    }

    public function testAVendorRowWithoutANameIsRefused(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([['id' => self::VENDOR]]);
        $this->expectException(InvalidArgumentException::class);
        $this->memo($statements)->vendors();
    }

    private function memo(Statements $statements, ?PostingFunctions $postings = null): VendorMemo
    {
        return new VendorMemo($postings ?? $this->createStub(PostingFunctions::class), $statements, QuietAudit::owner($statements));
    }
}
