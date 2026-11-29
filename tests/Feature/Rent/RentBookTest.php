<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Rent;

use InvalidArgumentException;
use PerfectConsign\Feature\Rent\RentBook;
use PerfectConsign\Feature\Rent\RentLines;
use PHPUnit\Framework\TestCase;

final class RentBookTest extends TestCase
{
    private const ADA = '01900000-0000-7000-8000-0000000000a1';

    private const BEA = '01900000-0000-7000-8000-0000000000a2';

    private const NORTH = '01900000-0000-7000-8000-0000000000b1';

    private const SOUTH = '01900000-0000-7000-8000-0000000000b2';

    private const EAST = '01900000-0000-7000-8000-0000000000b3';

    private const JOURNAL = '01900000-0000-7000-8000-0000000000c1';

    public function testAnUnchargedRateIsStillToCharge(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A10', 'North')],
                [$this->stay(self::NORTH, self::ADA, 'Ada', '2026-10-01', null)],
                [$this->rate(self::NORTH, 4000, self::ADA)],
                [],
                []
            ),
            '2026-10',
            '2026-10-03'
        );

        self::assertSame('October 2026', $book['label']);
        self::assertSame('2026-09', $book['previous']);
        self::assertSame('2026-11', $book['next']);
        self::assertSame(4000, $book['stats']['due_minor'], 'stats( sums an uncharged rate');
        self::assertTrue($book['rows'][0]['chargeable'], 'posted( keeps a stay that covers the charge date');
        self::assertSame(1, $book['stats']['due_count'], 'present( names the holder and the rate');
        self::assertSame(0, $book['stats']['charged_count']);
        self::assertSame(0, $book['stats']['owed_minor']);
        self::assertSame(0, $book['stats']['owed_count']);
        self::assertFalse($book['rows'][0]['charged']);
        self::assertSame(4000, $book['rows'][0]['rate_minor']);
        self::assertSame('2026-10-03', $book['rows'][0]['charge_date']);
        self::assertSame(self::ADA, $book['rows'][0]['vendor_id']);
        self::assertSame('Ada', $book['rows'][0]['vendor_name']);
        self::assertSame('', $book['rows'][0]['collect_amount']);
    }

    public function testAChargedMonthStaysCharged(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [$this->stay(self::NORTH, self::ADA, 'Ada', '2020-01-01', null)],
                [$this->rate(self::NORTH, 10000, self::ADA)],
                [$this->charge(self::NORTH, self::ADA, '2026-06', 10000, false)],
                [$this->owes(self::NORTH, self::ADA, 'Ada', '2020-01-01', null, 10000)]
            ),
            '2026-06',
            '2026-10-03'
        );

        self::assertSame('June 2026', $book['label']);
        self::assertSame(0, $book['stats']['due_count']);
        self::assertSame(10000, $book['stats']['charged_minor'], 'charges( keeps the live journal');
        self::assertSame(1, $book['stats']['charged_count']);
        self::assertSame(10000, $book['stats']['owed_minor']);
        self::assertTrue($book['rows'][0]['charged']);
        self::assertSame(self::JOURNAL, $book['rows'][0]['journal_id']);
        self::assertSame(10000, $book['rows'][0]['charge_minor']);
        self::assertSame('2026-06-01', $book['rows'][0]['charge_date']);
        self::assertSame('100.00', $book['rows'][0]['collect_amount']);
    }

    public function testAReversedChargeIsStillToCharge(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [$this->stay(self::NORTH, self::ADA, 'Ada', '2026-10-01', null)],
                [$this->rate(self::NORTH, 4000, self::ADA)],
                [
                    $this->charge(self::NORTH, self::ADA, '2026-10', 4000, true),
                    $this->charge(self::NORTH, self::ADA, '2026-09', 4000, false),
                ],
                []
            ),
            '2026-10',
            '2026-10-03'
        );

        self::assertFalse($book['rows'][0]['charged']);
        self::assertNull($book['rows'][0]['journal_id']);
        self::assertSame(1, $book['stats']['due_count'], 'chargeBooth( ignores a reversed charge');
        self::assertSame(4000, $book['stats']['due_minor']);
        self::assertSame(0, $book['stats']['charged_count']);
    }

    public function testOpenBalancePrefillsCollect(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::EAST, 'C1', 'East'),
                    $this->booth(self::NORTH, 'A1', 'North'),
                ],
                [],
                [],
                [],
                [
                    $this->owes(self::EAST, self::ADA, 'Ada', '2026-01-01', '2026-09-30', 10050),
                    $this->owes(self::NORTH, self::BEA, 'Bea', '2026-01-01', '2026-09-30', 0),
                ]
            ),
            '2026-10',
            '2026-10-03'
        );

        self::assertSame(['C1'], array_column($book['rows'], 'code'));
        self::assertSame(self::ADA, $book['rows'][0]['vendor_id'], 'owing( keeps the stay that owes after it left');
        self::assertSame($this->stayId(self::EAST, self::ADA), $book['rows'][0]['stay_id']);
        self::assertSame('booth-' . self::EAST, $book['rows'][0]['anchor']);
        self::assertNull($book['rows'][0]['rate_minor']);
        self::assertFalse($book['rows'][0]['chargeable'], 'a stay that left before the month is not charged again');
        self::assertSame(10050, $book['rows'][0]['open_minor']);
        self::assertSame('100.50', $book['rows'][0]['collect_amount']);
        self::assertSame(10050, $book['stats']['owed_minor'], 'openBalances( skips a zero balance');
        self::assertSame(1, $book['stats']['owed_count']);
    }

    public function testChargeDateFollowsTheMonth(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::SOUTH, 'A2', 'South'),
                    $this->booth(self::NORTH, 'A10', 'North'),
                ],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-06-15', null),
                    $this->stay(self::SOUTH, self::BEA, 'Bea', '2020-01-01', null),
                ],
                [
                    $this->rate(self::NORTH, 9000, self::ADA),
                    $this->rate(self::SOUTH, 8000, self::BEA),
                ],
                [],
                []
            ),
            '2026-06',
            '2026-10-03'
        );

        $byCode = [];
        foreach ($book['rows'] as $row) {
            $byCode[$row['code']] = $row;
        }
        self::assertSame(['A2', 'A10'], array_column($book['rows'], 'code'));
        self::assertSame('2026-06-15', $byCode['A10']['charge_date'], 'posted( chargeDate( uses the assignment start');
        self::assertSame(4800, $byCode['A10']['rate_minor'], 'charge( prorates the move-in month');
        self::assertTrue($byCode['A10']['chargeable']);
        self::assertSame('2026-06-01', $byCode['A2']['charge_date'], 'day( reads YYYY-MM-DD');
        self::assertSame(8000, $byCode['A2']['rate_minor']);
        self::assertSame(12800, $book['stats']['due_minor']);
    }

    public function testAnOverrideIsWhatGetsCharged(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [$this->stay(self::NORTH, self::ADA, 'Ada', '2026-03-15', null)],
                [$this->rate(self::NORTH, 6200, self::ADA)],
                [],
                []
            ),
            '2026-03',
            '2026-10-03'
        );

        self::assertSame(3400, $book['rows'][0]['rate_minor'], 'assignment rate( replaces the booth catalog before the move-in days');
        self::assertSame(3400, $book['stats']['due_minor']);
        self::assertTrue($book['rows'][0]['chargeable']);
    }

    public function testAStayThatStartsLaterIsNotChargedYet(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [$this->stay(self::NORTH, self::ADA, 'Ada', '2026-10-20', null)],
                [$this->rate(self::NORTH, 4000, self::ADA)],
                [],
                []
            ),
            '2026-10',
            '2026-10-03'
        );

        self::assertSame('Ada', $book['rows'][0]['vendor_name']);
        self::assertFalse($book['rows'][0]['chargeable'], 'posted( waits until the stay covers the charge date');
        self::assertSame(0, $book['stats']['due_count']);
        self::assertSame(4000, $book['rows'][0]['rate_minor']);
    }

    public function testTheLaterAssignmentHoldsTheBooth(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-06-01', '2026-06-14'),
                    $this->stay(self::NORTH, self::BEA, 'Bea', '2026-06-15', '2026-06-30'),
                ],
                [
                    $this->rate(self::NORTH, 1000, self::ADA),
                    $this->rate(self::NORTH, 1000, self::BEA),
                ],
                [],
                []
            ),
            '2026-06',
            '2026-10-03'
        );

        self::assertSame(self::BEA, $book['rows'][0]['vendor_id'], 'held( puts the later start first');
        self::assertSame('Bea', $book['rows'][0]['vendor_name'], 'stays( reads both assignments');
        self::assertSame('2026-06-15', $book['rows'][0]['charge_date'], 'endDate( keeps an end inside the month');
        self::assertSame('booth-' . self::NORTH, $book['rows'][0]['anchor'], 'the first row of a booth anchors the booth');
        self::assertSame(self::ADA, $book['rows'][1]['vendor_id'], 'held( keeps the earlier stay in the month');
        self::assertSame('stay-' . $this->stayId(self::NORTH, self::ADA), $book['rows'][1]['anchor']);
    }

    public function testAMidMonthHandoverChargesEachStayOnItsOwn(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-01-01', '2026-06-14'),
                    $this->stay(self::NORTH, self::BEA, 'Bea', '2026-06-15', null),
                ],
                [
                    $this->rate(self::NORTH, 30000, self::ADA),
                    $this->rate(self::NORTH, 30000, self::BEA),
                ],
                [$this->charge(self::NORTH, self::ADA, '2026-06', 30000, false)],
                [$this->owes(self::NORTH, self::ADA, 'Ada', '2026-01-01', '2026-06-14', 30000)]
            ),
            '2026-06',
            '2026-10-03'
        );
        $byVendor = [];
        foreach ($book['rows'] as $row) {
            $byVendor[(string) $row['vendor_id']] = $row;
        }

        self::assertSame(['A1', 'A1'], array_column($book['rows'], 'code'), 'a booth shows one row per stay in the month');
        self::assertSame($this->stayId(self::NORTH, self::ADA), $byVendor[self::ADA]['stay_id']);
        self::assertTrue($byVendor[self::ADA]['charged'], 'the outgoing stay keeps its own full-month charge');
        self::assertSame(30000, $byVendor[self::ADA]['charge_minor']);
        self::assertSame(30000, $byVendor[self::ADA]['open_minor']);
        self::assertSame($this->stayId(self::NORTH, self::BEA), $byVendor[self::BEA]['stay_id']);
        self::assertFalse($byVendor[self::BEA]['charged'], 'the outgoing charge does not count as the incoming one');
        self::assertTrue($byVendor[self::BEA]['chargeable']);
        self::assertSame('2026-06-15', $byVendor[self::BEA]['charge_date']);
        self::assertSame(16000, $byVendor[self::BEA]['rate_minor'], 'the incoming stay is prorated from its move-in');
        self::assertSame(0, $byVendor[self::BEA]['open_minor']);
        self::assertSame(1, $book['stats']['charged_count']);
        self::assertSame(1, $book['stats']['due_count']);
        self::assertSame(16000, $book['stats']['due_minor']);
    }

    public function testSearchAndStandingNarrowTheBook(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::NORTH, 'A10', 'North'),
                    $this->booth(self::SOUTH, 'A2', 'South'),
                ],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-10-01', null),
                    $this->stay(self::SOUTH, self::BEA, 'Bea', '2026-10-01', null),
                ],
                [
                    $this->rate(self::NORTH, 1000, self::ADA),
                    $this->rate(self::SOUTH, 2000, self::BEA),
                ],
                [$this->charge(self::SOUTH, self::BEA, '2026-10', 2000, false)],
                [$this->owes(self::NORTH, self::ADA, 'Ada', '2026-10-01', null, 1000)]
            ),
            '2026-10',
            '2026-10-03'
        );
        $ada = $this->book()->narrow($book['rows'], 'ADA', '');
        self::assertSame(['A10'], array_column($ada['rows'], 'code'), 'matches( finds the vendor');
        self::assertSame(0, $ada['counts']['charged'], 'counts( leaves an uncharged booth out of the charged tally');
        self::assertSame(1, $ada['matched']);
        $due = $this->book()->narrow($book['rows'], '', 'due');
        self::assertSame(['A10'], array_column($due['rows'], 'code'), 'picked( keeps the booth still to charge');
        self::assertSame('due', $due['standing'], 'standing( keeps a filter that has rows');
        self::assertSame(1, $due['counts']['due'], 'counts( tallies the searched rows');
        self::assertSame(1, $due['counts']['charged']);
        self::assertSame(1, $due['counts']['owed']);
        $charged = $this->book()->narrow($book['rows'], '', 'charged');
        self::assertSame(['A2'], array_column($charged['rows'], 'code'), 'kept( drops a charged booth from the due filter');
        $owed = $this->book()->narrow($book['rows'], 'bea', 'owed');
        self::assertSame('', $owed['standing']);
        self::assertSame(['A2'], array_column($owed['rows'], 'code'));
        $none = $this->book()->narrow($book['rows'], 'nope', 'due');
        self::assertSame([], $none['rows']);
        self::assertSame(0, $none['matched']);
        self::assertSame('', $none['standing']);
    }

    public function testABadMonthFallsBackToTheCurrentMonth(): void
    {
        $book = $this->book();

        self::assertSame('2026-10', $book->month('nope', '2026-10-03'));
        self::assertSame('2026-10', $book->month('2026-13', '2026-10-03'));
        self::assertSame('2026-06', $book->month('2026-06', '2026-10-03'));
    }

    public function testARentMonthAndDateMustBeReal(): void
    {
        $lines = new RentLines();
        $rows = $lines->build(
            $this->facts([$this->booth(self::NORTH, 'A1', 'North')], [], [$this->rate(self::NORTH, 1000)], [], []),
            '2026-10',
            '2026-10-03'
        );
        self::assertSame('A1', $rows[0]['code']);
        try {
            $this->book()->assemble($this->facts([], [], [], [], []), '2026-13', '2026-10-03');
            self::fail('requireMonth( accepts only YYYY-MM');
        } catch (InvalidArgumentException $error) {
            self::assertSame('a rent month is YYYY-MM', $error->getMessage());
        }
        try {
            $this->book()->month('2026-06', 'yesterday');
            self::fail('requireDay( rejects a date that is not YYYY-MM-DD');
        } catch (InvalidArgumentException $error) {
            self::assertSame('a rent date is YYYY-MM-DD', $error->getMessage());
        }
        try {
            $lines->build(
                $this->facts(
                    [$this->booth(self::NORTH, 'A1', 'North')],
                    [$this->stay(self::NORTH, self::ADA, 'Ada', 'not-a-date', null)],
                    [$this->rate(self::NORTH, 1000, self::ADA)],
                    [],
                    []
                ),
                '2026-10',
                '2026-10-03'
            );
            self::fail('day( rejects a date that is not YYYY-MM-DD');
        } catch (InvalidArgumentException $error) {
            self::assertSame('a rent date is YYYY-MM-DD', $error->getMessage());
        }
    }

    public function testVacantBoothsAndOutsideAssignmentsStayOffTheBook(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::NORTH, 'A1', 'North'),
                    $this->booth(self::SOUTH, 'A2', 'South'),
                    $this->booth(self::EAST, 'A3', 'East'),
                ],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-01-01', '2026-05-31'),
                    $this->stay(self::SOUTH, self::BEA, 'Bea', '2026-07-01', null),
                ],
                [$this->rate(self::SOUTH, 5000)],
                [],
                []
            ),
            '2026-06',
            '2026-10-03'
        );

        self::assertSame(['A2'], array_column($book['rows'], 'code'), 'blank( leaves a vacant booth off the book');
        self::assertNull($book['rows'][0]['vendor_id']);
        self::assertFalse($book['rows'][0]['chargeable'], 'posted( coversStay( skips a rated booth with no holder');
        self::assertSame(0, $book['stats']['due_count']);
        self::assertSame(5000, $book['rows'][0]['rate_minor'], 'rates( uses the amount stored for that month');
    }

    public function testAOneCentBalanceAndANegativeBalanceStayDistinct(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::NORTH, 'A1', 'North'),
                    $this->booth(self::SOUTH, 'A2', 'South'),
                ],
                [],
                [$this->rate(self::SOUTH, 5000)],
                [],
                [
                    $this->owes(self::NORTH, self::ADA, 'Ada', '2026-01-01', '2026-05-31', 1),
                    $this->owes(self::SOUTH, self::BEA, 'Bea', '2026-01-01', '2026-05-31', 2500),
                    $this->owes(self::SOUTH, self::EAST, 'Cal', '2025-01-01', '2025-12-31', 0),
                    $this->owes(self::SOUTH, self::JOURNAL, 'Dot', '2024-01-01', '2024-12-31', -50),
                ]
            ),
            '2026-06',
            '2026-10-03'
        );
        $byCode = [];
        foreach ($book['rows'] as $row) {
            $byCode[$row['code']] = $row;
        }

        self::assertSame(['A1', 'A2'], array_column($book['rows'], 'code'));
        self::assertSame(1, $byCode['A1']['open_minor'], 'blank( keeps a one-cent balance on the book');
        self::assertSame(2500, $byCode['A2']['open_minor'], 'openBalances( keeps an open balance when a later row is not positive');
        self::assertSame(2, $book['stats']['owed_count']);
        self::assertSame(2501, $book['stats']['owed_minor']);
    }

    public function testTheSameStartDateKeepsTheLaterAssignment(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [$this->booth(self::NORTH, 'A1', 'North')],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-06-01', null),
                    $this->stay(self::NORTH, self::BEA, 'Bea', '2026-06-01', null),
                ],
                [$this->rate(self::NORTH, 1000, self::BEA)],
                [],
                []
            ),
            '2026-06',
            '2026-10-03'
        );

        self::assertSame([self::ADA, self::BEA], array_column($book['rows'], 'vendor_id'), 'held( keeps both stays, neither replaces the other');
        self::assertNull($book['rows'][0]['rate_minor'], 'rates( reads each stay rate on its own');
        self::assertSame(1000, $book['rows'][1]['rate_minor']);
    }

    public function testAStayOnTheMonthBoundaryStillHoldsTheBooth(): void
    {
        $book = $this->book()->assemble(
            $this->facts(
                [
                    $this->booth(self::NORTH, 'A1', 'North'),
                    $this->booth(self::SOUTH, 'A2', 'South'),
                ],
                [
                    $this->stay(self::NORTH, self::ADA, 'Ada', '2026-06-30', null),
                    $this->stay(self::SOUTH, self::BEA, 'Bea', '2026-01-01', '2026-06-01'),
                ],
                [$this->rate(self::SOUTH, 8000, self::BEA)],
                [],
                []
            ),
            '2026-06',
            '2026-10-03'
        );
        $byCode = [];
        foreach ($book['rows'] as $row) {
            $byCode[$row['code']] = $row;
        }

        self::assertSame(self::ADA, $byCode['A1']['vendor_id'], 'covers( keeps a stay that starts on the last day');
        self::assertSame(self::BEA, $byCode['A2']['vendor_id'], 'covers( keeps a stay that ends on the first day');
        self::assertSame('2026-06-01', $byCode['A2']['charge_date'], 'coversStay( still charges the day a stay ends');
        self::assertTrue($byCode['A2']['chargeable']);
        self::assertSame(8000, $byCode['A2']['rate_minor']);
    }

    private function book(): RentBook
    {
        return new RentBook(new RentLines());
    }

    /**
     * @param list<array<string, mixed>> $booths
     * @param list<array<string, mixed>> $assignments
     * @param list<array<string, mixed>> $rates
     * @param list<array<string, mixed>> $charges
     * @param list<array<string, mixed>> $openRent
     * @return array{
     *   booths: list<array<string, mixed>>,
     *   assignments: list<array<string, mixed>>,
     *   rates: list<array<string, mixed>>,
     *   charges: list<array<string, mixed>>,
     *   open_rent: list<array<string, mixed>>
     * }
     */
    private function facts(array $booths, array $assignments, array $rates, array $charges, array $openRent): array
    {
        return [
            'booths' => $booths,
            'assignments' => $assignments,
            'rates' => $rates,
            'charges' => $charges,
            'open_rent' => $openRent,
        ];
    }

    /**
     * @return array{id: string, code: string, name: string}
     */
    private function booth(string $id, string $code, string $name): array
    {
        return ['id' => $id, 'code' => $code, 'name' => $name];
    }

    private function stayId(string $boothId, string $vendorId): string
    {
        return $boothId . '/' . $vendorId;
    }

    /**
     * @return array{stay_id: string, booth_id: string, vendor_id: string, vendor_name: string, starts_on: string, ends_on: ?string}
     */
    private function stay(string $boothId, string $vendorId, string $name, string $starts, ?string $ends): array
    {
        return [
            'stay_id' => $this->stayId($boothId, $vendorId),
            'booth_id' => $boothId,
            'vendor_id' => $vendorId,
            'vendor_name' => $name,
            'starts_on' => $starts,
            'ends_on' => $ends,
        ];
    }

    /**
     * What a stay still owes, with the stay itself.
     *
     * @return array{stay_id: string, booth_id: string, vendor_id: string, vendor_name: string, starts_on: string, ends_on: ?string, open_minor: int}
     */
    private function owes(string $boothId, string $vendorId, string $name, string $starts, ?string $ends, int $open): array
    {
        return $this->stay($boothId, $vendorId, $name, $starts, $ends) + ['open_minor' => $open];
    }

    /**
     * A stay rate, or a booth rate when no vendor is named (nobody holds the booth).
     *
     * @return array{booth_id: string, amount_minor: int, stay_id?: string}
     */
    private function rate(string $boothId, int $amount, ?string $vendorId = null): array
    {
        $rate = ['booth_id' => $boothId, 'amount_minor' => $amount];
        if ($vendorId !== null) {
            $rate['stay_id'] = $this->stayId($boothId, $vendorId);
        }

        return $rate;
    }

    /**
     * @return array{journal_id: string, posting_key: string, debit_total_minor: int, reversed: bool}
     */
    private function charge(string $boothId, string $vendorId, string $month, int $amount, bool $reversed): array
    {
        return [
            'journal_id' => self::JOURNAL,
            'posting_key' => 'rent-charge:' . $this->stayId($boothId, $vendorId) . ':' . $month,
            'debit_total_minor' => $amount,
            'reversed' => $reversed,
        ];
    }
}
