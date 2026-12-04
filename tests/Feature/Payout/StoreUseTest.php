<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Payout;

use InvalidArgumentException;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Feature\Payout\StoreUse;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;

/**
 * StoreUse only asks the database. What a store use may be, its lines, and
 * posting a form once are proved by sql/prove_post_store_use.sql.
 */
final class StoreUseTest extends TestCase
{
    private const VENDOR = '01900000-0000-7000-8000-0000000000v1';

    private const JOURNAL = '01900000-0000-7000-8000-0000000000j1';

    private const TOKEN = '0123456789abcdef0123456789abcdef';

    public function testRecordAsksTheDatabaseToPostTheUse(): void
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

        self::assertSame(self::JOURNAL, $this->use($statements, $postings)->record(
            self::VENDOR,
            ' AbC ',
            1250,
            '2026-06-15',
            'Lamp',
            'For the desk',
            self::TOKEN,
        ));
        self::assertSame([[
            '2026-06-15',
            'post_store_use(?::uuid, ?, ?, ?, ?, ?::date, ?)',
            [self::VENDOR, ' AbC ', 1250, 'Lamp', 'For the desk', '2026-06-15', self::TOKEN],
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
            $this->use($statements, $this->createStub(PostingFunctions::class))->vendors(),
        );
        $empty = $this->createStub(Statements::class);
        $empty->method('rows')->willReturn([]);
        self::assertSame([], $this->use($empty, $this->createStub(PostingFunctions::class))->vendors());
    }

    public function testAVendorRowWithoutANameIsRefused(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('rows')->willReturn([['id' => self::VENDOR]]);
        $this->expectException(InvalidArgumentException::class);
        $this->use($statements, $this->createStub(PostingFunctions::class))->vendors();
    }

    private function use(Statements $statements, PostingFunctions $postings): StoreUse
    {
        $session = $this->createStub(Session::class);
        $session->method('get')->willReturnCallback(static fn (string $key): string => match ($key) {
            'owner_name' => 'ada',
            'actor_username' => 'ada',
            'actor_role' => 'owner',
            'actor_account' => '01900000-0000-7000-8000-0000000000a1',
            default => '',
        });

        return new StoreUse($postings, $statements, QuietAudit::journal($statements, new Actor($session)));
    }
}
