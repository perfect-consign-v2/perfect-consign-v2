<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Mall;

use PerfectConsign\Feature\Mall\MallMeasure;
use PerfectConsign\Feature\Mall\MallWrite;
use PHPUnit\Framework\TestCase;

final class MallInputTest extends TestCase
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
        self::assertTrue(MallMeasure::isZone('America/Los_Angeles'));
        self::assertFalse(MallMeasure::isZone('Mars/Base'));
        self::assertFalse(MallMeasure::isZone(''));
    }

    public function testATakePercentKeepsOneDecimalWhenItIsATenth(): void
    {
        self::assertSame('10', MallMeasure::percent(1000));
        self::assertSame('10.5', MallMeasure::percent(1050));
        self::assertSame('10.05', MallMeasure::percent(1005));
    }
}
