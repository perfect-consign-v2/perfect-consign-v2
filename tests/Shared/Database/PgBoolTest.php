<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Database;

use PerfectConsign\Shared\Database\PgBool;
use PHPUnit\Framework\TestCase;

final class PgBoolTest extends TestCase
{
    public function testAPostgresFlagIsReadAsOn(): void
    {
        self::assertTrue(PgBool::read(true));
        self::assertTrue(PgBool::read(1));
        self::assertTrue(PgBool::read('1'));
        self::assertTrue(PgBool::read('t'));
        self::assertTrue(PgBool::read('true'));
        self::assertFalse(PgBool::read(false));
        self::assertFalse(PgBool::read('f'));
        self::assertFalse(PgBool::read('false'));
        self::assertFalse(PgBool::read(null));
    }

    public function testAFlagIsBoundAsALiteral(): void
    {
        self::assertSame('true', PgBool::literal(true));
        self::assertSame('false', PgBool::literal(false));
    }
}
