<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Http\FormToken;
use PHPUnit\Framework\TestCase;

final class FormTokenTest extends TestCase
{
    public function testAFreshTokenIsThirtyTwoHexAndNeverRepeats(): void
    {
        $first = FormToken::fresh();
        self::assertMatchesRegularExpression('/^[0-9a-f]{32}$/', $first);
        self::assertNotSame($first, FormToken::fresh());
    }

    public function testAReShownFormKeepsTheTokenItWasSentWith(): void
    {
        $sent = str_repeat('ab', 16);
        self::assertSame($sent, FormToken::kept($sent));
        $replaced = FormToken::kept('not-a-token');
        self::assertNotSame('not-a-token', $replaced);
        self::assertMatchesRegularExpression('/^[0-9a-f]{32}$/', $replaced);
    }

    public function testAPostWithoutAValidTokenIsRefused(): void
    {
        self::assertSame(str_repeat('0f', 16), FormToken::required(str_repeat('0f', 16)));
        foreach (['', str_repeat('AB', 16), str_repeat('a', 31), str_repeat('g', 32)] as $offered) {
            try {
                FormToken::required($offered);
                self::fail('a bad form token was accepted: ' . $offered);
            } catch (DatabaseRefusal $error) {
                self::assertSame('This form expired. Reload the page and try again.', $error->getMessage());
            }
        }
    }
}
