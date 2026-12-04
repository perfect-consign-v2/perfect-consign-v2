<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Pos;

use PerfectConsign\Feature\Pos\ReceiptChange;
use PHPUnit\Framework\TestCase;

final class ReceiptChangeTest extends TestCase
{
    public function testChangeIsTheCashHandedBack(): void
    {
        $change = new ReceiptChange();
        self::assertSame(500, $change->due('10.00', 500));
        self::assertSame(199, $change->due('2.00', 1));
        self::assertSame(0, $change->due('1.00', 100));
        self::assertNull($change->due('', 500));
        self::assertNull($change->due('0', 500));
        self::assertNull($change->due('0.0', 500));
        self::assertNull($change->due('0.00', 500));
        self::assertNull($change->due('1.00', 0));
        self::assertNull($change->due('1.00', 200));
    }
}
