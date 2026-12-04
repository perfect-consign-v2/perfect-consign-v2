<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Payout;

use PerfectConsign\Feature\Payout\PayoutRunChecks;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

/**
 * Which checks are numbered, and when, is number_run_checks' answer, proved by
 * sql/prove_post_payout.sql.
 */
final class PayoutRunChecksTest extends TestCase
{
    public function testChecksMapFromTheRunLines(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([[
            'vendor_id' => '00000000-0000-7000-8000-0000000000a1',
            'check_minor' => 1250,
            'mode' => 'pay',
        ]]);
        $rows = (new PayoutRunChecks($statements))->checks('00000000-0000-7000-8000-000000000020');
        self::assertSame(1250, $rows[0]['check_minor'] ?? null);
    }

    public function testNumberingAsksTheDatabase(): void
    {
        $statements = $this->createMock(Statements::class);
        $statements->expects(self::once())->method('bound')
            ->with('SELECT number_run_checks(?::uuid, ?) AS written', ['00000000-0000-7000-8000-000000000020', 40])
            ->willReturn([['written' => 2]]);

        self::assertSame(2, (new PayoutRunChecks($statements))->assignNumbers('00000000-0000-7000-8000-000000000020', 40));
    }
}
