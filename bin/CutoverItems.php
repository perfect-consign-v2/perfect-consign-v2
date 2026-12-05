<?php

declare(strict_types=1);

use PerfectConsign\Shared\Scalar\RowValue;

/**
 * PC1 items in PC2. An item is a booth piece when its vendor has a stay on
 * the day it comes in and it has no expiry date, a consigned piece otherwise,
 * and store stock when it belongs to the store itself (PC1 vendor 0). Its
 * store take is kept on the item only where it differs from its vendor's,
 * and its brand, color, category, size, condition and department by name.
 */
final class CutoverItems
{
    public function __construct(
        private readonly CutoverDesk $desk,
        private readonly CutoverBuild $build,
        private readonly CutoverReport $report,
    ) {
    }

    /**
     * Units of each item sold since the cut, net of returns, on sales that
     * stood (a voided sale put its units back).
     *
     * @return array<string, int>
     */
    public static function soldSince(CutoverSnapshot $copy, DateTimeImmutable $cutEnd): array
    {
        $sales = [];
        foreach ($copy->rows('sales') as $sale) {
            $at = CutoverRow::moment($sale, 'created_at');
            if ($at !== null && $at >= $cutEnd && ($sale['status'] ?? null) === 'completed') {
                $sales[CutoverRow::text($sale, 'sale_id', 'a PC1 sale')] = true;
            }
        }
        $sold = [];
        foreach ($copy->rows('sale_items') as $line) {
            $sale = CutoverRow::text($line, 'sale_id', 'a PC1 sale line');
            if (!isset($sales[$sale])) {
                continue;
            }
            $item = CutoverRow::optionalText($line, 'item_id');
            if ($item === null) {
                continue;
            }
            $units = CutoverRow::integer($line, 'quantity', 'a PC1 sale line') - CutoverRow::integer($line, 'returned_quantity', 'a PC1 sale line');
            $sold[$item] = ($sold[$item] ?? 0) + $units;
        }

        return $sold;
    }

    /**
     * What PC1 has on hand now, counting a piece picked up at or after $since
     * as still there (its pick-up is an event the load replays, or comes after
     * the load). PC1 keeps a picked-up piece's count, and marks the moment it
     * went home only by its last change; a picked-up piece with no count or
     * no moment stops the load rather than being guessed.
     *
     * @param array<string, mixed> $item
     */
    public static function onHandNow(array $item, DateTimeImmutable $since): int
    {
        $status = $item['status'] ?? null;
        $what = 'PC1 item ' . (CutoverRow::optionalText($item, 'sku') ?? '?');
        $quantity = CutoverRow::integer($item, 'quantity', $what);
        if ($status === 'picked_up') {
            $went = CutoverRow::moment($item, 'updated_at') ?? throw new RuntimeException($what . ' was picked up, but PC1 does not say when');
            if ($went < $since) {
                return 0;
            }
            if ($quantity < 1) {
                throw new RuntimeException($what . ' was picked up with no count left in PC1, so how many went home is not known');
            }

            return $quantity;
        }

        return match ($status) {
            'available' => $quantity,
            'sold' => 0,
            default => throw new RuntimeException($what . ' has a status PC2 does not know: ' . (is_string($status) ? $status : '?')),
        };
    }

    /**
     * The cost of the store stock on hand, which the opening carries.
     */
    public static function storeCost(CutoverDesk $desk): int
    {
        $rows = $desk->statements->rows("SELECT COALESCE(sum(cost_minor * quantity), 0) AS cost FROM items WHERE placement = 'store'");

        return RowValue::integer($rows[0]['cost'] ?? null);
    }

    /**
     * Adds many items, 250 to a statement (the store's database can be far
     * away). Returns their PC2 ids in the order given.
     *
     * @param list<list<string|int|null>> $values each from values()
     * @return list<string>
     */
    public function insertMany(array $values): array
    {
        $ids = [];
        foreach (array_chunk($values, 250) as $chunk) {
            $rows = $this->desk->statements->bound(
                'INSERT INTO items (code, vendor_id, description, price_minor, barcode, commission_bps, intake_on, expires_on,
                                    quantity, placement, cost_minor, tax_exempt, brand_id, color_id, category_id, size_id, condition_id, department_id)
                 VALUES ' . implode(', ', array_fill(0, count($chunk), '(?, ?::uuid, ?, ?, ?, ?, ?::date, ?::date, ?, ?, ?, ?::boolean, ?::uuid, ?::uuid, ?::uuid, ?::uuid, ?::uuid, ?::uuid)')) . '
                 RETURNING id::text AS id, lower(code) AS code',
                array_merge(...$chunk)
            );
            $made = [];
            foreach ($rows as $row) {
                $made[RowValue::string($row['code'] ?? null)] = RowValue::string($row['id'] ?? null);
            }
            foreach ($chunk as $one) {
                $ids[] = $made[mb_strtolower((string) $one[0])] ?? throw new RuntimeException('PC1 item ' . (string) $one[0] . ' was not made in PC2');
            }
        }

