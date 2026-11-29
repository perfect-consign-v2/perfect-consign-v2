<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\ErrorHandling;
use PHPUnit\Framework\TestCase;

final class ErrorHandlingTraceArgsTest extends TestCase
{
    private string|false $before = false;

    protected function setUp(): void
    {
        $this->before = ini_get('zend.exception_ignore_args');
    }

    protected function tearDown(): void
    {
        if (is_string($this->before)) {
            ini_set('zend.exception_ignore_args', $this->before);
        }
    }

    public function testATraceKeepsTheCallButNotTheArguments(): void
    {
        ini_set('zend.exception_ignore_args', '0');
        $loose = $this->thrownBy('loose-secret');
        self::assertSame(['loose-secret'], $loose->getTrace()[0]['args'] ?? null);
        self::assertStringContainsString('loose-secret', $loose->getTraceAsString());

        ErrorHandling::keepArgumentsOutOfTraces();

        self::assertSame('1', ini_get('zend.exception_ignore_args'));
        $kept = $this->thrownBy('hunter2-secret');
        $frame = $kept->getTrace()[0] ?? [];
        self::assertSame('throwWith', $frame['function'] ?? null);
        self::assertArrayNotHasKey('args', $frame);
        self::assertStringContainsString('throwWith()', $kept->getTraceAsString());
        self::assertStringNotContainsString('hunter2-secret', $kept->getTraceAsString());
    }

    private function thrownBy(string $secret): \RuntimeException
    {
        try {
            $this->throwWith($secret);
        } catch (\RuntimeException $error) {
            return $error;
        }
    }

    private function throwWith(string $secret): never
    {
        throw new \RuntimeException('failed for ' . strlen($secret));
    }
}
