<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Mall;

use InvalidArgumentException;
use PerfectConsign\Feature\Mall\MallGuard;
use PerfectConsign\Feature\Mall\MallMeasure;
use PerfectConsign\Feature\Mall\MallWrite;
use PHPUnit\Framework\TestCase;

final class MallGuardTest extends TestCase
{
    public function testAMallWriteKeepsThePostedFlags(): void
    {
        $write = MallWrite::posted(10, 8, 120, 90, [
            'color' => true,
            'category' => false,
            'size' => true,
            'condition' => false,
            'department' => true,
            'brand' => false,
            'portal' => true,
            'inventory' => false,
        ]);

        self::assertSame(10, $write->boothWidth);
        self::assertSame(8, $write->boothDepth);
        self::assertSame(120, $write->floorWidth);
        self::assertSame(90, $write->floorDepth);
        self::assertSame(
            ['true', 'false', 'true', 'false', 'true', 'false', 'true', 'false'],
            $write->flags->stored()
        );
    }

    public function testAMallTimeZoneMustBeAnIanaName(): void
    {
        MallGuard::requireZone('America/Los_Angeles');
        $this->refused(static fn (): mixed => MallGuard::requireZone('Mars/Base'), 'that time zone is not an IANA name');
    }

    public function testATakePercentKeepsOneDecimalWhenItIsATenth(): void
    {
        self::assertSame('10', MallMeasure::percent(1000));
        self::assertSame('10.5', MallMeasure::percent(1050));
        self::assertSame('10.05', MallMeasure::percent(1005));
    }

    private function refused(callable $call, string $message): void
    {
        try {
            $call();
            self::fail($message);
        } catch (InvalidArgumentException $error) {
            self::assertSame($message, $error->getMessage());
        }
    }
}
