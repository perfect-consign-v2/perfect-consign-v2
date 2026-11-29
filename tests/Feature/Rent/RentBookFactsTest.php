<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use InvalidArgumentException;
use PerfectConsign\Feature\Rent\RentBookFacts;
use PHPUnit\Framework\TestCase;

final class RentBookFactsTest extends TestCase
{
    private const STAY = '01900000-0000-7000-8000-0000000a7301';
    private const NEXT = '01900000-0000-7000-8000-0000000a7302';

    public function testALiveChargeIsKeyedByTheStayItsKeyNames(): void
    {
        $charges = RentBookFacts::charges([
            ['posting_key' => 'rent-charge:' . self::STAY . ':2026-03', 'journal_id' => 'j1', 'debit_total_minor' => 31000, 'reversed' => false],
            ['posting_key' => 'rent-charge:' . self::NEXT . ':2026-03', 'journal_id' => 'j2', 'debit_total_minor' => 17000, 'reversed' => 'f'],
        ], ['2026-03']);

        self::assertSame([
            self::STAY => ['journalId' => 'j1', 'amount' => 31000],
            self::NEXT => ['journalId' => 'j2', 'amount' => 17000],
        ], $charges);
    }

    public function testAReversedOtherMonthOrForeignChargeIsNotLive(): void
    {
        $charges = RentBookFacts::charges([
            ['posting_key' => 'rent-charge:' . self::STAY . ':2026-03', 'journal_id' => 'j1', 'debit_total_minor' => 31000, 'reversed' => 't'],
            ['posting_key' => 'rent-charge:' . self::STAY . ':2026-04', 'journal_id' => 'j2', 'debit_total_minor' => 31000, 'reversed' => false],
            ['posting_key' => 'late-fee:' . self::STAY . ':2026-03', 'journal_id' => 'j3', 'debit_total_minor' => 2500, 'reversed' => false],
        ], ['2026-03']);

        self::assertSame([], $charges);
    }

    public function testOnlyAStayThatStillOwesIsOwing(): void
    {
        $owing = RentBookFacts::owing([
            $this->openRow(self::STAY, '2026-03-14', 2500),
            $this->openRow(self::NEXT, null, 0),
        ]);

        self::assertSame([[
            'stay' => [
                'id' => self::STAY,
                'boothId' => 'booth-s7',
                'vendorId' => 'ann',
                'vendorName' => 'Ann Moves',
                'startsOn' => '2026-01-01',
                'endsOn' => '2026-03-14',
            ],
            'open' => 2500,
        ]], $owing);
    }

    public function testAnOwingRowWithoutItsStayIsRefused(): void
    {
        $row = $this->openRow(self::STAY, null, 100);
        $row['stay_id'] = '';

        $this->expectException(InvalidArgumentException::class);
        RentBookFacts::owing([$row]);
    }

    /**
     * @return array<string, mixed>
     */
    private function openRow(string $stay, ?string $endsOn, int $open): array
    {
        return [
            'stay_id' => $stay,
            'booth_id' => 'booth-s7',
            'vendor_id' => 'ann',
            'vendor_name' => 'Ann Moves',
            'starts_on' => '2026-01-01',
            'ends_on' => $endsOn,
            'open_minor' => $open,
        ];
    }
}
