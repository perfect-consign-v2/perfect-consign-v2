<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\Cutover;

use CutoverBalances;
use CutoverItems;
use CutoverPlan;
use CutoverReplay;
use CutoverSnapshot;
use DateTimeImmutable;
use InvalidArgumentException;
use PerfectConsign\Tests\Support\CutoverCopy;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * The counts the move starts from, worked out from PC1's copy alone: what
 * was on the shelf at the cut (what PC1 has now, plus what sold since, plus
 * what went home since), each vendor's balance at the cut, and where the cut
 * falls on the store's clock. Money PC1 gave back after the cut, which the
 * load cannot replay yet, stops it before anything is wiped.
 */
final class CutoverCountsTest extends TestCase
{
    private const ZONE = 'America/Chicago';

    private string $parent;

    public static function setUpBeforeClass(): void
    {
        CutoverCopy::loadLoader();
    }

    protected function setUp(): void
    {
        $this->parent = sys_get_temp_dir() . '/cutover-counts-' . bin2hex(random_bytes(4));
    }

    protected function tearDown(): void
    {
        CutoverCopy::remove($this->parent);
    }

    public function testTheCutEndsAtTheStoresMidnightOnTheDayClocksFallBack(): void
    {
        $plan = $this->plan();
        // Nov 1 2026 is the day Central time falls back; the cut ends at its first moment, still CDT.
        self::assertSame('2026-11-01T05:00:00+00:00', $plan->cutEnd(self::ZONE)->setTimezone(new \DateTimeZone('UTC'))->format('c'));
        self::assertSame('2026-12-01T06:00:00+00:00', $plan->throughEnd(self::ZONE)->setTimezone(new \DateTimeZone('UTC'))->format('c'));
    }

    public function testAPlanWithABadDayOrAddressIsRefused(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('that is not a store address');
        new CutoverPlan('test-store', 'Bad Slug', 'Sallisaw', 'OK', '2026-10-31', '2026-11-30', 'store', []);
    }

    public function testWhatIsOnHandNowCountsPickUpsAfterTheGivenMoment(): void
    {
        $cut = $this->cutEnd();
        self::assertSame(3, CutoverItems::onHandNow($this->item('available', 3), $cut));
        self::assertSame(0, CutoverItems::onHandNow($this->item('sold', 0), $cut));
        self::assertSame(2, CutoverItems::onHandNow($this->item('picked_up', 2, '2026-11-29T02:05:14+00:00'), $cut));
        self::assertSame(0, CutoverItems::onHandNow($this->item('picked_up', 2, '2026-10-29T02:05:14+00:00'), $cut));
        // A piece picked up a moment before the cut ends was gone at the cut.
        self::assertSame(0, CutoverItems::onHandNow($this->item('picked_up', 1, '2026-11-01T04:59:59+00:00'), $cut));
        self::assertSame(1, CutoverItems::onHandNow($this->item('picked_up', 1, '2026-11-01T05:00:00+00:00'), $cut));
    }

    public function testAPickUpWithNoCountIsNotGuessed(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 item A-1 was picked up with no count left in PC1');
        CutoverItems::onHandNow($this->item('picked_up', 0, '2026-11-29T02:05:14+00:00'), $this->cutEnd());
    }

    public function testAPickUpWithNoMomentIsNotGuessed(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 item A-1 was picked up, but PC1 does not say when');
        CutoverItems::onHandNow($this->item('picked_up', 1, null), $this->cutEnd());
    }

    public function testAStatusPc2DoesNotKnowStops(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 item A-1 has a status PC2 does not know: lost');
        CutoverItems::onHandNow($this->item('lost', 1), $this->cutEnd());
    }

    public function testSoldSinceCountsOnlySalesThatStoodAfterTheCutNetOfReturns(): void
    {
        $copy = CutoverSnapshot::open((new CutoverCopy())
            ->store('sales', [
                $this->sale('before', '2026-10-31T23:00:00+00:00', 'completed'),
                $this->sale('after', '2026-11-02T18:00:00+00:00', 'completed'),
                $this->sale('voided', '2026-11-03T18:00:00+00:00', 'voided'),
                $this->sale('december', '2026-12-02T18:00:00+00:00', 'completed'),
            ])
            ->store('sale_items', [
                $this->line('before', 'i1', 1, 0),
                $this->line('after', 'i1', 3, 1),
                $this->line('after', null, 1, 0),
                $this->line('voided', 'i1', 5, 0),
                $this->line('december', 'i2', 2, 0),
            ])
            ->write($this->parent));
        self::assertSame(['i1' => 2, 'i2' => 2], CutoverItems::soldSince($copy, $this->cutEnd()));
    }

