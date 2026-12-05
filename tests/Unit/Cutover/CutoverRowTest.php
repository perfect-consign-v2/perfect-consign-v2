<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\Cutover;

use CutoverRow;
use PerfectConsign\Tests\Support\CutoverCopy;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * The loader reads every PC1 value strictly: money must be whole cents,
 * counts and flags must be what they say, a missing value PC1 should have
 * stops the load with the column named, and nothing is filled in.
 */
final class CutoverRowTest extends TestCase
{
    public static function setUpBeforeClass(): void
    {
        CutoverCopy::loadLoader();
    }

    public function testTextIsTrimmedAndBlankIsNothing(): void
    {
        self::assertSame('Becca', CutoverRow::text(['name' => '  Becca '], 'name', 'a row'));
        self::assertSame('7', CutoverRow::optionalText(['code' => 7], 'code'));
        self::assertNull(CutoverRow::optionalText(['name' => '   '], 'name'));
        self::assertNull(CutoverRow::optionalText([], 'name'));
    }

    public function testMissingTextStopsWithTheColumnNamed(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 vendor 7 has no last_name');
        CutoverRow::text(['last_name' => ' '], 'last_name', 'PC1 vendor 7');
    }

    public function testTextThatIsNotTextStops(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 name is not text');
        CutoverRow::optionalText(['name' => ['a']], 'name');
    }

    /**
     * @return iterable<string, array{0: int|float, 1: int}>
     */
    public static function money(): iterable
    {
        yield 'dollars and cents' => [22.5, 2250];
        yield 'a whole number' => [7, 700];
        yield 'one cent' => [0.01, 1];
        yield 'a float that is not exact in binary' => [19.99, 1999];
        yield 'nothing' => [0.0, 0];
        yield 'a credit' => [-3.75, -375];
    }

    #[DataProvider('money')]
    public function testMoneyComesInAsWholeCents(int|float $dollars, int $cents): void
    {
        self::assertSame($cents, CutoverRow::cents(['price' => $dollars], 'price', 'a row'));
    }

    public function testMoneyFinerThanACentStops(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 item A1 has a price finer than 0.01: 1.005');
        CutoverRow::cents(['price' => 1.005], 'price', 'PC1 item A1');
    }

    public function testMoneyGivenAsTextStops(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('a row has no price');
        CutoverRow::cents(['price' => '22.50'], 'price', 'a row');
    }

    public function testAPercentIsBasisPoints(): void
    {
        self::assertSame(1000, CutoverRow::bps(['pct' => 10.0], 'pct', 'a row'));
        self::assertSame(1250, CutoverRow::bps(['pct' => 12.5], 'pct', 'a row'));
    }

    public function testACountMustBeAWholeNumber(): void
    {
        self::assertSame(3, CutoverRow::integer(['quantity' => 3], 'quantity', 'a row'));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('a row has no whole quantity');
        CutoverRow::integer(['quantity' => 3.0], 'quantity', 'a row');
    }

    public function testAFlagMustBeTrueOrFalse(): void
    {
        self::assertTrue(CutoverRow::flag(['on' => true], 'on', 'a row'));
        self::assertFalse(CutoverRow::flag(['on' => false], 'on', 'a row'));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('a row has no on');
        CutoverRow::flag(['on' => 'false'], 'on', 'a row');
    }

    public function testAMomentIsReadWithOrWithoutFractions(): void
    {
        $plain = CutoverRow::moment(['at' => '2026-11-01T05:00:00+00:00'], 'at');
        $fine = CutoverRow::moment(['at' => '2026-11-01T05:00:00.250000+00:00'], 'at');
        self::assertNotNull($plain);
        self::assertNotNull($fine);
        self::assertSame('2026-11-01T05:00:00+00:00', $plain->format('c'));
        self::assertSame('250000', $fine->format('u'));
        self::assertNull(CutoverRow::moment([], 'at'));
    }

    public function testAMomentInAnotherShapeStops(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 at is not a moment: 11/01/2026');
        CutoverRow::moment(['at' => '11/01/2026'], 'at');
    }

    public function testTheDayIsTheStoresDayNotUtc(): void
    {
        $late = CutoverRow::moment(['at' => '2026-11-01T03:30:00+00:00'], 'at');
        self::assertNotNull($late);
        // 10:30 pm on Oct 31 in Sallisaw.
        self::assertSame('2026-10-31', CutoverRow::day($late, 'America/Chicago'));
    }

    public function testADateMustBeADate(): void
    {
        self::assertSame('2026-11-30', CutoverRow::date(['on' => '2026-11-30'], 'on'));
        self::assertNull(CutoverRow::date(['on' => null], 'on'));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 on is not a date: 2026-11-30T00:00:00');
        CutoverRow::date(['on' => '2026-11-30T00:00:00'], 'on');
    }
}