        return $ids;
    }

    /**
     * The PC2 row for one PC1 item on $day with $quantity on hand.
     *
     * @param array<string, mixed> $item
     * @return list<string|int|null>
     */
    public function values(array $item, int $quantity, string $storeConsignor, string $day): array
    {
        $sku = CutoverRow::text($item, 'sku', 'a PC1 item');
        $what = 'PC1 item ' . $sku;
        $consignor = CutoverRow::text($item, 'consignor_id', $what);
        $price = CutoverRow::cents($item, 'price', $what);
        $intake = CutoverRow::date($item, 'intake_date') ?? throw new RuntimeException($what . ' has no intake date');
        $expires = CutoverRow::date($item, 'expiry_date');
        if ($expires !== null && !$this->build->expiryOn()) {
            // The PC1 store has expiry off; its dates were never enforced (PC1 sold past them).
            $this->report->count('Expiry dates', 'PC1 items with an expiry date, which PC1 did not enforce (expiry is off in the store), so PC2 leaves it off');
            $expires = null;
        }
        $cost = $item['cost_of_goods_cents'] ?? null;
        $cost = is_int($cost) && $cost > 0 ? $cost : null;
        $take = CutoverRow::bps($item, 'store_share_pct', $what);
        if ($consignor === $storeConsignor) {
            $placement = 'store';
            $vendor = null;
            $commission = null;
            $expires = null;
            if ($take !== 10000) {
                $this->report->count('Store stock', 'store items PC1 kept under vendor 0 with part of the sale credited to vendor 0; PC2 keeps all of a store piece\'s sale');
            }
        } else {
            $vendor = $this->build->vendorId($consignor);
            $own = $this->build->vendorCommission($consignor);
            $commission = $take === $own ? null : $take;
            $placement = $expires === null && $this->hasStay($vendor, $day) ? 'booth' : 'consigned';
            if ($cost !== null) {
                $this->report->count('Cost not kept', 'PC1 items with a cost that belong to a vendor (PC2 keeps a cost only on store stock)');
                $cost = null;
            }
        }
        if ($expires !== null && $expires < $intake) {
            throw new RuntimeException($what . ' expires before it came in');
        }
        return [
                $sku,
                $vendor,
                CutoverRow::text($item, 'description', $what),
                $price,
                CutoverRow::text($item, 'barcode', $what),
                $commission,
                $intake,
                $expires,
                $quantity,
                $placement,
                $cost,
                CutoverRow::flag($item, 'tax_exempt', $what) ? 'true' : 'false',
                $this->named('brands', $item, 'brand_id', 'brand_text', 'brands', 'brand_id', 'brand_name'),
                $this->named('colors', $item, 'color_id', 'color_text', 'colors', 'color_id', 'color'),
                $this->named('categories', $item, 'category_id', 'category_text', 'categories', 'category_id', 'category_name'),
                $this->build->itemList($this->desk, 'sizes', CutoverRow::optionalText($item, 'size')),
                $this->build->itemList($this->desk, 'conditions', CutoverRow::optionalText($item, 'condition')),
                $this->department($item, $what),
            ];
    }

    /**
     * @param array<string, mixed> $item
     */
    private function named(string $list, array $item, string $idColumn, string $textColumn, string $pc1Table, string $pc1Key, string $pc1Name): ?string
    {
        $id = CutoverRow::optionalText($item, $idColumn);
        if ($id !== null) {
            $rows = $this->build->listRows($pc1Table, $pc1Key);
            $row = $rows[$id] ?? throw new RuntimeException('a PC1 item names an unknown ' . $pc1Table . ' entry');

            return $this->build->itemList($this->desk, $list, CutoverRow::text($row, $pc1Name, 'a PC1 ' . $pc1Table . ' entry'));
        }

        return $this->build->itemList($this->desk, $list, CutoverRow::optionalText($item, $textColumn));
    }

    /**
     * PC1 keeps a department as text on the item, or as a row of its own
     * departments list. The store this load was written for has no such list,
     * so a department named only by its list stops the load rather than being
     * dropped.
     *
     * @param array<string, mixed> $item
     */
    private function department(array $item, string $what): ?string
    {
        if (CutoverRow::optionalText($item, 'department_id') !== null) {
            throw new RuntimeException($what . ' names a department from PC1\'s department list, which the move does not read');
        }

        return $this->build->itemList($this->desk, 'departments', CutoverRow::optionalText($item, 'department_text'));
    }

    private function hasStay(string $vendor, string $day): bool
    {
        $known = $this->build->staying[$vendor . ' ' . $day] ?? null;
        if ($known !== null) {
            return $known;
        }
        $rows = $this->desk->statements->bound(
            'SELECT 1 AS found FROM booth_assignments
             WHERE vendor_id = ?::uuid AND cancelled_on IS NULL AND starts_on <= ?::date AND (ends_on IS NULL OR ends_on >= ?::date)
             LIMIT 1',
            [$vendor, $day, $day]
        );

        $this->build->staying[$vendor . ' ' . $day] = $rows !== [];

        return $rows !== [];
    }
}