    public function testEachVendorsBalanceAtTheCutIsTheirLedgerBeforeIt(): void
    {
        $copy = CutoverSnapshot::open((new CutoverCopy())
            ->store('consignor_ledger_entries', [
                ['consignor_id' => 'v2', 'occurred_at' => '2026-10-15T15:00:00+00:00', 'amount_cents' => 1200],
                ['consignor_id' => 'v1', 'occurred_at' => '2026-10-20T15:00:00+00:00', 'amount_cents' => 5000],
                ['consignor_id' => 'v1', 'occurred_at' => '2026-11-01T04:59:59+00:00', 'amount_cents' => -1750],
                ['consignor_id' => 'v1', 'occurred_at' => '2026-11-01T05:00:00+00:00', 'amount_cents' => 999],
            ])
            ->write($this->parent));
        self::assertSame(['v1' => 3250, 'v2' => 1200], CutoverBalances::atCut($copy, $this->cutEnd()));
    }

    public function testAReturnOnOrAfterTheCutStopsTheLoad(): void
    {
        $copy = CutoverSnapshot::open((new CutoverCopy())
            ->store('sale_returns', [
                ['sale_return_id' => 'r1', 'return_number' => 'R-1', 'created_at' => '2026-10-27T19:50:54+00:00'],
                ['sale_return_id' => 'r2', 'return_number' => 'R-2', 'created_at' => '2026-12-02T16:00:00+00:00'],
            ])
            ->write($this->parent));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 return R-2 on 2026-12-02 is on or after the cut; the move does not replay returns yet');
        CutoverReplay::refuseGiveBacks($copy, $this->cutEnd(), self::ZONE);
    }

    public function testASaleRefundedOnOrAfterTheCutStopsTheLoad(): void
    {
        $copy = CutoverSnapshot::open((new CutoverCopy())
            ->store('sales', [
                $this->sale('old', '2026-05-26T17:55:48+00:00', 'refunded', '2026-05-27T15:44:57+00:00'),
                $this->sale('new', '2026-10-30T17:00:00+00:00', 'refunded', '2026-11-03T15:00:00+00:00'),
            ])
            ->write($this->parent));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 sale S-new was refunded on 2026-11-03, on or after the cut');
        CutoverReplay::refuseGiveBacks($copy, $this->cutEnd(), self::ZONE);
    }

    public function testGiveBacksBeforeTheCutAreInTheOpening(): void
    {
        $copy = CutoverSnapshot::open((new CutoverCopy())
            ->store('sale_returns', [['sale_return_id' => 'r1', 'return_number' => 'R-1', 'created_at' => '2026-11-01T04:59:59+00:00']])
            ->store('sales', [$this->sale('old', '2026-05-26T17:55:48+00:00', 'refunded', '2026-05-27T15:44:57+00:00')])
            ->write($this->parent));
        CutoverReplay::refuseGiveBacks($copy, $this->cutEnd(), self::ZONE);
        $this->addToAssertionCount(1);
    }

    public function testAMissedSaleIsKeyedByItsPc1LineSoEveryRebuildPostsTheSameOne(): void
    {
        self::assertSame('2e5dc931a3c14f94b6aa0c94e1a7b5c6', CutoverReplay::missedToken('2E5DC931-A3C1-4F94-B6AA-0C94E1A7B5C6'));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('does not have an id the missed sale can be keyed by');
        CutoverReplay::missedToken('line-7');
    }

    private function plan(): CutoverPlan
    {
        return new CutoverPlan('test-store', 'test-store', 'Sallisaw', 'OK', '2026-10-31', '2026-11-30', 'store', []);
    }

    private function cutEnd(): DateTimeImmutable
    {
        return $this->plan()->cutEnd(self::ZONE);
    }

    /**
     * @return array<string, mixed>
     */
    private function item(string $status, int $quantity, ?string $updated = '2026-11-15T12:00:00+00:00'): array
    {
        return ['sku' => 'A-1', 'status' => $status, 'quantity' => $quantity, 'updated_at' => $updated];
    }

    /**
     * @return array<string, mixed>
     */
    private function sale(string $id, string $at, string $status, ?string $updated = null): array
    {
        return ['sale_id' => $id, 'sale_number' => 'S-' . $id, 'created_at' => $at, 'updated_at' => $updated ?? $at, 'status' => $status];
    }

    /**
     * @return array<string, mixed>
     */
    private function line(string $sale, ?string $item, int $quantity, int $returned): array
    {
        return ['sale_item_id' => $sale . '-' . ($item ?? 'cert'), 'sale_id' => $sale, 'item_id' => $item, 'quantity' => $quantity, 'returned_quantity' => $returned];
    }
}
