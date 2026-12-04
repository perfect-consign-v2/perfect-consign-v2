<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Book;

use PerfectConsign\Feature\Book\JournalVoids;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

/**
 * JournalVoids only asks; which entries may be voided is proved by
 * sql/prove_void_journal.sql.
 */
final class JournalVoidsTest extends TestCase
{
    public function testItReadsTheDatabaseAnswer(): void
    {
        $yes = $this->createStub(Statements::class);
        $yes->method('bound')->willReturn([['voidable' => 'true']]);
        $no = $this->createStub(Statements::class);
        $no->method('bound')->willReturn([]);

        self::assertTrue((new JournalVoids($yes))->voidable('j'));
        self::assertFalse((new JournalVoids($no))->voidable('j'));
        self::assertTrue((new JournalVoids($yes))->onRegister('j'));
        self::assertFalse((new JournalVoids($no))->onRegister('j'));
    }
}
