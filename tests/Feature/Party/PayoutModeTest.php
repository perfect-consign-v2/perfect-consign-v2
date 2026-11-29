<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Party;

use InvalidArgumentException;
use PerfectConsign\Feature\Party\PayoutMode;
use PHPUnit\Framework\TestCase;

final class PayoutModeTest extends TestCase
{
    public function testEachStoredModeParses(): void
    {
        foreach (['pay', 'credit_only', 'hold'] as $mode) {
            self::assertSame($mode, PayoutMode::parse($mode));
        }
    }

    public function testAnUnknownModeIsRefusedAndNeverBecomesPay(): void
    {
        foreach (['', 'nope', 'PAY', 'check'] as $mode) {
            try {
                PayoutMode::parse($mode);
                self::fail('payout mode ' . $mode . ' was accepted');
            } catch (InvalidArgumentException $error) {
                self::assertSame('Choose how they get paid.', $error->getMessage());
            }
        }
    }
}
