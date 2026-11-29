<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\ErrorHandling;
use PHPUnit\Framework\TestCase;

final class ErrorHandlingTraceArgsTest extends TestCase
{
    private string|false $before = false;

    private string|false $length = false;

    protected function setUp(): void
    {
        $this->before = ini_get('zend.exception_ignore_args');
        $this->length = ini_get('zend.exception_string_param_max_len');
    }

    protected function tearDown(): void
    {
        if (is_string($this->before)) {
            ini_set('zend.exception_ignore_args', $this->before);
        }
        if (is_string($this->length)) {
            ini_set('zend.exception_string_param_max_len', $this->length);
        }
    }

    public function testATraceKeepsTheCallButNotTheArguments(): void
    {
        // Start from PHP's own defaults, which show a short string argument in a trace,
        // whatever this machine's php.ini says (CI's shortens it to '...').
        ini_set('zend.exception_ignore_args', '0');
        ini_set('zend.exception_string_param_max_len', '15');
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
